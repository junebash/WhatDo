/**
 * Shared test vectors: inputs to the domain and what it makes of them, written to `vectors/` as JSON so another
 * implementation of the domain (the Swift core, natively and as Wasm) can be held to the same answers. The format is
 * described in `vectors/README.md`; `npm run vectors` rewrites the files from the inputs below.
 */
import { Schema } from "effect"
import * as Context from "./Context.ts"
import * as Habit from "./Habit.ts"
import * as LocalDate from "./LocalDate.ts"
import * as Task from "./Task.ts"
import * as TaskBook from "./TaskBook.ts"
import { type TaskEvent, TaskEvents } from "./TaskEvents.ts"

// ─── Rendering ───────────────────────────────────────────────────────────────────────────────────────────────

/** Through JSON and back, so absent optional fields are left out exactly as they are in the files. */
const plain = (value: unknown): unknown => JSON.parse(JSON.stringify(value))

export const serialize = (value: unknown): string => `${JSON.stringify(value, null, 2)}\n`

const decodeEvent = (json: unknown): TaskEvent => {
  const { _tag, payload } = json as { readonly _tag: string; readonly payload: unknown }
  const event = (TaskEvents.events as Record<string, { readonly payload: Schema.Top } | undefined>)[_tag]
  if (event === undefined) throw new Error(`Unknown event ${_tag}`)
  // The decoded (type) side: the shape the reducer receives, which is what goes across the Wasm boundary.
  const decoded = Schema.decodeUnknownSync(Schema.toType(event.payload) as Schema.Codec<unknown>)(payload, {
    onExcessProperty: "error"
  })
  return { _tag, payload: decoded } as TaskEvent
}

export interface BookInputs {
  readonly description: string
  readonly events: ReadonlyArray<{ readonly at: number; readonly event: unknown }>
  /** The days to read the views on, each with the day `contexts` counts recent tasks from. */
  readonly views: ReadonlyArray<{ readonly today: string; readonly since: string }>
}

const ids = (items: ReadonlyArray<{ readonly id: string }>) => items.map((item) => item.id)

const views = (book: TaskBook.TaskBook, today: LocalDate.LocalDate, since: LocalDate.LocalDate) => {
  const habits = TaskBook.habits(book)
  return {
    today,
    since,
    scheduledOn: ids(TaskBook.scheduledOn(book, today)),
    doneOn: ids(TaskBook.doneOn(book, today)),
    leftovers: ids(TaskBook.leftovers(book, today)),
    upcoming: ids(TaskBook.upcoming(book, today)),
    backlog: ids(TaskBook.backlog(book)),
    waiting: ids(TaskBook.waiting(book, today)),
    checkBack: ids(TaskBook.checkBack(book, today)),
    inbox: ids(TaskBook.inbox(book)),
    contexts: TaskBook.contexts(book),
    contextsSince: TaskBook.contexts(book, since),
    projects: TaskBook.projects(book).map(({ project, steps }) => ({ id: project.id, steps: ids(steps) })),
    habits: habits.map((habit) => ({
      id: habit.id,
      status: Habit.status(habit, today),
      lateness: Habit.lateness(habit, today)
    })),
    habitsByLateness: ids([...habits].sort(Habit.byLateness(today))),
    habitsDoneOn: ids(TaskBook.habitsDoneOn(book, today)),
    doneBefore: TaskBook.doneBefore(book, today).map((day) => ({
      date: day.date,
      tasks: ids(day.tasks),
      habits: ids(day.habits)
    })),
    daysPutOff: Object.fromEntries(Array.from(book.tasks.values(), (task) => [task.id, Task.daysPutOff(task, today)]))
  }
}

/** A book vector: its events, the book they replay to, and every view of it on each of its days. */
export const renderBook = (inputs: BookInputs): unknown => {
  const recorded: Array<TaskBook.Recorded> = inputs.events.map(({ at, event }) => ({ at, event: decodeEvent(event) }))
  const book = TaskBook.replay(recorded)
  return plain({
    description: inputs.description,
    events: recorded,
    book: {
      tasks: Array.from(book.tasks.values()),
      projects: Array.from(book.projects.values()),
      habits: Array.from(book.habits.values())
    },
    views: inputs.views.map(({ today, since }) => views(book, LocalDate.LocalDate.make(today), LocalDate.LocalDate.make(since)))
  })
}

export interface LocalDateInputs {
  readonly addDays: ReadonlyArray<{ readonly date: string; readonly days: number }>
  readonly daysBetween: ReadonlyArray<{ readonly from: string; readonly to: string }>
  readonly weekday: ReadonlyArray<{ readonly date: string }>
  readonly startOfMonth: ReadonlyArray<{ readonly date: string; readonly months: number }>
  readonly daysOfMonth: ReadonlyArray<{ readonly date: string }>
}

const day = (s: string) => LocalDate.LocalDate.make(s)

export const renderLocalDate = (inputs: LocalDateInputs): unknown =>
  plain({
    addDays: inputs.addDays.map(({ date, days }) => ({ date, days, result: LocalDate.addDays(day(date), days) })),
    daysBetween: inputs.daysBetween.map(({ from, to }) => ({ from, to, result: LocalDate.daysBetween(day(from), day(to)) })),
    weekday: inputs.weekday.map(({ date }) => ({ date, result: LocalDate.weekday(day(date)) })),
    startOfMonth: inputs.startOfMonth.map(({ date, months }) => ({
      date,
      months,
      result: LocalDate.startOfMonth(day(date), months)
    })),
    daysOfMonth: inputs.daysOfMonth.map(({ date }) => ({ date, result: LocalDate.daysOfMonth(day(date)) }))
  })

export interface ContextInputs {
  readonly normalize: ReadonlyArray<{ readonly raw: string }>
  readonly extract: ReadonlyArray<{ readonly text: string }>
}

export const renderContext = (inputs: ContextInputs): unknown =>
  plain({
    normalize: inputs.normalize.map(({ raw }) => ({ raw, result: Context.normalize(raw) ?? null })),
    extract: inputs.extract.map(({ text }) => {
      const { title, context } = Context.extract(text)
      return { text, title, context: context ?? null }
    })
  })

// ─── Inputs ──────────────────────────────────────────────────────────────────────────────────────────────────

type Placement =
  | { readonly _tag: "Inbox" | "Backlog" | "Canceled" }
  | { readonly _tag: "Scheduled" | "Waiting" | "Done"; readonly date: string }

const inbox: Placement = { _tag: "Inbox" }
const backlog: Placement = { _tag: "Backlog" }
const canceled: Placement = { _tag: "Canceled" }
const scheduled = (date: string): Placement => ({ _tag: "Scheduled", date })
const waiting = (date: string): Placement => ({ _tag: "Waiting", date })
const done = (date: string): Placement => ({ _tag: "Done", date })

type Event = { readonly _tag: string; readonly payload: Record<string, unknown> }
const event = (_tag: string, payload: Record<string, unknown>): Event => ({ _tag, payload })

const created = (id: string, placement: Placement, extras: Record<string, string> = {}) =>
  event("TaskCreated", { id, title: id, placement, ...extras })
const moved = (id: string, to: Placement) => event("TaskMoved", { id, to })
const restored = (id: string, to: Placement, deferrals: number, firstPlanned?: string) =>
  event("TaskMoved", { id, to, restore: { deferrals, ...(firstPlanned === undefined ? {} : { firstPlanned }) } })
const renamed = (id: string, title: string) => event("TaskRenamed", { id, title })
const reordered = (id: string, anchor: string, side: "before" | "after") => event("TaskReordered", { id, anchor, side })
const contextSet = (id: string, context?: string) => event("TaskContextSet", { id, ...(context ? { context } : {}) })
const projectSet = (id: string, project?: string) => event("TaskProjectSet", { id, ...(project ? { project } : {}) })
const notesSet = (id: string, notes?: string) => event("TaskNotesSet", { id, ...(notes ? { notes } : {}) })
const skipped = (id: string) => event("TaskSkipped", { id })
const unskipped = (id: string) => event("TaskSkipUndone", { id })
const restarted = (id: string) => event("TaskRestarted", { id })
const projectCreated = (id: string, name = id) => event("ProjectCreated", { id, name })
const projectClosed = (id: string) => event("ProjectClosed", { id })
type Rhythm = { readonly min: number; readonly max?: number; readonly times?: number }
const habitCreated = (id: string, rhythm?: Rhythm, name = id) =>
  event("HabitCreated", { id, name, ...(rhythm ? { rhythm } : {}) })
const habitRenamed = (id: string, name: string) => event("HabitRenamed", { id, name })
const rhythmSet = (id: string, rhythm?: Rhythm) => event("HabitRhythmSet", { id, ...(rhythm ? { rhythm } : {}) })
const logged = (id: string, date: string) => event("HabitLogged", { id, date })
const unlogged = (id: string, date: string) => event("HabitLogged", { id, date, undone: true })
const putOff = (id: string, until: string, on: string) => event("HabitPutOff", { id, putOff: { until, on } })
const askAgain = (id: string) => event("HabitPutOff", { id })
const archived = (id: string, value = true) => event("HabitArchived", { id, archived: value })

// One minute apart from a fixed start, so `createdAt` is checked and never ties.
const start = Date.UTC(2026, 9, 1, 16)
const recorded = (events: ReadonlyArray<Event>) => events.map((event, i) => ({ at: start + i * 60_000, event }))

/** Each day with `contexts` counting tasks finished in the 30 days before it, as the app offers them. */
const on = (...days: ReadonlyArray<string>) =>
  days.map((today) => ({ today, since: LocalDate.addDays(LocalDate.LocalDate.make(today), -30) }))

const today = "2026-10-21"
const yesterday = "2026-10-20"
const tomorrow = "2026-10-22"

export const bookVectors: Record<string, BookInputs> = {
  "deferrals": {
    description:
      "A deferral counts only when a task on a day moves to a later day. Earlier days, other placements, and coming " +
      "back to a day from anywhere else don't count, and done, dropped or waiting tasks keep the count they had.",
    events: recorded([
      created("a", scheduled(yesterday)),
      moved("a", scheduled(today)),
      moved("a", scheduled(tomorrow)),
      moved("a", scheduled(today)),
      moved("a", backlog),
      moved("a", scheduled(tomorrow)),
      moved("a", scheduled(tomorrow)),
      created("b", inbox),
      moved("b", scheduled(tomorrow)),
      moved("b", done(tomorrow)),
      moved("b", scheduled("2026-10-30")),
      created("c", scheduled(today)),
      moved("c", waiting("2026-10-25")),
      moved("c", scheduled("2026-10-28")),
      moved("c", scheduled("2026-10-29")),
      moved("c", canceled)
    ]),
    views: on(today)
  },
  "first-planned": {
    description:
      "How long a task has been put off counts from the earliest day it was planned for, only while it's on a day. " +
      "The inbox and the backlog remember that day; waiting forgets it, so time on hold isn't time putting it off.",
    events: recorded([
      created("carried", scheduled("2026-10-10")),
      moved("carried", scheduled("2026-10-15")),
      moved("carried", scheduled(today)),
      created("pulled in", scheduled("2026-10-30")),
      moved("pulled in", scheduled("2026-10-12")),
      created("captured", inbox),
      moved("captured", scheduled("2026-10-18")),
      created("ahead", scheduled(tomorrow)),
      created("unplanned", inbox),
      created("back from the inbox", inbox),
      moved("back from the inbox", scheduled("2026-10-01")),
      moved("back from the inbox", inbox),
      created("parked", scheduled("2026-10-01")),
      moved("parked", backlog),
      created("unparked", scheduled("2026-10-05")),
      moved("unparked", backlog),
      moved("unparked", scheduled(today)),
      created("finished", scheduled("2026-10-01")),
      moved("finished", done(today)),
      created("waited", scheduled("2026-10-10")),
      moved("waited", waiting(yesterday)),
      moved("waited", scheduled(today)),
      created("waiting", scheduled("2026-10-10")),
      moved("waiting", waiting(tomorrow)),
      created("created waiting", waiting(tomorrow))
    ]),
    views: on(today, "2026-11-30")
  },
  "undo-move": {
    description:
      "A move with `restore` takes an earlier one back: the task returns to `to` with the deferrals and first planned " +
      "day it had, which may be none, whatever the move in between did to them. Skips and tags are untouched.",
    events: recorded([
      created("carried", scheduled("2026-10-10")),
      moved("carried", scheduled(yesterday)),
      created("rewritten", scheduled("2026-10-10")),
      restarted("rewritten"),
      created("captured", inbox, { context: "calls" }),
      skipped("captured"),
      created("held", waiting(tomorrow)),
      // Each is moved, then put back as it was before the move.
      moved("carried", scheduled("2026-11-01")),
      restored("carried", scheduled(yesterday), 1, "2026-10-10"),
      moved("rewritten", done(today)),
      restored("rewritten", scheduled("2026-10-10"), 0),
      moved("captured", scheduled(today)),
      restored("captured", inbox, 0),
      moved("held", scheduled(today)),
      restored("held", waiting(tomorrow), 0),
      // A restore is applied as given, even one that names a first planned day the task never had.
      created("odd", backlog),
      restored("odd", scheduled(today), 4, "2026-09-01"),
      restored("ghost", scheduled(today), 1, "2026-10-01")
    ]),
    views: on(today)
  },
  "skips-and-restart": {
    description:
      "Skips count up and are taken back one at a time, never below zero, and only for a task that exists. Restarting " +
      "forgets skips and the first planned day but keeps deferrals; planning it again starts counting from there.",
    events: recorded([
      created("a", scheduled("2026-10-10")),
      moved("a", scheduled("2026-10-12")),
      skipped("a"),
      skipped("a"),
      skipped("a"),
      unskipped("a"),
      created("b", inbox),
      unskipped("b"),
      skipped("b"),
      skipped("ghost"),
      unskipped("ghost"),
      restarted("ghost"),
      created("c", scheduled("2026-10-10")),
      moved("c", scheduled("2026-10-12")),
      skipped("c"),
      restarted("c"),
      created("d", scheduled("2026-10-10")),
      skipped("d"),
      skipped("d"),
      restarted("d"),
      moved("d", scheduled(yesterday)),
      skipped("d")
    ]),
    views: on(today)
  },
  "views": {
    description:
      "Every open or finished task is in exactly one task view on a given day, and which one moves as the day does: " +
      "a day's tasks become leftovers, and waiting tasks come back to check on, the longest waiting first.",
    events: recorded([
      created("old", scheduled("2026-10-18")),
      created("late", scheduled(yesterday)),
      created("now", scheduled(today)),
      created("next", scheduled(tomorrow)),
      created("next week", scheduled("2026-10-28")),
      created("someday", backlog),
      created("finished", scheduled(today)),
      moved("finished", done(today)),
      created("finished early", scheduled(tomorrow)),
      moved("finished early", done(yesterday)),
      created("dropped", scheduled(yesterday)),
      moved("dropped", canceled),
      created("check back today", waiting(today)),
      created("check back next week", inbox),
      moved("check back next week", waiting("2026-10-28")),
      created("check back late", waiting("2026-10-19")),
      created("check back tomorrow", waiting(tomorrow)),
      created("captured", inbox),
      // Later in list order but earlier in date: date views sort by date, keeping list order for the same day.
      created("older still", scheduled("2026-10-17")),
      created("also late", scheduled(yesterday)),
      created("waited longest", waiting("2026-10-02"))
    ]),
    views: on(yesterday, today, tomorrow, "2026-10-28")
  },
  "reorder": {
    description:
      "A reorder puts a task right before or after its anchor in list order, which every view keeps. One that names " +
      "a missing task or anchor, or anchors a task to itself, changes nothing.",
    events: recorded([
      created("a", scheduled(today)),
      created("b", backlog),
      created("c", scheduled(today)),
      created("d", scheduled(today)),
      created("e", inbox),
      reordered("d", "a", "before"),
      reordered("a", "c", "after"),
      reordered("c", "ghost", "before"),
      reordered("ghost", "c", "before"),
      reordered("c", "c", "after"),
      reordered("e", "d", "before"),
      reordered("e", "a", "after"),
      reordered("b", "d", "after"),
      moved("b", scheduled(today)),
      // Created after the reorders: it goes at the end.
      created("f", scheduled(today))
    ]),
    views: on(today)
  },
  "unknown-and-duplicates": {
    description:
      "Events for tasks, projects or habits that don't exist yet are skipped, and a second create with an id already " +
      "taken is ignored, keeping the first one's fields and its createdAt.",
    events: recorded([
      moved("ghost", done(today)),
      renamed("ghost", "Boo"),
      contextSet("ghost", "home"),
      projectSet("ghost", "p"),
      notesSet("ghost", "Hello"),
      created("a", backlog),
      created("a", scheduled(today), { context: "home" }),
      projectClosed("early"),
      projectCreated("early", "Early"),
      projectCreated("p", "First"),
      projectCreated("p", "Second"),
      habitRenamed("h", "Too soon"),
      rhythmSet("h", { min: 1 }),
      logged("h", yesterday),
      putOff("h", tomorrow, today),
      archived("h"),
      habitCreated("h", undefined, "Stretch"),
      habitCreated("h", { min: 7 }, "Again")
    ]),
    views: on(today)
  },
  "contexts": {
    description:
      "A context exists while open tasks carry it, waiting ones included. With `since`, tasks done on or after that " +
      "day count too; dropped tasks and those done before it don't. Clearing or changing a task's context forgets it.",
    events: recorded([
      created("a", backlog, { context: "home" }),
      created("b", scheduled(today), { context: "errands" }),
      created("c", backlog, { context: "errands" }),
      created("typo", backlog, { context: "erands" }),
      contextSet("typo", "errands"),
      created("recent", scheduled(yesterday), { context: "calls" }),
      moved("recent", done(yesterday)),
      created("on the edge", scheduled("2026-09-21"), { context: "desk" }),
      moved("on the edge", done("2026-09-21")),
      created("too old", backlog, { context: "garage" }),
      moved("too old", done("2026-09-20")),
      created("dropped", backlog, { context: "someday" }),
      moved("dropped", canceled),
      created("on hold", waiting("2026-11-02"), { context: "waiting-for" }),
      created("cleared", inbox, { context: "zzz" }),
      contextSet("cleared"),
      created("unicode", inbox, { context: "café" })
    ]),
    views: on(today, "2026-10-22")
  },
  "projects": {
    description:
      "A project's steps are its open tasks in list order; the first is its next action. A task can be filed under " +
      "a project not seen yet. A closed project is left out, and closing one that doesn't exist yet does nothing.",
    events: recorded([
      projectCreated("trip", "Trip"),
      projectCreated("garden", "Garden"),
      created("book flights", backlog, { project: "trip" }),
      created("unrelated", scheduled(today)),
      created("renew passport", scheduled(tomorrow)),
      projectSet("renew passport", "trip"),
      created("pack", backlog, { project: "trip" }),
      created("ask a neighbor", waiting("2026-10-30"), { project: "trip" }),
      created("water plants", inbox, { project: "garden" }),
      moved("book flights", done(today)),
      reordered("pack", "renew passport", "before"),
      created("rake", backlog),
      projectSet("rake", "elsewhere"),
      projectCreated("elsewhere", "Elsewhere"),
      created("weed", backlog, { project: "garden" }),
      moved("water plants", canceled),
      projectSet("weed"),
      projectCreated("move", "Move"),
      created("hire van", backlog, { project: "move" }),
      projectClosed("move"),
      projectClosed("move"),
      projectClosed("ghost")
    ]),
    views: on(today)
  },
  "edits": {
    description: "Renaming, notes and projects replace what a task had; an event without the field clears it.",
    events: recorded([
      created("a", inbox, { notes: "Call first\n555-0100", project: "p" }),
      renamed("a", "Call the plumber"),
      notesSet("a", "Ask about Saturday"),
      created("b", backlog, { notes: "Old notes" }),
      notesSet("b"),
      projectSet("a"),
      created("c", inbox, { context: "calls", project: "p", notes: "Keep" }),
      renamed("c", "Renamed twice"),
      renamed("c", "Renamed three times")
    ]),
    views: on(today)
  },
  "placements": {
    description:
      "Any placement can move to any other: reopening done or dropped tasks, waiting from anywhere, back to the inbox.",
    events: recorded([
      created("reopened", scheduled(yesterday)),
      moved("reopened", done(yesterday)),
      moved("reopened", scheduled(today)),
      created("undropped", backlog),
      moved("undropped", canceled),
      moved("undropped", inbox),
      created("back and forth", inbox),
      moved("back and forth", waiting(tomorrow)),
      moved("back and forth", backlog),
      moved("back and forth", waiting("2026-10-19")),
      created("done in the inbox", inbox),
      moved("done in the inbox", done(today)),
      created("created done", done("2026-10-01")),
      created("created dropped", canceled),
      created("created on a day", scheduled("2026-10-05")),
      moved("created on a day", scheduled("2026-10-05"))
    ]),
    views: on(today)
  },
  "habit-log": {
    description:
      "A habit keeps each day it was done once, the latest first, whatever order they were logged in. `undone` takes " +
      "a day back off. Renames, rhythms, put-offs and archiving replace what it had; archived habits leave every view.",
    events: recorded([
      logged("run", yesterday),
      habitCreated("run", { min: 2, max: 3 }, "Run"),
      logged("run", "2026-10-18"),
      logged("run", yesterday),
      logged("run", "2026-10-19"),
      logged("run", yesterday),
      unlogged("run", "2026-10-19"),
      unlogged("run", "2026-10-01"),
      logged("run", "2026-09-30"),
      logged("run", "2025-12-31"),
      habitCreated("read", undefined, "Read"),
      logged("read", today),
      habitRenamed("read", "Read a book"),
      rhythmSet("read", { min: 1, max: 1 }),
      habitCreated("floss", { min: 1, max: 2 }, "Floss"),
      rhythmSet("floss"),
      habitCreated("gone", { min: 7 }, "Gone"),
      logged("gone", yesterday),
      archived("gone"),
      habitCreated("back", { min: 7, max: 7 }, "Back"),
      archived("back"),
      archived("back", false),
      habitCreated("asked", { min: 7, max: 7 }, "Asked"),
      putOff("asked", "2026-10-25", yesterday),
      askAgain("asked"),
      created("a task", done(yesterday))
    ]),
    views: on(today)
  },
  "habit-status": {
    description:
      "Where each habit stands, read on several days: whenever, resting, ready (with or without a last day), due on " +
      "its last day, late, put off, N times in a window, never done, days logged ahead of today, max below min.",
    events: recorded([
      habitCreated("whenever", undefined, "Whenever"),
      logged("whenever", "2025-06-01"),
      habitCreated("window", { min: 30, max: 90 }, "Window"),
      logged("window", "2026-09-01"),
      habitCreated("fixed", { min: 7, max: 7 }, "Fixed"),
      logged("fixed", "2026-10-14"),
      habitCreated("open", { min: 30 }, "Open"),
      logged("open", "2025-01-01"),
      habitCreated("never", { min: 7, max: 7 }, "Never"),
      habitCreated("thrice", { min: 7, max: 7, times: 3 }, "Thrice"),
      logged("thrice", "2026-10-15"),
      logged("thrice", "2026-10-19"),
      logged("thrice", yesterday),
      habitCreated("twice so far", { min: 7, max: 7, times: 3 }, "Twice so far"),
      logged("twice so far", "2026-10-19"),
      logged("twice so far", today),
      habitCreated("put off", { min: 7, max: 7 }, "Put off"),
      logged("put off", "2026-10-01"),
      putOff("put off", "2026-10-24", yesterday),
      habitCreated("done since", { min: 7, max: 7 }, "Done since"),
      logged("done since", "2026-10-01"),
      putOff("done since", "2026-10-24", "2026-10-15"),
      logged("done since", "2026-10-18"),
      habitCreated("same day", { min: 2, max: 4 }, "Same day"),
      logged("same day", "2026-10-15"),
      putOff("same day", "2026-10-25", "2026-10-15"),
      habitCreated("ahead", { min: 7, max: 7 }, "Ahead"),
      logged("ahead", "2026-10-10"),
      logged("ahead", "2026-10-23"),
      habitCreated("inverted", { min: 10, max: 3 }, "Inverted"),
      logged("inverted", "2026-10-05"),
      habitCreated("daily", { min: 1, max: 1 }, "Daily"),
      logged("daily", "2026-10-12"),
      habitCreated("loose", { min: 1, max: 7 }, "Loose"),
      logged("loose", "2026-10-17"),
      habitCreated("equal a", { min: 7, max: 7 }, "Equal A"),
      logged("equal a", "2026-10-14"),
      habitCreated("equal b", { min: 14, max: 14 }, "Equal B"),
      logged("equal b", "2026-10-07")
    ]),
    views: on("2026-10-15", yesterday, today, "2026-10-24", "2026-11-30")
  },
  "done-before": {
    description:
      "What got done before a day, one entry per day with any, the latest first: tasks in list order, habits by name " +
      "(compared as `localeCompare` does, so case doesn't come first). Archived habits and dropped tasks aren't in it.",
    events: recorded([
      created("yesterday first", scheduled(yesterday)),
      created("last week", backlog),
      created("today", scheduled(today)),
      created("dropped", scheduled(yesterday)),
      created("yesterday second", inbox),
      moved("yesterday second", done(yesterday)),
      moved("last week", done("2026-10-14")),
      moved("today", done(today)),
      moved("dropped", canceled),
      moved("yesterday first", done(yesterday)),
      habitCreated("bike", undefined, "Bike"),
      habitCreated("apple", undefined, "apple"),
      habitCreated("cello", undefined, "Cello"),
      habitCreated("hidden", undefined, "Hidden"),
      logged("bike", yesterday),
      logged("apple", yesterday),
      logged("cello", yesterday),
      logged("hidden", yesterday),
      logged("apple", "2026-10-10"),
      logged("cello", today),
      archived("hidden")
    ]),
    views: on(today, tomorrow)
  },
  "dates": {
    description:
      "Days counted across month ends, leap days (2028 and 2000 are leap years, 2100 isn't), year ends and a " +
      "daylight-saving change, in put-off days, deferrals, views and habit windows.",
    events: recorded([
      created("leap", scheduled("2028-02-28")),
      moved("leap", scheduled("2028-02-29")),
      created("year end", scheduled("2026-12-31")),
      created("dst", scheduled("2026-03-08")),
      created("century", scheduled("2100-02-28")),
      moved("century", scheduled("2100-03-01")),
      created("y2k", scheduled("2000-02-28")),
      moved("y2k", scheduled("2000-02-29")),
      created("check back on the leap day", waiting("2028-02-29")),
      habitCreated("monthly", { min: 28, max: 31 }, "Monthly"),
      logged("monthly", "2028-01-31"),
      habitCreated("yearly", { min: 365, max: 366 }, "Yearly"),
      logged("yearly", "2027-03-01"),
      habitCreated("new year", { min: 3, max: 3 }, "New year"),
      logged("new year", "2026-12-30")
    ]),
    views: on("2027-01-02", "2028-02-28", "2028-02-29", "2028-03-01", "2100-03-01")
  }
}

const dates = ["2026-10-21", "2028-02-29", "2027-02-28", "2026-12-31", "2026-03-08", "2026-11-01", "2100-02-28", "2000-02-29"]

export const localDateVector: LocalDateInputs = {
  addDays: [
    ...dates.flatMap((date) => [-366, -365, -31, -1, 0, 1, 30, 365].map((days) => ({ date, days }))),
    { date: "2026-01-31", days: 1 },
    { date: "2026-03-01", days: -1 },
    { date: "1999-12-31", days: 1 },
    { date: "2026-10-21", days: 10_000 },
    { date: "2026-10-21", days: -10_000 }
  ],
  daysBetween: [
    { from: "2026-10-21", to: "2026-10-21" },
    { from: "2026-10-20", to: "2026-10-21" },
    { from: "2026-10-21", to: "2026-10-20" },
    { from: "2028-02-28", to: "2028-03-01" },
    { from: "2027-02-28", to: "2027-03-01" },
    { from: "2100-02-28", to: "2100-03-01" },
    { from: "2000-02-28", to: "2000-03-01" },
    { from: "2026-12-31", to: "2027-01-01" },
    { from: "2026-03-07", to: "2026-03-09" },
    { from: "2026-10-31", to: "2026-11-02" },
    { from: "2026-01-01", to: "2027-01-01" },
    { from: "2028-01-01", to: "2029-01-01" },
    { from: "1970-01-01", to: "2026-10-21" },
    { from: "2100-12-31", to: "1999-01-01" }
  ],
  weekday: [...dates, "1970-01-01", "2026-10-25", "2026-10-24"].map((date) => ({ date })),
  startOfMonth: [
    ...dates.flatMap((date) => [-13, -12, -1, 0, 1, 2, 11, 12].map((months) => ({ date, months }))),
    { date: "2026-01-31", months: 1 }
  ],
  daysOfMonth: ["2028-02-15", "2027-02-01", "2100-02-28", "2000-02-29", "2026-04-30", "2026-12-31", "2026-03-08"].map(
    (date) => ({ date })
  )
}

export const contextVector: ContextInputs = {
  normalize: [
    "errands",
    "@Errands",
    "  Phone Calls  ",
    "phone   calls",
    "-_leading",
    "__",
    "",
    "   ",
    "@",
    "trailing-",
    "a_b-c",
    "Café",
    "ÜBER",
    "日本語",
    "emoji🎉party",
    "dots.and/slashes",
    "abcdefghijklmnopqrstuvwxyz",
    "éééééééééééééééééééééééé",
    "１２３",
    "tab\there",
    "x".repeat(20),
    "-x"
  ].map((raw) => ({ raw })),
  extract: [
    "Buy milk @errands",
    "Buy milk @Errands",
    "@calls Mom",
    "Call @home about @work",
    "Email bob@example.com",
    "@errands",
    "Trailing @",
    "Two  spaces @desk  here",
    "Not a tag @-dash",
    "Café run @café",
    "No tag at all",
    "@_ underscore start",
    "Ends with tag @Phone-Calls",
    "Mixed @ok@nope"
  ].map((text) => ({ text }))
}

/** Every vector file, by its path under `vectors/`. */
export const vectorFiles = (): Record<string, unknown> => ({
  ...Object.fromEntries(Object.entries(bookVectors).map(([name, inputs]) => [`book/${name}.json`, renderBook(inputs)])),
  "local-date.json": renderLocalDate(localDateVector),
  "context.json": renderContext(contextVector)
})

/** Works a file out again from only the inputs in it, the way another implementation would check it. */
export const reproduce = (path: string, file: unknown): unknown => {
  if (path.startsWith("book/")) {
    const { description, events, views } = file as BookInputs
    return renderBook({ description, events, views: views.map(({ today, since }) => ({ today, since })) })
  }
  if (path === "local-date.json") return renderLocalDate(file as LocalDateInputs)
  if (path === "context.json") return renderContext(file as ContextInputs)
  throw new Error(`No vector kind for ${path}`)
}
