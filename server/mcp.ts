import { Config, Effect, Layer, Schema, Stream } from "effect"
import { McpProtocol, McpServer, Tool, Toolkit } from "effect/ai"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import * as Context from "../src/domain/Context.ts"
import * as Habit from "../src/domain/Habit.ts"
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
const PlacementTags = ["Inbox", "Scheduled", "Backlog", "Waiting", "Done", "Canceled"] as const satisfies ReadonlyArray<
  Placement["_tag"]
>

const ContextParam = Schema.String.annotate({
  description: `A context such as "errands" or "calls": where or with what the task gets done. Reuse names already on tasks in list_tasks. A leading @ is optional; it is lowercased, spaces become hyphens, and it is at most 20 characters.`
})
const NotesParam = Schema.String.annotate({
  description: "Free text kept with the task, such as a phone number, an address or the first step. Up to 5000 characters; line breaks are kept."
})
const ProjectParam = ProjectId.annotate({ description: "The id of an open project, from list_tasks or create_project" })

export const Tools = Toolkit.make(
  Tool.make("list_tasks", {
    description: "List tasks with their ids, placements, contexts, project ids and notes, plus the projects and today's date. Filters are optional and combine: a task is listed only if it matches every one given. Tasks come back in list order, the order the app shows them in every list; reorder_task changes it. Open tasks scheduled before today are leftovers awaiting a decision. Open tasks in the Inbox were captured without a decision; they leave it when moved to a day, the backlog, waiting, done or dropped. Waiting tasks can't be done yet: they stay off every day until their date, the day to check back. From that day the app asks the user about them again alongside the Inbox, but they stay Waiting with that date until moved. The first three open tasks on today, in list order, are the day's three: the ones that matter most. Each task done today has taken one of the three, so with one done the first two are, and so on. A task's deferrals is how often it was moved to a later day, skips is how often the user passed it over while sorting leftovers or the inbox, and firstPlanned is the earliest day it was scheduled for: a task still scheduled long after that is being put off. Contexts are optional tags. A project's next action is its first open task in the list.",
    parameters: Schema.Struct({
      includeClosed: Schema.optional(Schema.Boolean).annotate({
        description: "Also include done and dropped tasks, and closed projects"
      }),
      placements: Schema.optional(Schema.Array(Schema.Literals(PlacementTags))).annotate({
        description: `Only tasks with one of these placement tags. Given, it decides on its own whether closed tasks are included, so ["Done"] lists done tasks without includeClosed.`
      }),
      from: Schema.optional(LocalDate.LocalDate).annotate({
        description: `Only tasks whose placement date (Scheduled, Waiting or Done) is on or after this YYYY-MM-DD day; tasks without a date are left out. Today is placements ["Scheduled"] with from and to both today; leftovers are ["Scheduled"] to yesterday; what got done last week is ["Done"] from and to that week's days.`
      }),
      to: Schema.optional(LocalDate.LocalDate).annotate({
        description: "Only tasks whose placement date is on or before this YYYY-MM-DD day; tasks without a date are left out."
      }),
      context: Schema.optional(ContextParam),
      project: Schema.optional(ProjectId.annotate({ description: "Only this project's tasks" })),
      search: Schema.optional(Schema.String).annotate({
        description: "Only tasks whose title or notes contain this text, ignoring case"
      })
    }),
    success: Schema.Unknown,
    failure: Failure,
    failureMode: "return"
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
    description: "Move a task anywhere: reschedule, defer, backlog, put on hold until a day to check back (Waiting, for something the user can't do yet; put what it waits on in its notes), complete (Done on a date), drop (Canceled), or reopen. The app reopens a task done today onto today, and one done on an earlier day into the Backlog rather than back onto that day as a leftover.",
    parameters: Schema.Struct({ id: TaskId, to: PlacementParam }),
    failure: Failure,
    failureMode: "return"
  }),
  Tool.make("reorder_task", {
    description: "Put a task right before or after another one in list order, which every list in the app shares, so it changes the task's place on its day, in the backlog and in its project. To make a task one of today's three, put it before the first open task on today.",
    parameters: Schema.Struct({
      id: TaskId,
      anchor: TaskId.annotate({ description: "The task to put it next to" }),
      side: Schema.Literals(["before", "after"])
    }),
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
  Tool.make("list_habits", {
    description: "List habits: things done now and then, kept to answer \"when did I last do that?\". Each has its id, name, the days it was done (latest first), and lastDone. Its rhythm, if any, says how often it's meant to happen: done again no sooner than min days after the last time, and no later than max days (no max means never late). With times, the window counts from the times-th last time instead, so {min:7,max:7,times:3} is three times in any 7 days. status says where it stands today: Whenever (no rhythm, never due), Resting (too soon, until a day), Ready (worth doing, due by a day or never late), Due (today is the last day), Late (by days), or PutOff (the user said not yet, asks again on a day). Habits are never on a day or in the Inbox, and they have no streaks.",
    parameters: Schema.Struct({
      search: Schema.optional(Schema.String).annotate({ description: "Only habits whose name contains this text, ignoring case" }),
      includeArchived: Schema.optional(Schema.Boolean).annotate({ description: "Also include habits the user stopped tracking" })
    }),
    success: Schema.Unknown,
    failure: Failure,
    failureMode: "return"
  }).annotate(Tool.Readonly, true),
  Tool.make("log_habit", {
    description: "Record that the user did a habit, today unless a date is given, or take a day back off with undone. Logging the same day twice changes nothing. Logging clears a not-yet put-off. Name the habit by id or by its name from list_habits; a name that matches no habit is refused unless create is true, which starts tracking a new habit with that name (with no rhythm; the user sets one in the app). Returns the habit's id.",
    parameters: Schema.Struct({
      habit: Schema.String.annotate({ description: "The habit's id or name, from list_habits. Names match ignoring case." }),
      date: Schema.optional(LocalDate.LocalDate).annotate({ description: "The YYYY-MM-DD day it was done. Defaults to today; can't be after today." }),
      undone: Schema.optional(Schema.Boolean).annotate({ description: "Take this day back off instead" }),
      create: Schema.optional(Schema.Boolean).annotate({ description: "Start tracking a new habit when no habit has this name. Only when the user wants it tracked." })
    }),
    success: Habit.HabitId,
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
    list_tasks: Effect.fnUntraced(function*(filters) {
      const { includeClosed, placements, from, to, project } = filters
      const book = yield* currentBook
      const wanted = filters.context === undefined ? undefined : yield* context(filters.context)
      const search = filters.search?.trim().toLowerCase()
      const tasks = [...book.tasks.values()].filter((t) =>
        (placements === undefined ? includeClosed || isOpen(t.placement) : placements.includes(t.placement._tag)) &&
        ((from === undefined && to === undefined) ||
          ("date" in t.placement && (from === undefined || t.placement.date >= from) &&
            (to === undefined || t.placement.date <= to))) &&
        (wanted === undefined || t.context === wanted) &&
        (project === undefined || t.project === project) &&
        (!search || t.title.toLowerCase().includes(search) || t.notes?.toLowerCase().includes(search) === true)
      )
      const projects = [...book.projects.values()].filter((p) => includeClosed || !p.closed)
      // MCP sends results as JSON, which has no undefined, and fails the call on any: unset fields are left out.
      return JSON.parse(JSON.stringify({ today: yield* LocalDate.today, tasks, projects }))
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
    reorder_task: ({ id, anchor, side }) =>
      id === anchor
        ? Effect.fail(new Rejected({ message: "A task can't be put next to itself: pick another task as the anchor." }))
        : store.reorder(id, anchor, side),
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
    list_habits: Effect.fnUntraced(function*({ search, includeArchived }) {
      const book = yield* currentBook
      const today = yield* LocalDate.today
      const wanted = search?.trim().toLowerCase()
      const habits = [...book.habits.values()]
        .filter((h) => (includeArchived || !h.archived) && (!wanted || h.name.toLowerCase().includes(wanted)))
        .map((h) => ({
          id: h.id,
          name: h.name,
          rhythm: h.rhythm,
          lastDone: h.days.find((d) => d <= today),
          days: h.days,
          status: Habit.status(h, today),
          putOff: h.putOff,
          ...(h.archived ? { archived: true } : {})
        }))
      return JSON.parse(JSON.stringify({ today, habits }))
    }),
    log_habit: Effect.fnUntraced(function*({ habit: named, date, undone, create }) {
      const today = yield* LocalDate.today
      const day = date ?? today
      if (day > today) return yield* new Rejected({ message: `${day} is after today (${today}): log a day that has come.` })
      const habits = [...(yield* currentBook).habits.values()].filter((h) => !h.archived)
      const key = named.trim().toLowerCase()
      const found = habits.find((h) => h.id === named) ?? habits.find((h) => h.name.toLowerCase() === key)
      if (found !== undefined) {
        yield* store.logHabit(found.id, day, undone !== true)
        return found.id
      }
      if (create !== true || undone === true) {
        const names = habits.map((h) => `"${h.name}"`).join(", ") || "none yet"
        return yield* new Rejected({
          message: `No habit is called "${named}". Habits: ${names}. Pass create: true to start tracking it as a new one.`
        })
      }
      const id = yield* store.addHabit(named)
      yield* store.logHabit(id, day)
      return id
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

/** The MCP endpoint at /mcp over whichever task store it's given, without sign-in. */
export const McpHttp = McpServer.layerHttp({
  name: "whatdo",
  version: "0.0.0",
  path: "/mcp",
  protocols: [McpProtocol.v2025_11_25, McpProtocol.v2025_06_18, McpProtocol.v2025_03_26],
  registrations: McpServer.toolkit(Tools).pipe(Layer.provideMerge(ToolsLive))
})

/** Acts as the account's device; connecting a client takes the account's GitHub sign-in. */
export const Mcp = Layer.unwrap(Effect.gen(function*() {
  const { key, user } = yield* Account
  const identity = EventLog.decodeIdentityString(key)
  const port = yield* Config.Port("PORT").pipe(Config.withDefault(3000))
  const oauth = yield* OAuth.make(key, user)
  const mcp = McpHttp.pipe(
    Layer.provide(Storage.syncTo(Effect.succeed(`ws://localhost:${port}/sync`)).pipe(Layer.provideMerge(TaskStore.layer))),
    Layer.provide(Layer.merge(EventJournal.layerMemory, Layer.succeed(EventLog.Identity, identity))),
    Layer.provide(oauth.requireToken)
  )
  return Layer.merge(mcp, oauth.routes)
}).pipe(Effect.orDie))
