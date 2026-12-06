import { Context, Effect, Schema, Stream } from "effect"
import type { Context as TaskContext } from "../core/Context.ts"
import { RoutineId, type PutOff, type Rhythm } from "../core/Routine.ts"
import type { LocalDate } from "../core/LocalDate.ts"
import { ProjectId } from "../core/Project.ts"
import { Notes, type Placement, type Task, TaskId, TaskNotFound, Title } from "../core/Task.ts"
import * as TaskBook from "../core/TaskBook.ts"
import type { TaskEvent } from "../core/TaskEvents.ts"

export class InvalidTitle extends Schema.TaggedError<InvalidTitle>()("InvalidTitle", {
  message: Schema.String
}) {}

export class InvalidNotes extends Schema.TaggedError<InvalidNotes>()("InvalidNotes", {
  message: Schema.String
}) {}

export class StorageError extends Schema.TaggedError<StorageError>()("StorageError", {
  cause: Schema.Defect()
}) {}

// For payload keys that are left out rather than set to undefined.
const given = <K extends string, V>(key: K, value: V | undefined): { readonly [P in K]?: V } =>
  value === undefined ? {} : { [key]: value } as { readonly [P in K]: V }

/**
 * The app's single entry point for reading and changing tasks.
 *
 * Backed by the Swift store (SwiftStore.ts), which records each change as an event and syncs it.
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
  readonly addRoutine: (name: string, rhythm?: Rhythm) => Effect.Effect<RoutineId, InvalidTitle | StorageError>
  readonly renameRoutine: (id: RoutineId, name: string) => Effect.Effect<void, InvalidTitle | StorageError>
  /** Sets how often a routine is meant to happen, or with `undefined` makes it never come due. */
  readonly setRhythm: (id: RoutineId, rhythm: Rhythm | undefined) => Effect.Effect<void, StorageError>
  /** Records a routine as done on `date`, or with `done` false takes that day back off. */
  readonly logRoutine: (id: RoutineId, date: LocalDate, done?: boolean) => Effect.Effect<void, StorageError>
  /** "Not yet": asks about the routine again on `putOff.until`. `undefined` asks again now. */
  readonly putOffRoutine: (id: RoutineId, putOff: PutOff | undefined) => Effect.Effect<void, StorageError>
  /** Stops keeping track of a routine, or with `archived` false takes it back. */
  readonly archiveRoutine: (id: RoutineId, archived?: boolean) => Effect.Effect<void, StorageError>
  /** Puts a routine on Today for `date`, that day only, or with `undefined` takes it back off. */
  readonly planRoutine: (id: RoutineId, date: LocalDate | undefined) => Effect.Effect<void, StorageError>
}>()("whatdo/store/TaskStore") {}

/**
 * The store's API over a way to record one event, which the Swift store (SwiftStore.ts) provides. `record` fails
 * with TaskNotFound for an event about a task the book doesn't have.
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
    addRoutine: Effect.fn("TaskStore.addRoutine")(function*(raw: string, rhythm?: Rhythm) {
      const name = yield* parseTitle(raw)
      const id = RoutineId.make(crypto.randomUUID())
      yield* recordAlways({ _tag: "HabitCreated", payload: { id, name, ...given("rhythm", rhythm) } })
      return id
    }),
    renameRoutine: Effect.fn("TaskStore.renameRoutine")(function*(id: RoutineId, raw: string) {
      const name = yield* parseTitle(raw)
      yield* recordAlways({ _tag: "HabitRenamed", payload: { id, name } })
    }),
    setRhythm: Effect.fn("TaskStore.setRhythm")(function*(id: RoutineId, rhythm: Rhythm | undefined) {
      yield* recordAlways({ _tag: "HabitRhythmSet", payload: { id, ...given("rhythm", rhythm) } })
    }),
    logRoutine: Effect.fn("TaskStore.logRoutine")(function*(id: RoutineId, date: LocalDate, done = true) {
      yield* recordAlways({ _tag: "HabitLogged", payload: { id, date, ...(done ? {} : { undone: true }) } })
    }),
    putOffRoutine: Effect.fn("TaskStore.putOffRoutine")(function*(id: RoutineId, putOff: PutOff | undefined) {
      yield* recordAlways({ _tag: "HabitPutOff", payload: { id, ...given("putOff", putOff) } })
    }),
    archiveRoutine: Effect.fn("TaskStore.archiveRoutine")(function*(id: RoutineId, archived = true) {
      yield* recordAlways({ _tag: "HabitArchived", payload: { id, archived } })
    }),
    planRoutine: Effect.fn("TaskStore.planRoutine")(function*(id: RoutineId, date: LocalDate | undefined) {
      yield* recordAlways({ _tag: "HabitPlanned", payload: { id, ...given("date", date) } })
    })
  })
}
