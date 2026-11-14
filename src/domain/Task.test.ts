import { describe, expect, it } from "@effect/vitest"
import { Schema } from "effect"
import * as SchemaBinary from "effect/encoding/SchemaBinary"
import { LocalDate } from "./LocalDate.ts"
import * as Task from "./Task.ts"

// TaskMoved's payload, written the way the journal and sync write it (Event.payloadSchemaBinary), as builds from
// before the inbox declare it and as this one does.
const before = SchemaBinary.toCodec(Schema.Struct({
  id: Task.TaskId,
  to: Schema.TaggedUnion({ Scheduled: { date: LocalDate }, Backlog: {}, Done: { date: LocalDate }, Canceled: {} })
}))
const now = SchemaBinary.toCodec(Schema.Struct({ id: Task.TaskId, to: Task.Placement }))

const id = Task.TaskId.make("a")
const day = LocalDate.make("2026-10-21")

describe("Placement", () => {
  it("syncs with builds from before the inbox, which see an inbox task as backlog", () => {
    const written = Schema.encodeSync(now)({ id, to: Task.inbox })
    expect(Schema.decodeUnknownSync(now)(written).to).toEqual(Task.inbox)
    expect(Schema.decodeUnknownSync(before)(written).to).toEqual(Task.backlog)

    for (const to of [Task.backlog, Task.scheduled(day), Task.done(day), Task.canceled]) {
      expect(Schema.decodeUnknownSync(before)(Schema.encodeSync(now)({ id, to })).to).toEqual(to)
      expect(Schema.decodeUnknownSync(now)(Schema.encodeSync(before)({ id, to } as never)).to).toEqual(to)
    }
  })

  it("syncs with builds from before waiting, which see a waiting task on its day to check back", () => {
    const written = Schema.encodeSync(now)({ id, to: Task.waiting(day) })
    expect(Schema.decodeUnknownSync(now)(written).to).toEqual(Task.waiting(day))
    expect(Schema.decodeUnknownSync(before)(written).to).toEqual(Task.scheduled(day))
  })
})
