import type { Context } from "./Context.ts"
import type { Routine, RoutineId } from "./Routine.ts"
import type { LocalDate } from "./LocalDate.ts"
import type { Project, ProjectId } from "./Project.ts"
import type { Task, TaskId } from "./Task.ts"
import type { TaskEvent } from "./TaskEvents.ts"
import * as Core from "./wasm.ts"

/**
 * Current state of every task and project. Derived entirely from the event log by the Swift core's reducer
 * (`TaskBook.apply` in swift/Sources/WhatDoCore), which holds its own copy of each book; the maps here are what it
 * reports, for reading. Only `empty`, `apply` and `replay` make books.
 */
export interface TaskBook {
  /**
   * In list order: creation order, as rearranged by `TaskReordered`. Every view keeps this order, so a task
   * keeps its place relative to the others when it moves between lists.
   */
  readonly tasks: ReadonlyMap<TaskId, Task>
  /** In creation order. */
  readonly projects: ReadonlyMap<ProjectId, Project>
  /** In creation order, archived ones included. */
  readonly routines: ReadonlyMap<RoutineId, Routine>
}

export interface Recorded {
  readonly event: TaskEvent
  readonly at: number
}

// The core's handle for each book. A book's handle is released once the book is garbage collected.
const handles = new WeakMap<TaskBook, number>()
const released = new FinalizationRegistry<number>(Core.release)

const handle = (book: TaskBook): number => {
  const found = handles.get(book)
  if (found === undefined) throw new Error("Not a book made by TaskBook.empty, apply or replay")
  return found
}

export const empty: TaskBook = { tasks: new Map(), projects: new Map(), routines: new Map() }
handles.set(empty, Core.emptyBook)

interface Changes {
  readonly tasks: ReadonlyArray<string | Task>
  readonly projects: ReadonlyArray<string | Project>
  readonly routines: ReadonlyArray<string | Routine>
}

/** Each record the core reports as unchanged is the very object `before` held, so views keyed on it don't rerender. */
const merge = <K extends string, V extends { readonly id: K }>(
  before: ReadonlyMap<K, V>,
  reported: ReadonlyArray<string | V>
): Map<K, V> => {
  const after = new Map<K, V>()
  for (const entry of reported) {
    const value = typeof entry === "string" ? before.get(entry as K)! : entry
    after.set(value.id, value)
  }
  return after
}

/** The book the core made, as `result` reports it, from `before`. */
export const adopt = (book: TaskBook, result: { readonly book: number; readonly changes: unknown }): TaskBook => {
  const changes = result.changes as Changes
  const next: TaskBook = {
    tasks: merge(book.tasks, changes.tasks),
    projects: merge(book.projects, changes.projects),
    routines: merge(book.routines, changes.routines)
  }
  handles.set(next, result.book)
  released.register(next, result.book)
  return next
}

// Total: events that can't apply (e.g. replicas arriving out of order) are skipped by the core, never thrown.
const applyAll = (book: TaskBook, history: ReadonlyArray<Recorded>): TaskBook =>
  history.length === 0 ? book : adopt(book, Core.apply(handle(book), history))

export const apply = (book: TaskBook, recorded: Recorded): TaskBook => applyAll(book, [recorded])

export const replay = (history: Iterable<Recorded>): TaskBook => applyAll(empty, Array.from(history))

const tasksIn = (book: TaskBook, ids: unknown): Array<Task> =>
  (ids as ReadonlyArray<TaskId>).map((id) => book.tasks.get(id)!)

const routinesIn = (book: TaskBook, ids: unknown): Array<Routine> =>
  (ids as ReadonlyArray<RoutineId>).map((id) => book.routines.get(id)!)

const tasks = (book: TaskBook, query: number, today?: LocalDate) => tasksIn(book, Core.query(handle(book), query, today))

export const scheduledOn = (book: TaskBook, date: LocalDate) => tasks(book, Core.Query.scheduledOn, date)

export const doneOn = (book: TaskBook, date: LocalDate) => tasks(book, Core.Query.doneOn, date)

export interface DoneDay {
  readonly date: LocalDate
  /** In list order. */
  readonly tasks: ReadonlyArray<Task>
  /** Routines done that day, by name. */
  readonly routines: ReadonlyArray<Routine>
}

/** What got done before `date`, tasks and routines, one entry per day that has any, the latest day first. */
export const doneBefore = (book: TaskBook, date: LocalDate): Array<DoneDay> =>
  (Core.query(handle(book), Core.Query.doneBefore, date) as ReadonlyArray<
    { readonly date: LocalDate; readonly tasks: unknown; readonly routines: unknown }
  >).map((day) => ({ date: day.date, tasks: tasksIn(book, day.tasks), routines: routinesIn(book, day.routines) }))

/** Routines still kept track of, in creation order. */
export const routines = (book: TaskBook): Array<Routine> => routinesIn(book, Core.query(handle(book), Core.Query.routines))

/** Routines done on `date`, by name. */
export const routinesDoneOn = (book: TaskBook, date: LocalDate): Array<Routine> =>
  routinesIn(book, Core.query(handle(book), Core.Query.routinesDoneOn, date))

/**
 * Routines put on Today for `today` and not done yet that day, the latest against its rhythm first. One put on an
 * earlier day is off Today again, done or not.
 */
export const routinesOnToday = (book: TaskBook, today: LocalDate): Array<Routine> =>
  routinesIn(book, Core.query(handle(book), Core.Query.routinesOnToday, today))

/** Open tasks from days already past. These wait for the user to decide their fate. */
export const leftovers = (book: TaskBook, today: LocalDate) => tasks(book, Core.Query.leftovers, today)

export const upcoming = (book: TaskBook, today: LocalDate) => tasks(book, Core.Query.upcoming, today)

export const backlog = (book: TaskBook) => tasks(book, Core.Query.backlog)

/** Waiting tasks whose day to check back is still ahead, the soonest first. */
export const waiting = (book: TaskBook, today: LocalDate) => tasks(book, Core.Query.waiting, today)

/** Waiting tasks whose day to check back has come, the longest waiting first. They're back in the Inbox. */
export const checkBack = (book: TaskBook, today: LocalDate) => tasks(book, Core.Query.checkBack, today)

/** Captured tasks nobody has given a day or sent to the backlog yet. */
export const inbox = (book: TaskBook) => tasks(book, Core.Query.inbox)

/**
 * The contexts open tasks have, sorted. With `since`, also those of tasks finished on or after that day, so a
 * context with nothing left to do stays on offer for a while, and one nothing uses any more is forgotten.
 */
export const contexts = (book: TaskBook, since?: LocalDate): Array<Context> =>
  Core.query(handle(book), Core.Query.contexts, undefined, since) as Array<Context>

export interface ProjectSteps {
  readonly project: Project
  /** Its open tasks, in list order. The first is the next action; with none, the project is stalled. */
  readonly steps: ReadonlyArray<Task>
}

/** Every project that isn't closed, with what's left to do in it. */
export const projects = (book: TaskBook): Array<ProjectSteps> =>
  (Core.query(handle(book), Core.Query.projects) as ReadonlyArray<{ readonly id: ProjectId; readonly steps: unknown }>)
    .map((entry) => ({ project: book.projects.get(entry.id)!, steps: tasksIn(book, entry.steps) }))
