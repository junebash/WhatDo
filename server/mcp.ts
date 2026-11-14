import { Config, Effect, Layer, Schema, Stream } from "effect"
import { McpProtocol, McpServer, Tool, Toolkit } from "effect/ai"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import * as Context from "../src/domain/Context.ts"
import * as LocalDate from "../src/domain/LocalDate.ts"
import { ProjectId } from "../src/domain/Project.ts"
import { backlog, inbox, isOpen, Placement, TaskId, TaskNotFound } from "../src/domain/Task.ts"
import * as TaskBook from "../src/domain/TaskBook.ts"
import * as Storage from "../src/store/Storage.ts"
import { InvalidNotes, InvalidTitle, StorageError, TaskStore } from "../src/store/TaskStore.ts"
import { Account } from "./account.ts"
import * as OAuth from "./oauth.ts"

// A remote MCP endpoint at /mcp, behind OAuth (see oauth.ts). It acts as one more device: it holds the account's
// sync key, keeps the journal in memory, and syncs with this same server over /sync. Holding the key
// here means this process can read that store's tasks; the sync storage itself stays encrypted.
// ponytail: in-memory journal re-downloads the whole store on every start; use SqlEventJournal if that gets slow.

/** The request names something that can't be done, with a message saying what to change. */
class Rejected extends Schema.TaggedError<Rejected>()("Rejected", { message: Schema.String }) {}

const Failure = Schema.Union([InvalidTitle, InvalidNotes, TaskNotFound, StorageError, Rejected])
// Clients write the inbox and waiting as their own tags; how the journal stores them is the store's business.
const placements = `{"_tag":"Inbox"} | {"_tag":"Scheduled","date":"YYYY-MM-DD"} | {"_tag":"Backlog"} | {"_tag":"Waiting","date":"YYYY-MM-DD"} | {"_tag":"Done","date":"YYYY-MM-DD"} | {"_tag":"Canceled"}`
const PlacementParam = Schema.toType(Placement).annotate({ description: placements })

const ContextParam = Schema.String.annotate({
  description: `A context such as "errands" or "calls": where or with what the task gets done. Reuse names already on tasks in list_tasks. A leading @ is optional; it is lowercased, spaces become hyphens, and it is at most 20 characters.`
})
const NotesParam = Schema.String.annotate({
  description: "Free text kept with the task, such as a phone number, an address or the first step. Up to 5000 characters; line breaks are kept."
})
const ProjectParam = ProjectId.annotate({ description: "The id of an open project, from list_tasks or create_project" })

export const Tools = Toolkit.make(
  Tool.make("list_tasks", {
    description: "List tasks with their ids, placements, contexts, project ids and notes, plus the projects and today's date. Open tasks scheduled before today are leftovers awaiting a decision. Open tasks in the Inbox were captured without a decision; they leave it when moved to a day, the backlog, done or dropped. Waiting tasks can't be done yet: they stay off every day until their date, the day to check back, when they return to the Inbox for the user to decide again. A task's skips is how often the user passed it over while sorting leftovers or the inbox, and firstPlanned is the earliest day it was scheduled for: a task still scheduled long after that is being put off. Contexts are optional tags. A project's next action is its first open task in the list.",
    parameters: Schema.Struct({
      includeClosed: Schema.optional(Schema.Boolean).annotate({
        description: "Also include done and dropped tasks, and closed projects"
      })
    }),
    success: Schema.Unknown
  }).annotate(Tool.Readonly, true),
  Tool.make("add_task", {
    description: "Create a task. Without a placement it goes to the Inbox, which is right for capturing anything the user hasn't committed to a day; give a placement only when the user said when (or said backlog). A task given a project and no placement goes to the backlog instead, since being a step of a project is already a decision. Optionally with its context and project. Returns its id. Don't write @context in the title; pass it as context. Keep the title short and put details such as a phone number in notes.",
    parameters: Schema.Struct({
      title: Schema.String,
      placement: Schema.optional(PlacementParam.annotate({ description: `Defaults to {"_tag":"Inbox"}, or {"_tag":"Backlog"} with a project. ${placements}` })),
      context: Schema.optional(ContextParam),
      project: Schema.optional(ProjectParam),
      notes: Schema.optional(NotesParam)
    }),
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
    description: "Move a task anywhere: reschedule, defer, backlog, put on hold until a day to check back (Waiting, for something the user can't do yet; put what it waits on in its notes), complete (Done on a date), drop (Canceled), or reopen.",
    parameters: Schema.Struct({ id: TaskId, to: PlacementParam }),
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("set_task_context", {
    description: "Give a task its context, or clear it with null. Contexts are optional tags and don't move a task out of the Inbox. They aren't created separately: one exists while tasks use it.",
    parameters: Schema.Struct({ id: TaskId, context: Schema.NullOr(ContextParam) }),
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("set_task_project", {
    description: "Make a task a step of a project, replacing its current project, or take it out of its project with null.",
    parameters: Schema.Struct({ id: TaskId, project: Schema.NullOr(ProjectParam) }),
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("set_task_notes", {
    description: "Replace a task's notes, or clear them with null. To add to existing notes, read them with list_tasks and pass the whole text.",
    parameters: Schema.Struct({ id: TaskId, notes: Schema.NullOr(NotesParam) }),
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("create_project", {
    description: "Create a project: an outcome that takes more than one task. Returns its id. It has no next action until a task is added to it with add_task or set_task_project.",
    parameters: Schema.Struct({ name: Schema.String }),
    success: ProjectId,
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("close_project", {
    description: "Finish or drop a project. Its tasks stay where they are. A closed project can't be reopened.",
    parameters: Schema.Struct({ id: ProjectId }),
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("make_next_action", {
    description: "Make an open task its project's next action, by moving it ahead of the project's other open tasks in the list. Does nothing if it already is.",
    parameters: Schema.Struct({ id: TaskId }),
    failure: Failure,
    failureMode: "return"
  })
)

export const ToolsLive = Tools.toLayer(Effect.gen(function*() {
  const store = yield* TaskStore
  const currentBook = store.changes.pipe(
    Stream.runHead,
    Effect.map((b) => b._tag === "Some" ? b.value : TaskBook.empty)
  )
  // Tasks may only join projects that exist and are open: the store takes any id, which a misremembered one
  // would leave pointing at nothing.
  const openProject = Effect.fnUntraced(function*(id: ProjectId) {
    const project = (yield* currentBook).projects.get(id)
    if (project === undefined || project.closed) {
      return yield* new Rejected({ message: `No open project has id ${id}. list_tasks shows the open projects.` })
    }
    return project.id
  })
  const context = (raw: string) => {
    const normalized = Context.normalize(raw)
    return normalized === undefined
      ? Effect.fail(new Rejected({ message: `"${raw}" is not a context: use a short word such as "errands".` }))
      : Effect.succeed(normalized)
  }
  return Tools.of({
    list_tasks: ({ includeClosed }) =>
      Effect.gen(function*() {
        const book = yield* currentBook
        const tasks = [...book.tasks.values()].filter((t) => includeClosed || isOpen(t.placement))
        const projects = [...book.projects.values()].filter((p) => includeClosed || !p.closed)
        return { today: yield* LocalDate.today, tasks, projects }
      }),
    add_task: Effect.fnUntraced(function*({ title, placement, context: rawContext, project, notes }) {
      const extras = {
        context: rawContext === undefined ? undefined : yield* context(rawContext),
        project: project === undefined ? undefined : yield* openProject(project),
        notes
      }
      return yield* store.add(title, placement ?? (extras.project === undefined ? inbox : backlog), extras)
    }),
    rename_task: ({ id, title }) => store.rename(id, title),
    move_task: ({ id, to }) => store.move(id, to),
    set_task_context: Effect.fnUntraced(function*({ id, context: raw }) {
      yield* store.setContext(id, raw === null ? undefined : yield* context(raw))
    }),
    set_task_project: Effect.fnUntraced(function*({ id, project }) {
      yield* store.setProject(id, project === null ? undefined : yield* openProject(project))
    }),
    set_task_notes: ({ id, notes }) => store.setNotes(id, notes ?? ""),
    create_project: ({ name }) => store.createProject(name),
    close_project: Effect.fnUntraced(function*({ id }) {
      if (!(yield* currentBook).projects.has(id)) return yield* new Rejected({ message: `No project has id ${id}.` })
      yield* store.closeProject(id)
    }),
    make_next_action: Effect.fnUntraced(function*({ id }) {
      const book = yield* currentBook
      const task = book.tasks.get(id)
      if (task === undefined) return yield* new TaskNotFound({ id })
      if (!isOpen(task.placement)) {
        return yield* new Rejected({ message: "Only an open task can be a next action. Reopen it with move_task first." })
      }
      const steps = TaskBook.projects(book).find((entry) => entry.project.id === task.project)?.steps
      if (steps === undefined) {
        return yield* new Rejected({ message: "The task isn't in an open project. Use set_task_project first." })
      }
      const [first] = steps
      if (first !== undefined && first.id !== id) yield* store.reorder(id, first.id, "before")
    })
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
