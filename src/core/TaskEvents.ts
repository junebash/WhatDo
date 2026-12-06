import { Schema } from "effect"
import * as Event from "effect/eventlog/Event"
import * as EventGroup from "effect/eventlog/EventGroup"
import { Context } from "./Context.ts"
import { RoutineId, Rhythm } from "./Routine.ts"
import { LocalDate } from "./LocalDate.ts"
import { ProjectId } from "./Project.ts"
import { Notes, Placement, TaskId, TaskNotFound, Title } from "./Task.ts"

/**
 * Every change to a task is one of these events. Payloads are persisted
 * forever, so evolve them by adding new events or optional fields — never by
 * changing the meaning of an existing one.
 */
export const TaskEvents = EventGroup.empty
  .add({
    tag: "TaskCreated",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({
      id: TaskId,
      title: Title,
      placement: Placement,
      context: Schema.optionalKey(Context),
      project: Schema.optionalKey(ProjectId),
      notes: Schema.optionalKey(Notes)
    })
  })
  .add({
    tag: "TaskRenamed",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({ id: TaskId, title: Title }),
    error: TaskNotFound
  })
  .add({
    tag: "TaskMoved",
    primaryKey: (p) => p.id,
    // `restore` marks a move that takes an earlier one back: the task returns to `to` with the counts it had
    // before it left, as if it had never moved. A build that doesn't know the field reads a plain move.
    payload: Schema.Struct({
      id: TaskId,
      to: Placement,
      restore: Schema.optionalKey(Schema.Struct({
        deferrals: Schema.Number,
        firstPlanned: Schema.optionalKey(LocalDate)
      }))
    }),
    error: TaskNotFound
  })
  .add({
    tag: "TaskReordered",
    // Shared by every reorder, since each one's result depends on where other tasks sit: a reorder that syncs
    // late conflicts with every newer one, which makes the store replay them all in order.
    primaryKey: () => "order",
    // Puts the task right before or after `anchor`. Relative to a neighbor rather than "at the end", so a task
    // created concurrently on another device lands in the same place whichever event a device sees first.
    payload: Schema.Struct({ id: TaskId, anchor: TaskId, side: Schema.Literals(["before", "after"]) }),
    error: TaskNotFound
  })
  .add({
    tag: "TaskContextSet",
    primaryKey: (p) => p.id,
    // No `context` clears it.
    payload: Schema.Struct({ id: TaskId, context: Schema.optionalKey(Context) }),
    error: TaskNotFound
  })
  .add({
    tag: "TaskProjectSet",
    primaryKey: (p) => p.id,
    // No `project` takes the task out of its project.
    payload: Schema.Struct({ id: TaskId, project: Schema.optionalKey(ProjectId) }),
    error: TaskNotFound
  })
  .add({
    tag: "TaskNotesSet",
    primaryKey: (p) => p.id,
    // No `notes` clears them.
    payload: Schema.Struct({ id: TaskId, notes: Schema.optionalKey(Notes) }),
    error: TaskNotFound
  })
  .add({
    tag: "TaskSkipped",
    primaryKey: (p) => p.id,
    // Passed over while sorting. The task stays where it is; only its skip count goes up.
    payload: Schema.Struct({ id: TaskId }),
    error: TaskNotFound
  })
  .add({
    tag: "TaskSkipUndone",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({ id: TaskId }),
    error: TaskNotFound
  })
  .add({
    tag: "TaskRestarted",
    primaryKey: (p) => p.id,
    // Rewritten as a first step, so how long the old task was put off and how often it was skipped no longer
    // describe it.
    payload: Schema.Struct({ id: TaskId }),
    error: TaskNotFound
  })
  .add({
    tag: "ProjectCreated",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({ id: ProjectId, name: Title })
  })
  .add({
    tag: "ProjectClosed",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({ id: ProjectId })
  })
  // Routines. Builds from before them have no handler for these, and skip them both in the journal and from sync.
  // Their tags keep the name routines had before, Habits: journals on every device and the server hold them.
  .add({
    tag: "HabitCreated",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({ id: RoutineId, name: Title, rhythm: Schema.optionalKey(Rhythm) })
  })
  .add({
    tag: "HabitRenamed",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({ id: RoutineId, name: Title })
  })
  .add({
    tag: "HabitRhythmSet",
    primaryKey: (p) => p.id,
    // No `rhythm` makes it a routine that never comes due.
    payload: Schema.Struct({ id: RoutineId, rhythm: Schema.optionalKey(Rhythm) })
  })
  .add({
    tag: "HabitLogged",
    // Per day, so logging and unlogging the same day on two devices replay in order.
    primaryKey: (p) => `${p.id}/${p.date}`,
    // `undone` takes the day back off.
    payload: Schema.Struct({ id: RoutineId, date: LocalDate, undone: Schema.optionalKey(Schema.Boolean) })
  })
  .add({
    tag: "HabitPutOff",
    primaryKey: (p) => p.id,
    // No `putOff` asks again now.
    payload: Schema.Struct({
      id: RoutineId,
      putOff: Schema.optionalKey(Schema.Struct({ until: LocalDate, on: LocalDate }))
    })
  })
  .add({
    tag: "HabitArchived",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({ id: RoutineId, archived: Schema.Boolean })
  })
  .add({
    tag: "HabitPlanned",
    primaryKey: (p) => p.id,
    // Puts the routine on Today for `date`, that day only; no `date` takes it back off. A build from before it has no
    // handler for it and skips it, so the routine just isn't on Today there.
    payload: Schema.Struct({ id: RoutineId, date: Schema.optionalKey(LocalDate) })
  })

export type TaskEvent = Event.TaggedPayload<EventGroup.Events<typeof TaskEvents>>
