import { describe, expect, it } from "@effect/vitest"
import { LocalDate } from "./LocalDate.ts"
import * as Task from "./Task.ts"
import * as TaskBook from "./TaskBook.ts"

const day = (s: string) => LocalDate.make(s)
const id = (s: string) => Task.TaskId.make(s)
const title = (s: string) => Task.Title.make(s)

const created = (taskId: string, placement: Task.Placement): TaskBook.Recorded => ({
  event: { _tag: "TaskCreated", payload: { id: id(taskId), title: title(taskId), placement } },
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
    expect(book.get(id("a"))?.deferrals).toBe(2)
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
    expect([...book.keys()]).toEqual(["a"])
    expect(book.get(id("a"))?.placement).toEqual(Task.backlog)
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
    expect([...book.keys()]).toEqual(["d", "b", "c", "a"])
    expect(TaskBook.scheduledOn(book, today).map((t) => t.id)).toEqual(["d", "b", "c", "a"])
  })

  it("apply leaves the previous book untouched", () => {
    const before = TaskBook.replay([created("a", Task.backlog)])
    const after = TaskBook.apply(before, moved("a", Task.canceled))
    expect(before.get(id("a"))?.placement).toEqual(Task.backlog)
    expect(after.get(id("a"))?.placement).toEqual(Task.canceled)
  })
})
