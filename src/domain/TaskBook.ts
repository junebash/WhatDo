import type { LocalDate } from "./LocalDate.ts"
import type { Task, TaskId } from "./Task.ts"
import type { TaskEvent } from "./TaskEvents.ts"

/**
 * Current state of every task, in list order: creation order, as rearranged by `TaskReordered`. Every view keeps
 * this order, so a task keeps its place relative to the others when it moves between lists.
 * Derived entirely from the event log.
 */
export type TaskBook = ReadonlyMap<TaskId, Task>

export interface Recorded {
  readonly event: TaskEvent
  readonly at: number
}

export const empty: TaskBook = new Map()

// Total: events that can't apply (e.g. replicas arriving out of order) are skipped, never thrown.
const applyInPlace = (book: Map<TaskId, Task>, { event, at }: Recorded): void => {
  switch (event._tag) {
    case "TaskCreated": {
      const { id, title, placement } = event.payload
      if (!book.has(id)) book.set(id, { id, title, placement, createdAt: at, deferrals: 0 })
      return
    }
    case "TaskRenamed": {
      const task = book.get(event.payload.id)
      if (task) book.set(task.id, { ...task, title: event.payload.title })
      return
    }
    case "TaskMoved": {
      const task = book.get(event.payload.id)
      if (!task) return
      const from = task.placement
      const to = event.payload.to
      const deferred = from._tag === "Scheduled" && to._tag === "Scheduled" && to.date > from.date
      book.set(task.id, { ...task, placement: to, deferrals: task.deferrals + (deferred ? 1 : 0) })
      return
    }
    case "TaskReordered": {
      const { id, anchor, side } = event.payload
      const task = book.get(id)
      if (!task || id === anchor || !book.has(anchor)) return
      const tasks = Array.from(book.values()).filter((t) => t.id !== id)
      tasks.splice(tasks.findIndex((t) => t.id === anchor) + (side === "after" ? 1 : 0), 0, task)
      book.clear()
      for (const t of tasks) book.set(t.id, t)
      return
    }
  }
}

export const apply = (book: TaskBook, recorded: Recorded): TaskBook => {
  const next = new Map(book)
  applyInPlace(next, recorded)
  return next
}

export const replay = (history: Iterable<Recorded>): TaskBook => {
  const book = new Map<TaskId, Task>()
  for (const recorded of history) applyInPlace(book, recorded)
  return book
}

const select = (book: TaskBook, keep: (task: Task) => boolean): Array<Task> =>
  Array.from(book.values()).filter(keep)

const byDate = (a: Task, b: Task) => {
  const da = "date" in a.placement ? a.placement.date : ""
  const db = "date" in b.placement ? b.placement.date : ""
  return da < db ? -1 : da > db ? 1 : 0
}

export const scheduledOn = (book: TaskBook, date: LocalDate) =>
  select(book, (t) => t.placement._tag === "Scheduled" && t.placement.date === date)

export const doneOn = (book: TaskBook, date: LocalDate) =>
  select(book, (t) => t.placement._tag === "Done" && t.placement.date === date)

/** Open tasks from days already past. These wait for the user to decide their fate. */
export const leftovers = (book: TaskBook, today: LocalDate) =>
  select(book, (t) => t.placement._tag === "Scheduled" && t.placement.date < today).sort(byDate)

export const upcoming = (book: TaskBook, today: LocalDate) =>
  select(book, (t) => t.placement._tag === "Scheduled" && t.placement.date > today).sort(byDate)

export const backlog = (book: TaskBook) => select(book, (t) => t.placement._tag === "Backlog")
