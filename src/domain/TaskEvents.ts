import { Schema } from "effect"
import * as Event from "effect/eventlog/Event"
import * as EventGroup from "effect/eventlog/EventGroup"
import { Placement, TaskId, TaskNotFound, Title } from "./Task.ts"

/**
 * Every change to a task is one of these events. Payloads are persisted
 * forever, so evolve them by adding new events or optional fields — never by
 * changing the meaning of an existing one.
 */
export const TaskEvents = EventGroup.empty
  .add({
    tag: "TaskCreated",
    primaryKey: (p) => p.id,
    payload: Schema.Struct({ id: TaskId, title: Title, placement: Placement })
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
    payload: Schema.Struct({ id: TaskId, to: Placement }),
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

export type TaskEvent = Event.TaggedPayload<EventGroup.Events<typeof TaskEvents>>
