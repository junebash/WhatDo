import type { Context } from "./Context.ts"
import type { LocalDate } from "./LocalDate.ts"
import type { Project, ProjectId } from "./Project.ts"
import { isOpen, type Placement, type Task, type TaskId } from "./Task.ts"
import type { TaskEvent } from "./TaskEvents.ts"

/**
 * Current state of every task and project. Derived entirely from the event log.
 */
export interface TaskBook {
  /**
   * In list order: creation order, as rearranged by `TaskReordered`. Every view keeps this order, so a task
   * keeps its place relative to the others when it moves between lists.
   */
  readonly tasks: ReadonlyMap<TaskId, Task>
  /** In creation order. */
  readonly projects: ReadonlyMap<ProjectId, Project>
}

export interface Recorded {
  readonly event: TaskEvent
  readonly at: number
}

export const empty: TaskBook = { tasks: new Map(), projects: new Map() }

interface Draft {
  readonly tasks: Map<TaskId, Task>
  readonly projects: Map<ProjectId, Project>
}

const earliestPlanned = (known: LocalDate | undefined, placement: Placement): LocalDate | undefined =>
  placement._tag !== "Scheduled" || (known !== undefined && known <= placement.date) ? known : placement.date

// Total: events that can't apply (e.g. replicas arriving out of order) are skipped, never thrown.
const applyInPlace = ({ tasks, projects }: Draft, { event, at }: Recorded): void => {
  switch (event._tag) {
    case "TaskCreated": {
      const { id, title, placement, context, project, notes } = event.payload
      if (tasks.has(id)) return
      const firstPlanned = earliestPlanned(undefined, placement)
      tasks.set(id, {
        id,
        title,
        placement,
        context,
        project,
        notes,
        createdAt: at,
        deferrals: 0,
        skips: 0,
        firstPlanned
      })
      return
    }
    case "TaskNotesSet": {
      const task = tasks.get(event.payload.id)
      if (task) tasks.set(task.id, { ...task, notes: event.payload.notes })
      return
    }
    case "TaskRenamed": {
      const task = tasks.get(event.payload.id)
      if (task) tasks.set(task.id, { ...task, title: event.payload.title })
      return
    }
    case "TaskMoved": {
      const task = tasks.get(event.payload.id)
      if (!task) return
      const from = task.placement
      const { to, restore } = event.payload
      if (restore !== undefined) {
        tasks.set(task.id, { ...task, placement: to, deferrals: restore.deferrals, firstPlanned: restore.firstPlanned })
        return
      }
      const deferred = from._tag === "Scheduled" && to._tag === "Scheduled" && to.date > from.date
      tasks.set(task.id, {
        ...task,
        placement: to,
        deferrals: task.deferrals + (deferred ? 1 : 0),
        // Waiting is out of the user's hands, so the time spent on hold doesn't count as putting the task off.
        firstPlanned: to._tag === "Waiting" ? undefined : earliestPlanned(task.firstPlanned, to)
      })
      return
    }
    case "TaskSkipped": {
      const task = tasks.get(event.payload.id)
      if (task) tasks.set(task.id, { ...task, skips: task.skips + 1 })
      return
    }
    case "TaskSkipUndone": {
      const task = tasks.get(event.payload.id)
      if (task) tasks.set(task.id, { ...task, skips: Math.max(0, task.skips - 1) })
      return
    }
    case "TaskRestarted": {
      const task = tasks.get(event.payload.id)
      if (task) tasks.set(task.id, { ...task, skips: 0, firstPlanned: undefined })
      return
    }
    case "TaskReordered": {
      const { id, anchor, side } = event.payload
      const task = tasks.get(id)
      if (!task || id === anchor || !tasks.has(anchor)) return
      const ordered = Array.from(tasks.values()).filter((t) => t.id !== id)
      ordered.splice(ordered.findIndex((t) => t.id === anchor) + (side === "after" ? 1 : 0), 0, task)
      tasks.clear()
      for (const t of ordered) tasks.set(t.id, t)
      return
    }
    case "TaskContextSet": {
      const task = tasks.get(event.payload.id)
      if (task) tasks.set(task.id, { ...task, context: event.payload.context })
      return
    }
    case "TaskProjectSet": {
      // The project isn't looked up: it may be created by an event this device hasn't seen yet.
      const task = tasks.get(event.payload.id)
      if (task) tasks.set(task.id, { ...task, project: event.payload.project })
      return
    }
    case "ProjectCreated": {
      const { id, name } = event.payload
      if (!projects.has(id)) projects.set(id, { id, name, closed: false })
      return
    }
    case "ProjectClosed": {
      const project = projects.get(event.payload.id)
      if (project) projects.set(project.id, { ...project, closed: true })
      return
    }
  }
}

export const apply = (book: TaskBook, recorded: Recorded): TaskBook => {
  const next = { tasks: new Map(book.tasks), projects: new Map(book.projects) }
  applyInPlace(next, recorded)
  return next
}

export const replay = (history: Iterable<Recorded>): TaskBook => {
  const book: Draft = { tasks: new Map(), projects: new Map() }
  for (const recorded of history) applyInPlace(book, recorded)
  return book
}

const select = (book: TaskBook, keep: (task: Task) => boolean): Array<Task> =>
  Array.from(book.tasks.values()).filter(keep)

const byDate = (a: Task, b: Task) => {
  const da = "date" in a.placement ? a.placement.date : ""
  const db = "date" in b.placement ? b.placement.date : ""
  return da < db ? -1 : da > db ? 1 : 0
}

export const scheduledOn = (book: TaskBook, date: LocalDate) =>
  select(book, (t) => t.placement._tag === "Scheduled" && t.placement.date === date)

export const doneOn = (book: TaskBook, date: LocalDate) =>
  select(book, (t) => t.placement._tag === "Done" && t.placement.date === date)

export interface DoneDay {
  readonly date: LocalDate
  /** In list order. */
  readonly tasks: ReadonlyArray<Task>
}

/** What got done before `date`, one entry per day that has any, the latest day first. */
export const doneBefore = (book: TaskBook, date: LocalDate): Array<DoneDay> => {
  const days = new Map<LocalDate, Array<Task>>()
  for (const task of book.tasks.values()) {
    if (task.placement._tag !== "Done" || task.placement.date >= date) continue
    const day = days.get(task.placement.date) ?? []
    day.push(task)
    days.set(task.placement.date, day)
  }
  return Array.from(days, ([date, tasks]) => ({ date, tasks })).sort((a, b) => (a.date < b.date ? 1 : -1))
}

/** Open tasks from days already past. These wait for the user to decide their fate. */
export const leftovers = (book: TaskBook, today: LocalDate) =>
  select(book, (t) => t.placement._tag === "Scheduled" && t.placement.date < today).sort(byDate)

export const upcoming = (book: TaskBook, today: LocalDate) =>
  select(book, (t) => t.placement._tag === "Scheduled" && t.placement.date > today).sort(byDate)

export const backlog = (book: TaskBook) => select(book, (t) => t.placement._tag === "Backlog")

/** Waiting tasks whose day to check back is still ahead, the soonest first. */
export const waiting = (book: TaskBook, today: LocalDate) =>
  select(book, (t) => t.placement._tag === "Waiting" && t.placement.date > today).sort(byDate)

/** Waiting tasks whose day to check back has come, the longest waiting first. They're back in the Inbox. */
export const checkBack = (book: TaskBook, today: LocalDate) =>
  select(book, (t) => t.placement._tag === "Waiting" && t.placement.date <= today).sort(byDate)

/** Captured tasks nobody has given a day or sent to the backlog yet. */
export const inbox = (book: TaskBook) => select(book, (t) => t.placement._tag === "Inbox")

/**
 * The contexts open tasks have, sorted. With `since`, also those of tasks finished on or after that day, so a
 * context with nothing left to do stays on offer for a while, and one nothing uses any more is forgotten.
 */
export const contexts = (book: TaskBook, since?: LocalDate): Array<Context> => {
  const found = new Set<Context>()
  for (const { context, placement } of book.tasks.values()) {
    if (context === undefined) continue
    const recent = since !== undefined && placement._tag === "Done" && placement.date >= since
    if (isOpen(placement) || recent) found.add(context)
  }
  return Array.from(found).sort()
}

export interface ProjectSteps {
  readonly project: Project
  /** Its open tasks, in list order. The first is the next action; with none, the project is stalled. */
  readonly steps: ReadonlyArray<Task>
}

/** Every project that isn't closed, with what's left to do in it. */
export const projects = (book: TaskBook): Array<ProjectSteps> =>
  Array.from(book.projects.values())
    .filter((project) => !project.closed)
    .map((project) => ({ project, steps: select(book, (t) => t.project === project.id && isOpen(t.placement)) }))
