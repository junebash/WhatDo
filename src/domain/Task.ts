import { Schema, SchemaGetter } from "effect"
import type { Context } from "./Context.ts"
import { daysBetween, LocalDate } from "./LocalDate.ts"
import type { ProjectId } from "./Project.ts"

export const TaskId = Schema.String.pipe(Schema.brand("TaskId"))
export type TaskId = typeof TaskId.Type

export const Title = Schema.String.pipe(
  Schema.check(Schema.isTrimmed(), Schema.isNonEmpty(), Schema.isMaxLength(500)),
  Schema.brand("Title")
)
export type Title = typeof Title.Type

/** Free text kept with a task, such as a phone number or the first step. Unlike a title, it can span lines. */
export const Notes = Schema.String.pipe(
  Schema.check(Schema.isTrimmed(), Schema.isNonEmpty(), Schema.isMaxLength(5000)),
  Schema.brand("Notes")
)
export type Notes = typeof Notes.Type

const Scheduled = Schema.TaggedStruct("Scheduled", { date: LocalDate })
const Backlog = Schema.TaggedStruct("Backlog", {})
const Done = Schema.TaggedStruct("Done", { date: LocalDate })
const Canceled = Schema.TaggedStruct("Canceled", {})

// The inbox is stored and synced as a Backlog placement with `inbox: true`, and waiting as a Scheduled one with
// `waiting: true` on its check-back day. Builds from before them skip the field they don't know and show the task in
// their backlog, or on that day. A new tag would fail to decode there, and a synced entry that fails to decode stops
// that device's sync until it updates. (The binary format tells union members apart by their required literal
// fields, which is why these are optional fields and not members of their own.)
const StoredPlacement = Schema.Union([
  Schema.TaggedStruct("Scheduled", { date: LocalDate, waiting: Schema.optionalKey(Schema.Boolean) }),
  Schema.TaggedStruct("Backlog", { inbox: Schema.optionalKey(Schema.Boolean) }),
  Done,
  Canceled
])

/** Can't be done yet. `date` is the day to check back, when the task comes back to the Inbox. */
const Waiting = Schema.TaggedStruct("Waiting", { date: LocalDate })

/**
 * Where a task lives. Open tasks are in the inbox, on a day, in the backlog, or waiting.
 * Moving between any two placements is always allowed, which is what makes
 * capture / defer / carry over / backlog / drop / reopen all one operation.
 */
export const Placement = StoredPlacement.pipe(
  Schema.decodeTo(Schema.Union([Schema.TaggedStruct("Inbox", {}), Scheduled, Backlog, Waiting, Done, Canceled]), {
    decode: SchemaGetter.transform((stored) =>
      stored._tag === "Backlog"
        ? { _tag: stored.inbox === true ? "Inbox" as const : "Backlog" as const }
        : stored._tag === "Scheduled"
        ? { _tag: stored.waiting === true ? "Waiting" as const : "Scheduled" as const, date: stored.date }
        : stored
    ),
    // Only the inbox and waiting change shape; the other cases already hold decoded dates.
    encode: SchemaGetter.transform((placement) =>
      placement._tag === "Inbox"
        ? { _tag: "Backlog" as const, inbox: true }
        : placement._tag === "Waiting"
        ? { _tag: "Scheduled" as const, date: placement.date as LocalDate, waiting: true }
        : placement as typeof StoredPlacement.Type
    )
  })
)
export type Placement = typeof Placement.Type

/** Where a captured task waits until it's given a day or sent to the backlog. */
export const inbox: Placement = { _tag: "Inbox" }
export const scheduled = (date: LocalDate): Placement => ({ _tag: "Scheduled", date })
export const backlog: Placement = { _tag: "Backlog" }
export const waiting = (date: LocalDate): Placement => ({ _tag: "Waiting", date })
export const done = (date: LocalDate): Placement => ({ _tag: "Done", date })
export const canceled: Placement = { _tag: "Canceled" }

export const isOpen = (placement: Placement): boolean =>
  placement._tag === "Inbox" || placement._tag === "Scheduled" || placement._tag === "Backlog" ||
  placement._tag === "Waiting"

export interface Task {
  readonly id: TaskId
  readonly title: Title
  readonly placement: Placement
  /** Where the task gets done, such as "errands". Optional. */
  readonly context: Context | undefined
  readonly project: ProjectId | undefined
  readonly notes: Notes | undefined
  readonly createdAt: number
  /** Times the task was pushed to a later day while still open. */
  readonly deferrals: number
  /** Times the task was passed over while sorting leftovers or the inbox. */
  readonly skips: number
  /** The earliest day the task has been scheduled for. Undefined until it's given a day. */
  readonly firstPlanned: LocalDate | undefined
}

/**
 * Whole days since the task was first planned, which is how long it has been put off. 0 unless the task is on a day:
 * one that was never planned, is back in the inbox, parked in the backlog, done or dropped isn't being put off.
 */
export const daysPutOff = (task: Task, today: LocalDate): number =>
  task.firstPlanned === undefined || task.placement._tag !== "Scheduled"
    ? 0
    : Math.max(0, daysBetween(task.firstPlanned, today))

export class TaskNotFound extends Schema.TaggedError<TaskNotFound>()("TaskNotFound", {
  id: TaskId
}) {}
