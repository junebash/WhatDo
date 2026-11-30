import { Context, Effect, Layer, Schema, Semaphore, Stream, SubscriptionRef } from "effect"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import type { Context as TaskContext } from "../core/Context.ts"
import { HabitId, type PutOff, type Rhythm } from "../core/Habit.ts"
import type { LocalDate } from "../core/LocalDate.ts"
import { ProjectId } from "../core/Project.ts"
import { Notes, type Placement, type Task, TaskId, TaskNotFound, Title } from "../core/Task.ts"
import * as TaskBook from "../core/TaskBook.ts"
import { type TaskEvent, TaskEvents } from "../core/TaskEvents.ts"

export class InvalidTitle extends Schema.TaggedError<InvalidTitle>()("InvalidTitle", {
  message: Schema.String
}) {}

export class InvalidNotes extends Schema.TaggedError<InvalidNotes>()("InvalidNotes", {
  message: Schema.String
}) {}

export class StorageError extends Schema.TaggedError<StorageError>()("StorageError", {
  cause: Schema.Defect()
}) {}

export const decodeEntry = (entry: EventJournal.Entry): Effect.Effect<TaskBook.Recorded | undefined> => {
  const event = TaskEvents.events[entry.event]
  // Entries this version doesn't know (e.g. written by a newer client) are skipped, not fatal.
  if (event === undefined) return Effect.succeed(undefined)
  return Schema.decodeUnknownEffect(event.payloadSchemaBinary)(entry.payload).pipe(
    Effect.map((payload) => ({ event: { _tag: entry.event, payload } as TaskEvent, at: entry.createdAtMillis })),
    Effect.catch((error) =>
      Effect.as(Effect.logWarning("Skipping unreadable journal entry", entry.idString, error), undefined)
    )
  )
}

const loadHistory = (journal: EventJournal.EventJournal["Service"]) =>
  journal.entries.pipe(
    Effect.flatMap((entries) => Effect.forEach(entries, decodeEntry)),
    Effect.map((decoded) => decoded.filter((r) => r !== undefined))
  )

/** The in-memory projection, shared by the store and the event handlers. */
class Book extends Context.Service<Book, SubscriptionRef.SubscriptionRef<TaskBook.TaskBook>>()(
  "whatdo/store/TaskStore/Book"
) {
  static readonly layer = Layer.effect(
    Book,
    Effect.gen(function*() {
      const journal = yield* EventJournal.EventJournal
      const history = yield* loadHistory(journal).pipe(Effect.orDie)
      return yield* SubscriptionRef.make(TaskBook.replay(history))
    })
  )
}

const rebuild = Effect.gen(function*() {
  const book = yield* Book
  const journal = yield* EventJournal.EventJournal
  const history = yield* loadHistory(journal)
  yield* SubscriptionRef.set(book, TaskBook.replay(history))
})

// A synced entry with conflicts is older than entries already applied for the same task, so it
// can't simply be applied on top. Replay the journal instead, once the batch it arrived in has
// committed: the replay waits for the journal lock that the sync write holds.
const replayLater = Effect.gen(function*() {
  const journal = yield* EventJournal.EventJournal
  const storeId = yield* EventLog.CurrentStoreId
  yield* journal.withLock(storeId)(rebuild).pipe(Effect.ignore, Effect.forkDetach)
})

const record = (recorded: TaskBook.Recorded, conflicts: ReadonlyArray<unknown>) =>
  Effect.gen(function*() {
    if (conflicts.length > 0) return yield* replayLater
    const book = yield* Book
    yield* SubscriptionRef.update(book, (current) => TaskBook.apply(current, recorded))
  })

const recordFor = (ids: ReadonlyArray<TaskId>, recorded: TaskBook.Recorded, conflicts: ReadonlyArray<unknown>) =>
  Effect.gen(function*() {
    const book = yield* SubscriptionRef.get(yield* Book)
    const missing = ids.find((id) => !book.tasks.has(id))
    if (missing !== undefined) return yield* new TaskNotFound({ id: missing })
    yield* record(recorded, conflicts)
  })

const Handlers = EventLog.group(TaskEvents, (handlers) =>
  handlers
    .handle("TaskCreated", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "TaskCreated", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("TaskRenamed", ({ payload, entry, conflicts }) =>
      recordFor([payload.id], { event: { _tag: "TaskRenamed", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("TaskMoved", ({ payload, entry, conflicts }) =>
      recordFor([payload.id], { event: { _tag: "TaskMoved", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("TaskReordered", ({ payload, entry, conflicts }) =>
      recordFor(
        [payload.id, payload.anchor],
        { event: { _tag: "TaskReordered", payload }, at: entry.createdAtMillis },
        conflicts
      ))
    .handle("TaskContextSet", ({ payload, entry, conflicts }) =>
      recordFor([payload.id], { event: { _tag: "TaskContextSet", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("TaskProjectSet", ({ payload, entry, conflicts }) =>
      recordFor([payload.id], { event: { _tag: "TaskProjectSet", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("TaskNotesSet", ({ payload, entry, conflicts }) =>
      recordFor([payload.id], { event: { _tag: "TaskNotesSet", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("TaskSkipped", ({ payload, entry, conflicts }) =>
      recordFor([payload.id], { event: { _tag: "TaskSkipped", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("TaskSkipUndone", ({ payload, entry, conflicts }) =>
      recordFor([payload.id], { event: { _tag: "TaskSkipUndone", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("TaskRestarted", ({ payload, entry, conflicts }) =>
      recordFor([payload.id], { event: { _tag: "TaskRestarted", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("ProjectCreated", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "ProjectCreated", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("ProjectClosed", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "ProjectClosed", payload }, at: entry.createdAtMillis }, conflicts))
    // A habit event for a habit not seen yet is kept and skipped by the book, so these never fail.
    .handle("HabitCreated", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "HabitCreated", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("HabitRenamed", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "HabitRenamed", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("HabitRhythmSet", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "HabitRhythmSet", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("HabitLogged", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "HabitLogged", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("HabitPutOff", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "HabitPutOff", payload }, at: entry.createdAtMillis }, conflicts))
    .handle("HabitArchived", ({ payload, entry, conflicts }) =>
      record({ event: { _tag: "HabitArchived", payload }, at: entry.createdAtMillis }, conflicts)))

// For payload keys that are left out rather than set to undefined.
const given = <K extends string, V>(key: K, value: V | undefined): { readonly [P in K]?: V } =>
  value === undefined ? {} : { [key]: value } as { readonly [P in K]: V }

/**
 * The app's single entry point for reading and changing tasks.
 *
 * Backed by Effect's event log: every change is an event in a local journal,
 * and the in-memory `TaskBook` is a projection of that journal. The same
 * handlers apply local writes and events synced from other devices.
 */
export class TaskStore extends Context.Service<TaskStore, {
  /** The current book, then every change. */
  readonly changes: Stream.Stream<TaskBook.TaskBook>
  readonly add: (
    title: string,
    placement: Placement,
    extras?: {
      readonly context?: TaskContext | undefined
      readonly project?: ProjectId | undefined
      readonly notes?: string | undefined
    }
  ) => Effect.Effect<TaskId, InvalidTitle | InvalidNotes | StorageError>
  readonly rename: (id: TaskId, title: string) => Effect.Effect<void, InvalidTitle | TaskNotFound | StorageError>
  readonly move: (id: TaskId, to: Placement) => Effect.Effect<void, TaskNotFound | StorageError>
  /** Takes back a move: the task returns to where `before` has it, with the deferrals and first planned day it had. */
  readonly undoMove: (before: Task) => Effect.Effect<void, TaskNotFound | StorageError>
  /** Puts a task right before or after another one, in every list they share. */
  readonly reorder: (
    id: TaskId,
    anchor: TaskId,
    side: "before" | "after"
  ) => Effect.Effect<void, TaskNotFound | StorageError>
  /** Gives a task its context, or with `undefined` clears it. */
  readonly setContext: (id: TaskId, context: TaskContext | undefined) => Effect.Effect<void, TaskNotFound | StorageError>
  /** Makes a task a step of a project, or with `undefined` takes it out of its project. */
  readonly setProject: (id: TaskId, project: ProjectId | undefined) => Effect.Effect<void, TaskNotFound | StorageError>
  /** Replaces a task's notes. Blank text clears them. */
  readonly setNotes: (id: TaskId, notes: string) => Effect.Effect<void, InvalidNotes | TaskNotFound | StorageError>
  /** Counts the task as passed over while sorting. It stays where it is. */
  readonly skip: (id: TaskId) => Effect.Effect<void, TaskNotFound | StorageError>
  /** Takes back one `skip`. */
  readonly undoSkip: (id: TaskId) => Effect.Effect<void, TaskNotFound | StorageError>
  /** Forgets how often the task was skipped and how long it was put off, for a task rewritten as a first step. */
  readonly restart: (id: TaskId) => Effect.Effect<void, TaskNotFound | StorageError>
  readonly createProject: (name: string) => Effect.Effect<ProjectId, InvalidTitle | StorageError>
  /** Finishes or drops a project. Its tasks stay where they are. */
  readonly closeProject: (id: ProjectId) => Effect.Effect<void, StorageError>
  readonly addHabit: (name: string, rhythm?: Rhythm) => Effect.Effect<HabitId, InvalidTitle | StorageError>
  readonly renameHabit: (id: HabitId, name: string) => Effect.Effect<void, InvalidTitle | StorageError>
  /** Sets how often a habit is meant to happen, or with `undefined` makes it never come due. */
  readonly setRhythm: (id: HabitId, rhythm: Rhythm | undefined) => Effect.Effect<void, StorageError>
  /** Records a habit as done on `date`, or with `done` false takes that day back off. */
  readonly logHabit: (id: HabitId, date: LocalDate, done?: boolean) => Effect.Effect<void, StorageError>
  /** "Not yet": asks about the habit again on `putOff.until`. `undefined` asks again now. */
  readonly putOffHabit: (id: HabitId, putOff: PutOff | undefined) => Effect.Effect<void, StorageError>
  /** Stops keeping track of a habit, or with `archived` false takes it back. */
  readonly archiveHabit: (id: HabitId, archived?: boolean) => Effect.Effect<void, StorageError>
}>()("whatdo/store/TaskStore") {
  /** Also exposes the event log's `Registry`, which a sync remote registers with. */
  static readonly layer: Layer.Layer<
    TaskStore | EventLog.EventLog | EventLog.Registry,
    never,
    EventJournal.EventJournal | EventLog.Identity
  > = Layer.effect(
    TaskStore,
    Effect.gen(function*() {
      const book = yield* Book
      const journal = yield* EventJournal.EventJournal
      const write = yield* EventLog.makeClient(EventLog.schema(TaskEvents))

      // A handler updates the book before the journal commits, so a failed commit leaves the book ahead of the journal.
      const resync = rebuild.pipe(
        Effect.provideService(Book, book),
        Effect.provideService(EventJournal.EventJournal, journal),
        Effect.ignore
      )

      // The journal sorts entries by UUIDv7 id, which is only millisecond-precise. Giving each write its own
      // millisecond keeps replay order equal to write order. The wait is on the real clock because that is
      // what the journal stamps ids with. The wait is capped so a clock that stalls or jumps backwards can't hang writes.
      const lock = yield* Semaphore.make(1)
      let lastWriteAt = 0
      const commit = <A, E>(write: Effect.Effect<A, E | EventJournal.EventJournalError>) =>
        Effect.gen(function*() {
          for (let waits = 0; waits < 5 && Date.now() <= lastWriteAt; waits++) {
            yield* Effect.promise(() => new Promise((resolve) => setTimeout(resolve, 1)))
          }
          return yield* write.pipe(Effect.ensuring(Effect.sync(() => (lastWriteAt = Date.now()))))
        }).pipe(
          Semaphore.withPermit(lock),
          Effect.catchTag("EventJournalError", (cause) =>
            Effect.andThen(resync, Effect.fail(new StorageError({ cause }))))
        )

      return makeTaskStore(SubscriptionRef.changes(book), (event) =>
        commit(write({ event: event._tag, payload: event.payload } as Parameters<typeof write>[0])))
    })
  ).pipe(
    Layer.provideMerge(EventLog.layer(EventLog.schema(TaskEvents), Handlers)),
    Layer.provide(Book.layer)
  )
}

/**
 * The store's API over a way to record one event, which each backend provides: Effect's event log here, the Swift
 * store in SwiftStore.ts. `record` fails with TaskNotFound for an event about a task the book doesn't have.
 */
export const makeTaskStore = (
  changes: Stream.Stream<TaskBook.TaskBook>,
  record: (event: TaskEvent) => Effect.Effect<void, TaskNotFound | StorageError>
): TaskStore["Service"] => {
  const parseTitle = (raw: string) =>
    Schema.decodeUnknownEffect(Title)(raw.trim()).pipe(
      Effect.mapError((error) => new InvalidTitle({ message: error.message }))
    )
  // Blank notes are no notes.
  const parseNotes = (raw: string | undefined) =>
    raw === undefined || raw.trim() === ""
      ? Effect.succeed(undefined)
      : Schema.decodeUnknownEffect(Notes)(raw.trim()).pipe(
        Effect.mapError((error) => new InvalidNotes({ message: error.message }))
      )

  // Events no store refuses: they name nothing that has to exist.
  const recordAlways = (event: TaskEvent) => record(event).pipe(Effect.catchTag("TaskNotFound", Effect.die))

  return TaskStore.of({
    changes,
    add: Effect.fn("TaskStore.add")(function*(raw: string, placement: Placement, extras) {
      const title = yield* parseTitle(raw)
      const notes = yield* parseNotes(extras?.notes)
      const id = TaskId.make(crypto.randomUUID())
      const payload = {
        id,
        title,
        placement,
        ...given("context", extras?.context),
        ...given("project", extras?.project),
        ...given("notes", notes)
      }
      yield* recordAlways({ _tag: "TaskCreated", payload })
      return id
    }),
    rename: Effect.fn("TaskStore.rename")(function*(id: TaskId, raw: string) {
      const title = yield* parseTitle(raw)
      yield* record({ _tag: "TaskRenamed", payload: { id, title } })
    }),
    move: Effect.fn("TaskStore.move")(function*(id: TaskId, to: Placement) {
      yield* record({ _tag: "TaskMoved", payload: { id, to } })
    }),
    undoMove: Effect.fn("TaskStore.undoMove")(function*(before: Task) {
      const restore = { deferrals: before.deferrals, ...given("firstPlanned", before.firstPlanned) }
      yield* record({ _tag: "TaskMoved", payload: { id: before.id, to: before.placement, restore } })
    }),
    reorder: Effect.fn("TaskStore.reorder")(function*(id: TaskId, anchor: TaskId, side: "before" | "after") {
      yield* record({ _tag: "TaskReordered", payload: { id, anchor, side } })
    }),
    setContext: Effect.fn("TaskStore.setContext")(function*(id: TaskId, context: TaskContext | undefined) {
      yield* record({ _tag: "TaskContextSet", payload: { id, ...given("context", context) } })
    }),
    setProject: Effect.fn("TaskStore.setProject")(function*(id: TaskId, project: ProjectId | undefined) {
      yield* record({ _tag: "TaskProjectSet", payload: { id, ...given("project", project) } })
    }),
    setNotes: Effect.fn("TaskStore.setNotes")(function*(id: TaskId, raw: string) {
      const notes = yield* parseNotes(raw)
      yield* record({ _tag: "TaskNotesSet", payload: { id, ...given("notes", notes) } })
    }),
    skip: Effect.fn("TaskStore.skip")(function*(id: TaskId) {
      yield* record({ _tag: "TaskSkipped", payload: { id } })
    }),
    undoSkip: Effect.fn("TaskStore.undoSkip")(function*(id: TaskId) {
      yield* record({ _tag: "TaskSkipUndone", payload: { id } })
    }),
    restart: Effect.fn("TaskStore.restart")(function*(id: TaskId) {
      yield* record({ _tag: "TaskRestarted", payload: { id } })
    }),
    createProject: Effect.fn("TaskStore.createProject")(function*(raw: string) {
      const name = yield* parseTitle(raw)
      const id = ProjectId.make(crypto.randomUUID())
      yield* recordAlways({ _tag: "ProjectCreated", payload: { id, name } })
      return id
    }),
    closeProject: Effect.fn("TaskStore.closeProject")(function*(id: ProjectId) {
      yield* recordAlways({ _tag: "ProjectClosed", payload: { id } })
    }),
    addHabit: Effect.fn("TaskStore.addHabit")(function*(raw: string, rhythm?: Rhythm) {
      const name = yield* parseTitle(raw)
      const id = HabitId.make(crypto.randomUUID())
      yield* recordAlways({ _tag: "HabitCreated", payload: { id, name, ...given("rhythm", rhythm) } })
      return id
    }),
    renameHabit: Effect.fn("TaskStore.renameHabit")(function*(id: HabitId, raw: string) {
      const name = yield* parseTitle(raw)
      yield* recordAlways({ _tag: "HabitRenamed", payload: { id, name } })
    }),
    setRhythm: Effect.fn("TaskStore.setRhythm")(function*(id: HabitId, rhythm: Rhythm | undefined) {
      yield* recordAlways({ _tag: "HabitRhythmSet", payload: { id, ...given("rhythm", rhythm) } })
    }),
    logHabit: Effect.fn("TaskStore.logHabit")(function*(id: HabitId, date: LocalDate, done = true) {
      yield* recordAlways({ _tag: "HabitLogged", payload: { id, date, ...(done ? {} : { undone: true }) } })
    }),
    putOffHabit: Effect.fn("TaskStore.putOffHabit")(function*(id: HabitId, putOff: PutOff | undefined) {
      yield* recordAlways({ _tag: "HabitPutOff", payload: { id, ...given("putOff", putOff) } })
    }),
    archiveHabit: Effect.fn("TaskStore.archiveHabit")(function*(id: HabitId, archived = true) {
      yield* recordAlways({ _tag: "HabitArchived", payload: { id, archived } })
    })
  })
}
