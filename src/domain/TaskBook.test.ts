import { describe, expect, it } from "@effect/vitest"
import { Context } from "./Context.ts"
import { LocalDate } from "./LocalDate.ts"
import { ProjectId } from "./Project.ts"
import * as Task from "./Task.ts"
import * as TaskBook from "./TaskBook.ts"

const day = (s: string) => LocalDate.make(s)
const id = (s: string) => Task.TaskId.make(s)
const title = (s: string) => Task.Title.make(s)

const context = (s: string) => Context.make(s)
const projectId = (s: string) => ProjectId.make(s)

const created = (
  taskId: string,
  placement: Task.Placement,
  tags: { readonly context?: Context; readonly project?: ProjectId } = {}
): TaskBook.Recorded => ({
  event: { _tag: "TaskCreated", payload: { id: id(taskId), title: title(taskId), placement, ...tags } },
  at: 0
})
const tagged = (taskId: string, to: string | undefined): TaskBook.Recorded => ({
  event: { _tag: "TaskContextSet", payload: { id: id(taskId), ...(to === undefined ? {} : { context: context(to) }) } },
  at: 0
})
const filed = (taskId: string, under: string | undefined): TaskBook.Recorded => ({
  event: {
    _tag: "TaskProjectSet",
    payload: { id: id(taskId), ...(under === undefined ? {} : { project: projectId(under) }) }
  },
  at: 0
})
const started = (name: string): TaskBook.Recorded => ({
  event: { _tag: "ProjectCreated", payload: { id: projectId(name), name: title(name) } },
  at: 0
})
const closed = (name: string): TaskBook.Recorded => ({
  event: { _tag: "ProjectClosed", payload: { id: projectId(name) } },
  at: 0
})
const moved = (taskId: string, to: Task.Placement): TaskBook.Recorded => ({
  event: { _tag: "TaskMoved", payload: { id: id(taskId), to } },
  at: 0
})

const today = day("2026-10-21")
const yesterday = day("2026-10-20")
const tomorrow = day("2026-10-22")

describe("TaskBook", () => {
  it("counts a deferral only when an open task moves to a later day", () => {
    const book = TaskBook.replay([
      created("a", Task.scheduled(yesterday)),
      moved("a", Task.scheduled(today)),
      moved("a", Task.scheduled(tomorrow)),
      moved("a", Task.scheduled(today)),
      moved("a", Task.backlog),
      moved("a", Task.scheduled(tomorrow))
    ])
    expect(book.tasks.get(id("a"))?.deferrals).toBe(2)
  })

  it("sorts each task into exactly one view", () => {
    const book = TaskBook.replay([
      created("old", Task.scheduled(day("2026-10-18"))),
      created("late", Task.scheduled(yesterday)),
      created("now", Task.scheduled(today)),
      created("next", Task.scheduled(tomorrow)),
      created("someday", Task.backlog),
      created("finished", Task.scheduled(today)),
      moved("finished", Task.done(today)),
      created("dropped", Task.scheduled(yesterday)),
      moved("dropped", Task.canceled)
    ])
    const ids = (tasks: ReadonlyArray<Task.Task>) => tasks.map((t) => t.id)
    expect(ids(TaskBook.leftovers(book, today))).toEqual(["old", "late"])
    expect(ids(TaskBook.scheduledOn(book, today))).toEqual(["now"])
    expect(ids(TaskBook.doneOn(book, today))).toEqual(["finished"])
    expect(ids(TaskBook.upcoming(book, today))).toEqual(["next"])
    expect(ids(TaskBook.backlog(book))).toEqual(["someday"])
  })

  it("ignores events for unknown tasks and duplicate creates", () => {
    const book = TaskBook.replay([
      moved("ghost", Task.done(today)),
      created("a", Task.backlog),
      created("a", Task.scheduled(today))
    ])
    expect([...book.tasks.keys()]).toEqual(["a"])
    expect(book.tasks.get(id("a"))?.placement).toEqual(Task.backlog)
  })

  it("reorders a task beside its anchor, keeping its place when it moves between lists", () => {
    const reordered = (taskId: string, anchor: string, side: "before" | "after"): TaskBook.Recorded => ({
      event: { _tag: "TaskReordered", payload: { id: id(taskId), anchor: id(anchor), side } },
      at: 0
    })
    const book = TaskBook.replay([
      created("a", Task.scheduled(today)),
      created("b", Task.backlog),
      created("c", Task.scheduled(today)),
      created("d", Task.scheduled(today)),
      reordered("d", "a", "before"),
      reordered("a", "c", "after"),
      reordered("c", "ghost", "before"),
      reordered("c", "c", "after"),
      moved("b", Task.scheduled(today))
    ])
    expect([...book.tasks.keys()]).toEqual(["d", "b", "c", "a"])
    expect(TaskBook.scheduledOn(book, today).map((t) => t.id)).toEqual(["d", "b", "c", "a"])
  })

  it("keeps a task in the inbox until it gets a placement, whatever its tags", () => {
    const book = TaskBook.replay([
      created("captured", Task.inbox),
      created("tagged", Task.inbox),
      tagged("tagged", "calls"),
      created("planned", Task.inbox),
      moved("planned", Task.scheduled(today)),
      created("someday", Task.inbox),
      moved("someday", Task.backlog),
      created("untagged", Task.backlog),
      created("returned", Task.scheduled(today)),
      moved("returned", Task.inbox)
    ])
    expect(TaskBook.inbox(book).map((t) => t.id)).toEqual(["captured", "tagged", "returned"])
    expect(TaskBook.backlog(book).map((t) => t.id)).toEqual(["someday", "untagged"])
    expect(TaskBook.scheduledOn(book, today).map((t) => t.id)).toEqual(["planned"])
  })

  it("knows a context only while tasks use it", () => {
    const book = TaskBook.replay([
      created("a", Task.backlog, { context: context("home") }),
      created("b", Task.scheduled(today), { context: context("errands") }),
      created("c", Task.backlog, { context: context("errands") }),
      created("typo", Task.backlog, { context: context("erands") }),
      tagged("typo", "errands"),
      created("recent", Task.scheduled(yesterday), { context: context("calls") }),
      moved("recent", Task.done(yesterday)),
      created("old", Task.scheduled(yesterday), { context: context("desk") }),
      moved("old", Task.done(day("2026-10-18"))),
      created("dropped", Task.backlog, { context: context("someday") }),
      moved("dropped", Task.canceled)
    ])
    expect(TaskBook.contexts(book)).toEqual(["errands", "home"])
    expect(TaskBook.contexts(book, yesterday)).toEqual(["calls", "errands", "home"])
  })

  it("takes a project's next action from list order", () => {
    const reordered = (taskId: string, anchor: string): TaskBook.Recorded => ({
      event: { _tag: "TaskReordered", payload: { id: id(taskId), anchor: id(anchor), side: "before" } },
      at: 0
    })
    const history = [
      started("trip"),
      started("garden"),
      created("book flights", Task.backlog, { project: projectId("trip") }),
      created("unrelated", Task.scheduled(today)),
      created("renew passport", Task.scheduled(tomorrow)),
      filed("renew passport", "trip"),
      created("pack", Task.backlog, { project: projectId("trip") })
    ]
    const steps = (book: TaskBook.TaskBook) =>
      Object.fromEntries(TaskBook.projects(book).map((p) => [p.project.name, p.steps.map((t) => t.id)]))

    expect(steps(TaskBook.replay(history))).toEqual({ trip: ["book flights", "renew passport", "pack"], garden: [] })

    // Finishing the next action hands over to the following step; so does moving a step ahead of it.
    const underway = [...history, moved("book flights", Task.done(today)), reordered("pack", "renew passport")]
    expect(steps(TaskBook.replay(underway))).toEqual({ trip: ["pack", "renew passport"], garden: [] })

    // Out of open steps, the project stays, stalled, until it's closed.
    const stalled = [...underway, filed("pack", undefined), filed("renew passport", "garden"), moved("renew passport", Task.canceled)]
    expect(steps(TaskBook.replay(stalled))).toEqual({ trip: [], garden: [] })
    expect(steps(TaskBook.replay([...stalled, closed("trip"), closed("ghost")]))).toEqual({ garden: [] })
  })

  it("keeps a task filed under a project this device hasn't seen yet", () => {
    const book = TaskBook.replay([created("a", Task.backlog), filed("a", "elsewhere"), started("elsewhere")])
    expect(TaskBook.projects(book).map((p) => p.steps.map((t) => t.id))).toEqual([["a"]])
  })

  it("apply leaves the previous book untouched", () => {
    const before = TaskBook.replay([created("a", Task.backlog)])
    const after = TaskBook.apply(before, moved("a", Task.canceled))
    expect(before.tasks.get(id("a"))?.placement).toEqual(Task.backlog)
    expect(after.tasks.get(id("a"))?.placement).toEqual(Task.canceled)
  })
})
