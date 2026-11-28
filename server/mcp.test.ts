import { afterAll, assert, describe, it } from "@effect/vitest"
import { Clock, Duration, Effect, Layer, Stream } from "effect"
import { HttpRouter } from "effect/http"
import { LocalDate } from "../src/domain/LocalDate.ts"
import * as Task from "../src/domain/Task.ts"
import * as Storage from "../src/store/Storage.ts"
import { TaskStore } from "../src/store/TaskStore.ts"
import { McpHttp, Tools, ToolsLive } from "./mcp.ts"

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

// The clock reads noon on `day` so `today` is fixed; sleeping still takes real time.
const noon = new Date(`${day}T12:00:00`).getTime()
const fixedClock: Clock.Clock = {
  currentTimeMillisUnsafe: () => noon,
  currentTimeMillis: Effect.succeed(noon),
  currentTimeNanosUnsafe: () => BigInt(noon) * 1_000_000n,
  currentTimeNanos: Effect.succeed(BigInt(noon) * 1_000_000n),
  monotonicTimeNanosUnsafe: () => process.hrtime.bigint(),
  monotonicTimeNanos: Effect.sync(() => process.hrtime.bigint()),
  sleep: (duration) =>
    Effect.callback<void>((resume) => {
      const timer = setTimeout(() => resume(Effect.void), Duration.toMillis(duration))
      return Effect.sync(() => clearTimeout(timer))
    })
}

describe("MCP over HTTP", () => {
  const server = HttpRouter.toWebHandler(
    McpHttp.pipe(
      Layer.provide(TaskStore.layer),
      Layer.provide(Storage.memory),
      Layer.provideMerge(Layer.succeed(Clock.Clock, fixedClock))
    ),
    { disableLogger: true }
  )
  afterAll(() => server.dispose())

  let session = ""
  let id = 0
  const called = new Set<string>()
  const rpc = async (method: string, params: object = {}) => {
    const response = await server.handler(new Request("http://localhost/mcp", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        accept: "application/json, text/event-stream",
        "mcp-protocol-version": "2025-06-18",
        ...(session ? { "mcp-session-id": session } : {})
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: ++id, method, params })
    }))
    session = response.headers.get("mcp-session-id") ?? session
    return (await response.json()) as { result?: any; error?: any }
  }
  // What a client such as Claude gets back, after the server has encoded the result as JSON.
  const call = async (name: keyof typeof Tools["tools"], args: object) => {
    called.add(name)
    const { result, error } = await rpc("tools/call", { name, arguments: args })
    assert.isUndefined(error)
    assert.isFalse(result.isError, `${name} failed: ${JSON.stringify(result.content)}`)
    // Objects come back as structured content; an id comes back as plain text.
    return result.structuredContent ?? result.content[0]?.text
  }

  it("answers every tool, including tasks with fields left unset", async () => {
    const init = await rpc("initialize", {
      protocolVersion: "2025-06-18",
      capabilities: {},
      clientInfo: { name: "test", version: "0" }
    })
    assert.strictEqual(init.result.serverInfo.name, "whatdo")

    const project = await call("create_project", { name: "Trip" })
    // A bare capture has no context, project, notes or first planned day.
    const captured = await call("add_task", { title: "Renew passport" })
    const step = await call("add_task", { title: "Book flights", project, context: "errands", notes: "Window seat" })
    await call("rename_task", { id: step, title: "Book the flights" })
    await call("move_task", { id: captured, to: scheduled })
    await call("set_task_context", { id: captured, context: "calls" })
    await call("set_task_notes", { id: captured, notes: null })
    await call("set_task_project", { id: captured, project })
    await call("make_next_action", { id: captured })
    await call("reorder_task", { id: step, anchor: captured, side: "before" })
    await call("set_task_project", { id: captured, project: null })

    const listed = await call("list_tasks", {})
    assert.deepStrictEqual(listed.today, day)
    assert.deepStrictEqual(listed.projects.map((p: any) => p.id), [project])
    assert.deepStrictEqual(listed.tasks.map((t: any) => t.id), [step, captured])
    const byId = Object.fromEntries(listed.tasks.map((t: any) => [t.id, t]))
    assert.deepStrictEqual(byId[captured].placement, scheduled)
    assert.strictEqual(byId[captured].context, "calls")
    assert.strictEqual(byId[captured].firstPlanned, day)
    assert.notProperty(byId[captured], "project")
    assert.notProperty(byId[captured], "notes")
    assert.strictEqual(byId[step].title, "Book the flights")
    assert.strictEqual(byId[step].notes, "Window seat")
    assert.notProperty(byId[step], "firstPlanned")

    await call("close_project", { id: project })
    assert.lengthOf((await call("list_tasks", { includeClosed: true })).projects, 1)

    const habit = await call("log_habit", { habit: "Water plants", create: true })
    const habits = (await call("list_habits", {})).habits
    assert.deepStrictEqual(habits.map((h: any) => [h.id, h.lastDone, h.status]), [[habit, day, { _tag: "Whenever" }]])
    assert.notProperty(habits[0], "rhythm")

    // A new tool joins this test, so its result goes through the same encoding a client sees.
    assert.sameMembers([...called], Object.keys(Tools.tools))
  })

  it("logs habits by name or id, and refuses names, days and undos that don't fit", async () => {
    const refused = async (args: object) => {
      const { result } = await rpc("tools/call", { name: "log_habit", arguments: args })
      // A failure comes back as its JSON in text.
      return result.isError === true ? JSON.parse(result.content[0].text)._tag : "ok"
    }
    const yesterday = "2026-10-20"
    const run = await call("log_habit", { habit: "Run", create: true, date: "2026-10-19" })
    // By name, ignoring case and spaces around it, and by id.
    assert.strictEqual(await call("log_habit", { habit: "  rUN ", date: yesterday }), run)
    assert.strictEqual(await call("log_habit", { habit: run, date: "2026-10-18" }), run)
    await call("log_habit", { habit: "Run", date: "2026-10-18", undone: true })

    assert.strictEqual(await refused({ habit: "Jog" }), "Rejected") // no such habit, no create
    assert.strictEqual(await refused({ habit: "Jog", create: true, undone: true }), "Rejected")
    assert.strictEqual(await refused({ habit: "Run", date: "2026-10-22" }), "Rejected") // after today

    const [listed] = (await call("list_habits", { search: "ru" })).habits
    assert.deepStrictEqual(listed.days, [yesterday, "2026-10-19"])
    assert.strictEqual(listed.lastDone, yesterday)
    assert.lengthOf((await call("list_habits", { search: "jog" })).habits, 0)
  })
})
