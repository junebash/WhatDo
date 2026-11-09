import { Context, Effect, Layer, Schema, Semaphore, Stream, SubscriptionRef } from "effect"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import { type Placement, TaskId, TaskNotFound, Title } from "../domain/Task.ts"
import * as TaskBook from "../domain/TaskBook.ts"
import { type TaskEvent, TaskEvents } from "../domain/TaskEvents.ts"

export class InvalidTitle extends Schema.TaggedError<InvalidTitle>()("InvalidTitle", {
  message: Schema.String
}) {}

export class StorageError extends Schema.TaggedError<StorageError>()("StorageError", {
  cause: Schema.Defect()
}) {}

const decodeEntry = (entry: EventJournal.Entry): Effect.Effect<TaskBook.Recorded | undefined> => {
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
    const missing = ids.find((id) => !book.has(id))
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
      )))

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
  readonly add: (title: string, placement: Placement) => Effect.Effect<TaskId, InvalidTitle | StorageError>
  readonly rename: (id: TaskId, title: string) => Effect.Effect<void, InvalidTitle | TaskNotFound | StorageError>
  readonly move: (id: TaskId, to: Placement) => Effect.Effect<void, TaskNotFound | StorageError>
  /** Puts a task right before or after another one, in every list they share. */
  readonly reorder: (
    id: TaskId,
    anchor: TaskId,
    side: "before" | "after"
  ) => Effect.Effect<void, TaskNotFound | StorageError>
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

      const parseTitle = (raw: string) =>
        Schema.decodeUnknownEffect(Title)(raw.trim()).pipe(
          Effect.mapError((error) => new InvalidTitle({ message: error.message }))
        )

      return TaskStore.of({
        changes: SubscriptionRef.changes(book),
        add: Effect.fn("TaskStore.add")(function*(raw: string, placement: Placement) {
          const title = yield* parseTitle(raw)
          const id = TaskId.make(crypto.randomUUID())
          yield* commit(write({ event: "TaskCreated", payload: { id, title, placement } }))
          return id
        }),
        rename: Effect.fn("TaskStore.rename")(function*(id: TaskId, raw: string) {
          const title = yield* parseTitle(raw)
          yield* commit(write({ event: "TaskRenamed", payload: { id, title } }))
        }),
        move: Effect.fn("TaskStore.move")(function*(id: TaskId, to: Placement) {
          yield* commit(write({ event: "TaskMoved", payload: { id, to } }))
        }),
        reorder: Effect.fn("TaskStore.reorder")(function*(id: TaskId, anchor: TaskId, side: "before" | "after") {
          yield* commit(write({ event: "TaskReordered", payload: { id, anchor, side } }))
        })
      })
    })
  ).pipe(
    Layer.provideMerge(EventLog.layer(EventLog.schema(TaskEvents), Handlers)),
    Layer.provide(Book.layer)
  )
}
