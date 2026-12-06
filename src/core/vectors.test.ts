/**
 * The shared test vectors (vectors/, format in vectors/README.md) through the web app's domain, which runs the Swift
 * core as Wasm: each file is worked out again from its inputs alone and has to match exactly. The files are fixtures:
 * their answers came from the TypeScript domain the core replaced, and nothing here rewrites them.
 */
import { describe, expect, it } from "@effect/vitest"
import { Schema } from "effect"
import { execFileSync } from "node:child_process"
import { readdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import * as Context from "./Context.ts"
import * as Routine from "./Routine.ts"
import * as LocalDate from "./LocalDate.ts"
import * as Task from "./Task.ts"
import * as TaskBook from "./TaskBook.ts"
import { type TaskEvent, TaskEvents } from "./TaskEvents.ts"

const root = fileURLToPath(new URL("../../vectors/", import.meta.url))
const files = readdirSync(root, { recursive: true, encoding: "utf8" }).filter((path) => path.endsWith(".json")).sort()
const read = (path: string): Record<string, unknown> => JSON.parse(readFileSync(join(root, path), "utf8"))

/** Through JSON and back, so absent optional fields are left out exactly as they are in the files. */
const plain = (value: unknown): unknown => JSON.parse(JSON.stringify(value))

/** Decoded with the event's own schema, so a vector can't hand the core a payload the app would never send. */
const decodeEvent = (json: unknown): TaskEvent => {
  const { _tag, payload } = json as { readonly _tag: string; readonly payload: unknown }
  const event = (TaskEvents.events as Record<string, { readonly payload: Schema.Top } | undefined>)[_tag]
  if (event === undefined) throw new Error(`Unknown event ${_tag}`)
  const decoded = Schema.decodeUnknownSync(Schema.toType(event.payload) as Schema.Codec<unknown>)(payload, {
    onExcessProperty: "error"
  })
  return { _tag, payload: decoded } as TaskEvent
}

const ids = (items: ReadonlyArray<{ readonly id: string }>) => items.map((item) => item.id)

const views = (book: TaskBook.TaskBook, today: LocalDate.LocalDate, since: LocalDate.LocalDate) => {
  const routines = TaskBook.routines(book)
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
    routines: routines.map((routine) => ({
      id: routine.id,
      status: Routine.status(routine, today),
      lateness: Routine.lateness(routine, today)
    })),
    routinesByLateness: ids([...routines].sort(Routine.byLateness(today))),
    routinesDoneOn: ids(TaskBook.routinesDoneOn(book, today)),
    routinesOnToday: ids(TaskBook.routinesOnToday(book, today)),
    doneBefore: TaskBook.doneBefore(book, today).map((day) => ({
      date: day.date,
      tasks: ids(day.tasks),
      routines: ids(day.routines)
    })),
    daysPutOff: Object.fromEntries(Array.from(book.tasks.values(), (task) => [task.id, Task.daysPutOff(task, today)]))
  }
}

type BookFile = {
  readonly description: string
  readonly events: ReadonlyArray<{ readonly at: number; readonly event: unknown }>
  readonly views: ReadonlyArray<{ readonly today: string; readonly since: string }>
}

const recorded = (file: BookFile): Array<TaskBook.Recorded> =>
  file.events.map(({ at, event }) => ({ at, event: decodeEvent(event) }))

const day = (s: string) => LocalDate.LocalDate.make(s)

const reproduceBook = (file: BookFile): unknown => {
  const events = recorded(file)
  const book = TaskBook.replay(events)
  return plain({
    description: file.description,
    events,
    book: {
      tasks: Array.from(book.tasks.values()),
      projects: Array.from(book.projects.values()),
      routines: Array.from(book.routines.values())
    },
    views: file.views.map(({ today, since }) => views(book, day(today), day(since)))
  })
}

// Entries are read as written; the files say what each holds (vectors/README.md).
type Entries = ReadonlyArray<Record<string, any>>

const reproduceLocalDate = (file: Record<string, Entries>): unknown =>
  plain({
    addDays: file["addDays"]!.map(({ date, days }) => ({ date, days, result: LocalDate.addDays(day(date), days) })),
    daysBetween: file["daysBetween"]!.map(({ from, to }) => ({
      from,
      to,
      result: LocalDate.daysBetween(day(from), day(to))
    })),
    weekday: file["weekday"]!.map(({ date }) => ({ date, result: LocalDate.weekday(day(date)) })),
    startOfMonth: file["startOfMonth"]!.map(({ date, months }) => ({
      date,
      months,
      result: LocalDate.startOfMonth(day(date), months)
    })),
    daysOfMonth: file["daysOfMonth"]!.map(({ date }) => ({ date, result: LocalDate.daysOfMonth(day(date)) }))
  })

const reproduceContext = (file: Record<string, Entries>): unknown =>
  plain({
    normalize: file["normalize"]!.map(({ raw }) => ({ raw, result: Context.normalize(raw) ?? null })),
    extract: file["extract"]!.map(({ text }) => {
      const { title, context } = Context.extract(text)
      return { text, title, context: context ?? null }
    })
  })

const reproduce = (path: string, file: Record<string, unknown>): unknown =>
  path.startsWith("book/")
    ? reproduceBook(file as unknown as BookFile)
    : path === "local-date.json"
    ? reproduceLocalDate(file as Record<string, Entries>)
    : reproduceContext(file as Record<string, Entries>)

describe("shared test vectors, through the Swift core", () => {
  it("are all here", () => {
    expect(files.filter((path) => path.startsWith("book/")).length).toBeGreaterThanOrEqual(15)
    expect(files).toContain("local-date.json")
    expect(files).toContain("context.json")
  })

  it.each(files)("%s is reproduced from its inputs alone", (path) => {
    const file = read(path)
    expect(reproduce(path, file)).toEqual(file)
  })

  it.each(files.filter((path) => path.startsWith("book/")))("%s replays to the same book one event at a time", (path) => {
    const events = recorded(read(path) as unknown as BookFile)
    const all = TaskBook.replay(events)
    const stepped = events.reduce(TaskBook.apply, TaskBook.empty)
    expect([...stepped.tasks.values()]).toEqual([...all.tasks.values()])
    expect([...stepped.projects.values()]).toEqual([...all.projects.values()])
    expect([...stepped.routines.values()]).toEqual([...all.routines.values()])
    for (const view of (read(path) as unknown as BookFile).views) {
      expect(views(stepped, day(view.today), day(view.since))).toEqual(views(all, day(view.today), day(view.since)))
    }
  })
})

describe("whatdo-core.wasm", () => {
  it("was built from the Swift sources as they are (run swift/Embedded/build.sh after changing them)", () => {
    const stamp = fileURLToPath(new URL("../../swift/Embedded/stamp.mjs", import.meta.url))
    const expected = execFileSync(process.execPath, [stamp], { encoding: "utf8" })
    expect(readFileSync(new URL("./whatdo-core.wasm.sources", import.meta.url), "utf8")).toBe(expected)
  })
})
