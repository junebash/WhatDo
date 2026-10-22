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

export type TaskEvent = Event.TaggedPayload<EventGroup.Events<typeof TaskEvents>>
