import { Schema } from "effect"
import type { Context } from "./Context.ts"
import { LocalDate } from "./LocalDate.ts"
import type { ProjectId } from "./Project.ts"

export const TaskId = Schema.String.pipe(Schema.brand("TaskId"))
export type TaskId = typeof TaskId.Type

export const Title = Schema.String.pipe(
  Schema.check(Schema.isTrimmed(), Schema.isNonEmpty(), Schema.isMaxLength(500)),
  Schema.brand("Title")
)
export type Title = typeof Title.Type

/**
 * Where a task lives. Open tasks are either on a day or in the backlog.
 * Moving between any two placements is always allowed, which is what makes
 * defer / carry over / backlog / cancel / reopen all one operation.
 */
export const Placement = Schema.TaggedUnion({
  Scheduled: { date: LocalDate },
  Backlog: {},
  Done: { date: LocalDate },
  Canceled: {}
})
export type Placement = typeof Placement.Type

export const scheduled = (date: LocalDate): Placement => ({ _tag: "Scheduled", date })
export const backlog: Placement = { _tag: "Backlog" }
export const done = (date: LocalDate): Placement => ({ _tag: "Done", date })
export const canceled: Placement = { _tag: "Canceled" }

export const isOpen = (placement: Placement): boolean =>
  placement._tag === "Scheduled" || placement._tag === "Backlog"

export interface Task {
  readonly id: TaskId
  readonly title: Title
  readonly placement: Placement
  /** Without one, an open task is still waiting to be processed. */
  readonly context: Context | undefined
  readonly project: ProjectId | undefined
  readonly createdAt: number
  /** Times the task was pushed to a later day while still open. */
  readonly deferrals: number
}

export class TaskNotFound extends Schema.TaggedError<TaskNotFound>()("TaskNotFound", {
  id: TaskId
}) {}
