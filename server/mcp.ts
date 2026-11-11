import { Config, Effect, Layer, Schema, Stream } from "effect"
import { McpProtocol, McpServer, Tool, Toolkit } from "effect/ai"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import * as LocalDate from "../src/domain/LocalDate.ts"
import { isOpen, Placement, TaskId, TaskNotFound } from "../src/domain/Task.ts"
import * as TaskBook from "../src/domain/TaskBook.ts"
import * as Storage from "../src/store/Storage.ts"
import { InvalidTitle, StorageError, TaskStore } from "../src/store/TaskStore.ts"
import { Account } from "./account.ts"
import * as OAuth from "./oauth.ts"

// A remote MCP endpoint at /mcp, behind OAuth (see oauth.ts). It acts as one more device: it holds the account's
// sync key, keeps the journal in memory, and syncs with this same server over /sync. Holding the key
// here means this process can read that store's tasks; the sync storage itself stays encrypted.
// ponytail: in-memory journal re-downloads the whole store on every start; use SqlEventJournal if that gets slow.

const Failure = Schema.Union([InvalidTitle, TaskNotFound, StorageError])
const PlacementParam = Placement.annotate({
  description: `{"_tag":"Scheduled","date":"YYYY-MM-DD"} | {"_tag":"Backlog"} | {"_tag":"Done","date":"YYYY-MM-DD"} | {"_tag":"Canceled"}`
})

const Tools = Toolkit.make(
  Tool.make("list_tasks", {
    description: "List tasks with their ids, placements, contexts and project ids, plus the projects and today's date. Open tasks scheduled before today are leftovers awaiting a decision. Open tasks without a context are still to be processed. A project's next action is its first open task in the list.",
    parameters: Schema.Struct({
      includeClosed: Schema.optional(Schema.Boolean).annotate({
        description: "Also include done and canceled tasks, and closed projects"
      })
    }),
    success: Schema.Unknown
  }).annotate(Tool.Readonly, true),
  Tool.make("add_task", {
    description: "Create a task on a day or in the backlog. Returns its id.",
    parameters: Schema.Struct({ title: Schema.String, placement: PlacementParam }),
    success: TaskId,
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("rename_task", {
    description: "Change a task's title.",
    parameters: Schema.Struct({ id: TaskId, title: Schema.String }),
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("move_task", {
    description: "Move a task anywhere: reschedule, defer, backlog, complete (Done on a date), cancel, or reopen.",
    parameters: Schema.Struct({ id: TaskId, to: PlacementParam }),
    failure: Failure,
    failureMode: "return"
  })
)

const ToolsLive = Tools.toLayer(Effect.gen(function*() {
  const store = yield* TaskStore
  return Tools.of({
    list_tasks: ({ includeClosed }) =>
      Effect.gen(function*() {
        const book = yield* store.changes.pipe(
          Stream.runHead,
          Effect.map((b) => b._tag === "Some" ? b.value : TaskBook.empty)
        )
        const tasks = [...book.tasks.values()].filter((t) => includeClosed || isOpen(t.placement))
        const projects = [...book.projects.values()].filter((p) => includeClosed || !p.closed)
        return { today: yield* LocalDate.today, tasks, projects }
      }),
    add_task: ({ title, placement }) => store.add(title, placement),
    rename_task: ({ id, title }) => store.rename(id, title),
    move_task: ({ id, to }) => store.move(id, to)
  })
}))

/** Acts as the account's device; connecting a client takes the account's GitHub sign-in. */
export const Mcp = Layer.unwrap(Effect.gen(function*() {
  const { key, user } = yield* Account
  const identity = EventLog.decodeIdentityString(key)
  const port = yield* Config.Port("PORT").pipe(Config.withDefault(3000))
  const oauth = yield* OAuth.make(key, user)
  const mcp = McpServer.layerHttp({
    name: "whatdo",
    version: "0.0.0",
    path: "/mcp",
    protocols: [McpProtocol.v2025_11_25, McpProtocol.v2025_06_18, McpProtocol.v2025_03_26],
    registrations: McpServer.toolkit(Tools).pipe(Layer.provideMerge(ToolsLive))
  }).pipe(
    Layer.provide(Storage.syncTo(Effect.succeed(`ws://localhost:${port}/sync`)).pipe(Layer.provideMerge(TaskStore.layer))),
    Layer.provide(Layer.merge(EventJournal.layerMemory, Layer.succeed(EventLog.Identity, identity))),
    Layer.provide(oauth.requireToken)
  )
  return Layer.merge(mcp, oauth.routes)
}).pipe(Effect.orDie))
