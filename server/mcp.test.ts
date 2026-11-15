import { assert, describe, it } from "@effect/vitest"
import { Effect, Layer, Stream } from "effect"
import { LocalDate } from "../src/domain/LocalDate.ts"
import * as Task from "../src/domain/Task.ts"
import * as Storage from "../src/store/Storage.ts"
import { TaskStore } from "../src/store/TaskStore.ts"
import { Tools, ToolsLive } from "./mcp.ts"

const day = LocalDate.make("2026-10-21")
const scheduled = { _tag: "Scheduled", date: day } as const

const Live = ToolsLive.pipe(Layer.provideMerge(TaskStore.layer), Layer.provide(Storage.memory))

// Calls a tool the way an MCP client does: with encoded arguments, getting back its encoded result.
const call = Effect.fnUntraced(function*(name: keyof typeof Tools["tools"], params: object) {
  const tools = yield* Tools
  const results = yield* (yield* (tools.handle as any)(name, params) as Effect.Effect<Stream.Stream<any>>).pipe(
    Stream.runCollect
  )
  const last = results.at(-1)
  return { failed: last.isFailure as boolean, result: last.encodedResult as any }
})

const tasks = Effect.fnUntraced(function*() {
  const { result } = yield* call("list_tasks", {})
  return result.tasks as Array<Task.Task>
})

describe("MCP planning tools", () => {
  it.effect("tags tasks and keeps a project's next action in step", () =>
    Effect.gen(function*() {
      const project = (yield* call("create_project", { name: "Paint the fence" })).result as string
      const first = (yield* call("add_task", { title: "Buy paint", placement: scheduled, project, context: "@Errands" }))
        .result as string
      const second = (yield* call("add_task", { title: "Sand fence", placement: scheduled, project })).result as string
      const loose = (yield* call("add_task", { title: "Call Sam", placement: scheduled, notes: "555-0134" }))
        .result as string

      const added = yield* tasks()
      assert.strictEqual(added.find((t) => t.id === loose)?.notes, "555-0134")
      assert.strictEqual(added.find((t) => t.id === first)?.context, "errands")
      assert.strictEqual(added.find((t) => t.id === second)?.project, project)

      // Making the second step next puts it before the first, and leaves other tasks' places alone.
      yield* call("make_next_action", { id: second })
      assert.deepStrictEqual((yield* tasks()).map((t) => t.id), [second, first, loose])
      yield* call("make_next_action", { id: second })
      assert.deepStrictEqual((yield* tasks()).map((t) => t.id), [second, first, loose])
      yield* call("reorder_task", { id: loose, anchor: first, side: "before" })
      assert.deepStrictEqual((yield* tasks()).map((t) => t.id), [second, loose, first])
      yield* call("reorder_task", { id: second, anchor: first, side: "after" })
      assert.deepStrictEqual((yield* tasks()).map((t) => t.id), [loose, first, second])

      yield* call("set_task_context", { id: loose, context: "phone calls" })
      yield* call("set_task_context", { id: first, context: null })
      yield* call("set_task_project", { id: loose, project })
      yield* call("set_task_project", { id: second, project: null })
      yield* call("set_task_notes", { id: first, notes: "Satin, two cans" })
      yield* call("set_task_notes", { id: loose, notes: null })
      const now = yield* tasks()
      assert.strictEqual(now.find((t) => t.id === loose)?.context, "phone-calls")
      assert.strictEqual(now.find((t) => t.id === first)?.context, undefined)
      assert.strictEqual(now.find((t) => t.id === loose)?.project, project)
      assert.strictEqual(now.find((t) => t.id === second)?.project, undefined)
      assert.strictEqual(now.find((t) => t.id === first)?.notes, "Satin, two cans")
      assert.strictEqual(now.find((t) => t.id === loose)?.notes, undefined)

      yield* call("close_project", { id: project })
      const listed = (yield* call("list_tasks", {})).result
      assert.deepStrictEqual(listed.projects, [])
    }).pipe(Effect.provide(Live)))

  it.effect("captures to the inbox when no placement is given, or to the backlog with a project", () =>
    Effect.gen(function*() {
      const project = (yield* call("create_project", { name: "Trip" })).result as string
      const step = (yield* call("add_task", { title: "Book flights", project })).result as string
      const captured = (yield* call("add_task", { title: "Renew passport" })).result as string
      const planned = (yield* call("add_task", { title: "Call Sam", placement: scheduled })).result as string
      const filed = (yield* call("add_task", { title: "Plan trip", placement: { _tag: "Inbox" } })).result as string
      yield* call("move_task", { id: filed, to: { _tag: "Backlog" } })
      const held = (yield* call("add_task", { title: "Book the vet follow-up" })).result as string
      yield* call("move_task", { id: held, to: { _tag: "Waiting", date: day } })

      const placements = Object.fromEntries((yield* tasks()).map((t) => [t.id, t.placement]))
      assert.deepStrictEqual(placements, {
        [step]: { _tag: "Backlog" },
        [captured]: { _tag: "Inbox" },
        [planned]: scheduled,
        [filed]: { _tag: "Backlog" },
        [held]: { _tag: "Waiting", date: day }
      })
    }).pipe(Effect.provide(Live)))

  it.effect("narrows list_tasks by placement, dates, context, project and text", () =>
    Effect.gen(function*() {
      const on = (date: string) => LocalDate.make(date)
      const add = (title: string, placement: object, extras: object = {}) =>
        call("add_task", { title, placement, ...extras }).pipe(Effect.map((r) => r.result as string))
      const project = (yield* call("create_project", { name: "Move house" })).result as string
      const captured = yield* add("Call the dentist", { _tag: "Inbox" })
      const yesterday = yield* add("Buy boxes", { _tag: "Scheduled", date: on("2026-10-20") }, { context: "errands" })
      const today = yield* add("Pack books", scheduled, { project, notes: "Ask the DENTIST's office for boxes" })
      const tomorrow = yield* add("Book van", { _tag: "Scheduled", date: on("2026-10-22") }, { project })
      const filed = yield* add("Sort photos", { _tag: "Backlog" }, { context: "errands" })
      const held = yield* add("Deposit back", { _tag: "Waiting", date: on("2026-10-25") })
      const finished = yield* add("Measure rooms", { _tag: "Done", date: on("2026-10-20") }, { project })
      yield* add("Old plan", { _tag: "Canceled" })

      const ids = (filters: object) =>
        call("list_tasks", filters).pipe(Effect.map((r) => (r.result.tasks as Array<Task.Task>).map((t) => t.id)))

      assert.deepStrictEqual(yield* ids({}), [captured, yesterday, today, tomorrow, filed, held])
      // Placements decide closed tasks themselves.
      assert.deepStrictEqual(yield* ids({ placements: ["Done"] }), [finished])
      assert.deepStrictEqual(yield* ids({ placements: ["Scheduled"], from: day, to: day }), [today])
      assert.deepStrictEqual(yield* ids({ placements: ["Scheduled", "Done"], to: on("2026-10-20") }), [
        yesterday,
        finished
      ])
      // A date range leaves out undated tasks, and closed ones unless asked.
      assert.deepStrictEqual(yield* ids({ from: day }), [today, tomorrow, held])
      assert.deepStrictEqual(yield* ids({ to: on("2026-10-20"), includeClosed: true }), [yesterday, finished])
      assert.deepStrictEqual(yield* ids({ context: "@Errands" }), [yesterday, filed])
      assert.deepStrictEqual(yield* ids({ project }), [today, tomorrow])
      assert.deepStrictEqual(yield* ids({ project, includeClosed: true, to: day }), [today, finished])
      assert.deepStrictEqual(yield* ids({ search: "Dentist" }), [captured, today])
      assert.strictEqual((yield* call("list_tasks", { context: "!!!" })).result._tag, "Rejected")
    }).pipe(Effect.provide(Live)))

  it.effect("rejects bad requests without writing anything", () =>
    Effect.gen(function*() {
      const project = (yield* call("create_project", { name: "Trip" })).result as string
      const task = (yield* call("add_task", { title: "Book flights", placement: scheduled })).result as string
      yield* call("close_project", { id: project })

      const rejections = [
        yield* call("add_task", { title: "x", placement: scheduled, project: "made-up" }),
        yield* call("add_task", { title: "x", placement: scheduled, project }), // closed
        yield* call("add_task", { title: "x", placement: scheduled, context: "!!!" }),
        yield* call("set_task_project", { id: task, project: "made-up" }),
        yield* call("set_task_context", { id: task, context: "" }),
        yield* call("close_project", { id: "made-up" }),
        yield* call("make_next_action", { id: task }), // no project
        yield* call("make_next_action", { id: "made-up" }),
        yield* call("reorder_task", { id: task, anchor: task, side: "before" }),
        yield* call("reorder_task", { id: task, anchor: "made-up", side: "before" })
      ]
      assert.deepStrictEqual(rejections.map((r) => r.failed), rejections.map(() => true))
      assert.deepStrictEqual(rejections.map((r) => r.result._tag), [
        "Rejected", "Rejected", "Rejected", "Rejected", "Rejected", "Rejected", "Rejected", "TaskNotFound",
        "Rejected", "TaskNotFound"
      ])

      const open = (yield* call("create_project", { name: "Garden" })).result as string
      yield* call("set_task_project", { id: task, project: open })
      yield* call("move_task", { id: task, to: { _tag: "Done", date: day } })
      const done = yield* call("make_next_action", { id: task })
      assert.strictEqual(done.result._tag, "Rejected")

      // The rejected add_task calls left no tasks behind.
      const all = (yield* call("list_tasks", { includeClosed: true })).result.tasks as Array<Task.Task>
      assert.deepStrictEqual(all.map((t) => t.id), [task])
    }).pipe(Effect.provide(Live)))
})
