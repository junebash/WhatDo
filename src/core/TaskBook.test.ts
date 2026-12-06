import { describe, expect, it } from "@effect/vitest"
import { Context } from "./Context.ts"
import { RoutineId } from "./Routine.ts"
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

const putBack = (taskId: string, before: Task.Task): TaskBook.Recorded => ({
  event: {
    _tag: "TaskMoved",
    payload: {
      id: id(taskId),
      to: before.placement,
      restore: {
        deferrals: before.deferrals,
        ...(before.firstPlanned === undefined ? {} : { firstPlanned: before.firstPlanned })
      }
    }
  },
  at: 0
})

const noted = (tag: "TaskSkipped" | "TaskSkipUndone" | "TaskRestarted") => (taskId: string): TaskBook.Recorded => ({
  event: { _tag: tag, payload: { id: id(taskId) } },
  at: 0
})
const skipped = noted("TaskSkipped")
const unskipped = noted("TaskSkipUndone")
const restarted = noted("TaskRestarted")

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

  it("counts skips without moving the task, and takes them back one at a time", () => {
    const book = TaskBook.replay([
      created("a", Task.scheduled(yesterday)),
      created("b", Task.inbox),
      skipped("a"),
      skipped("a"),
      skipped("a"),
      unskipped("a"),
      unskipped("b"),
      skipped("ghost")
    ])
    expect(book.tasks.get(id("a"))?.skips).toBe(2)
    expect(book.tasks.get(id("b"))?.skips).toBe(0)
    expect(TaskBook.leftovers(book, today).map((t) => t.id)).toEqual(["a"])
    expect(TaskBook.inbox(book).map((t) => t.id)).toEqual(["b"])
  })

  it("counts put-off days from the earliest day a task was planned for", () => {
    const book = TaskBook.replay([
      created("carried", Task.scheduled(day("2026-10-10"))),
      moved("carried", Task.scheduled(day("2026-10-15"))),
      moved("carried", Task.scheduled(today)),
      created("pulled in", Task.scheduled(day("2026-10-30"))),
      moved("pulled in", Task.scheduled(day("2026-10-12"))),
      created("captured", Task.inbox),
      moved("captured", Task.scheduled(day("2026-10-18"))),
      created("ahead", Task.scheduled(tomorrow)),
      created("unplanned", Task.inbox),
      created("unplanned again", Task.inbox),
      moved("unplanned again", Task.scheduled(day("2026-10-01"))),
      moved("unplanned again", Task.inbox),
      created("parked", Task.scheduled(day("2026-10-01"))),
      moved("parked", Task.backlog),
      created("finished", Task.scheduled(day("2026-10-01"))),
      moved("finished", Task.done(today)),
      created("waited", Task.scheduled(day("2026-10-10"))),
      moved("waited", Task.waiting(yesterday)),
      moved("waited", Task.scheduled(today)),
      created("waiting", Task.scheduled(day("2026-10-10"))),
      moved("waiting", Task.waiting(tomorrow))
    ])
    const putOff = (taskId: string) => Task.daysPutOff(book.tasks.get(id(taskId))!, today)
    expect(putOff("carried")).toBe(11)
    expect(putOff("pulled in")).toBe(9)
    expect(putOff("captured")).toBe(3)
    expect(putOff("ahead")).toBe(0)
    expect(putOff("unplanned")).toBe(0)
    expect(putOff("unplanned again")).toBe(0)
    expect(putOff("parked")).toBe(0)
    expect(putOff("finished")).toBe(0)
    // Time on hold isn't time putting it off: it counts from the day it was planned for once it could be done.
    expect(putOff("waited")).toBe(0)
    expect(book.tasks.get(id("waited"))?.deferrals).toBe(0)
    expect(putOff("waiting")).toBe(0)
  })

  it("leaves a task as it was once a move is undone", () => {
    const history = [
      created("carried", Task.scheduled(day("2026-10-10"))),
      moved("carried", Task.scheduled(yesterday)),
      created("rewritten", Task.scheduled(day("2026-10-10"))),
      restarted("rewritten"),
      created("captured", Task.inbox)
    ]
    const before = TaskBook.replay(history).tasks
    const names = ["carried", "rewritten", "captured"]
    for (const decision of [Task.backlog, Task.done(today), Task.canceled, Task.scheduled(tomorrow), Task.waiting(tomorrow)]) {
      const undone = TaskBook.replay([
        ...history,
        ...names.flatMap((name) => [moved(name, decision), putBack(name, before.get(id(name))!)])
      ]).tasks
      expect(names.map((name) => undone.get(id(name)))).toEqual(names.map((name) => before.get(id(name))))
      expect(Task.daysPutOff(undone.get(id("carried"))!, today)).toBe(11)
      expect(undone.get(id("carried"))?.deferrals).toBe(1)
      // Planned for a day only by the move that was taken back.
      expect(Task.daysPutOff(undone.get(id("rewritten"))!, today)).toBe(0)
      expect(undone.get(id("captured"))?.firstPlanned).toBeUndefined()
    }
  })

  it("starts a task over once it's rewritten as a first step", () => {
    const history = [
      created("a", Task.scheduled(day("2026-10-10"))),
      skipped("a"),
      skipped("a"),
      skipped("a"),
      restarted("a")
    ]
    const rewritten = TaskBook.replay(history).tasks.get(id("a"))!
    expect(rewritten.skips).toBe(0)
    expect(Task.daysPutOff(rewritten, today)).toBe(0)

    const replanned = TaskBook.replay([...history, moved("a", Task.scheduled(yesterday)), skipped("a")])
    expect(replanned.tasks.get(id("a"))?.skips).toBe(1)
    expect(Task.daysPutOff(replanned.tasks.get(id("a"))!, today)).toBe(1)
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
      moved("dropped", Task.canceled),
      created("check back today", Task.waiting(today)),
      created("check back next week", Task.inbox),
      moved("check back next week", Task.waiting(day("2026-10-28"))),
      created("check back late", Task.waiting(day("2026-10-19"))),
      created("check back tomorrow", Task.waiting(tomorrow))
    ])
    const ids = (tasks: ReadonlyArray<Task.Task>) => tasks.map((t) => t.id)
    expect(ids(TaskBook.leftovers(book, today))).toEqual(["old", "late"])
    expect(ids(TaskBook.scheduledOn(book, today))).toEqual(["now"])
    expect(ids(TaskBook.doneOn(book, today))).toEqual(["finished"])
    expect(ids(TaskBook.upcoming(book, today))).toEqual(["next"])
    expect(ids(TaskBook.backlog(book))).toEqual(["someday"])
    expect(ids(TaskBook.waiting(book, today))).toEqual(["check back tomorrow", "check back next week"])
    expect(ids(TaskBook.checkBack(book, today))).toEqual(["check back late", "check back today"])
  })

  it("logs what got done before a day by the day it got done, the latest day first", () => {
    const lastWeek = day("2026-10-14")
    const book = TaskBook.replay([
      created("yesterday-first", Task.scheduled(yesterday)),
      created("last-week", Task.backlog),
      created("today", Task.scheduled(today)),
      created("dropped", Task.scheduled(yesterday)),
      created("yesterday-second", Task.inbox),
      moved("yesterday-second", Task.done(yesterday)),
      moved("last-week", Task.done(lastWeek)),
      moved("today", Task.done(today)),
      moved("dropped", Task.canceled),
      moved("yesterday-first", Task.done(yesterday))
    ])
    const log = TaskBook.doneBefore(book, today).map(({ date, tasks }) => [date, tasks.map((t) => t.id)])
    expect(log).toEqual([
      [yesterday, ["yesterday-first", "yesterday-second"]],
      [lastWeek, ["last-week"]]
    ])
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

  it("logs routine days once each, takes them back, and lists them with the day's tasks", () => {
    const h = RoutineId.make("run")
    const routineEvent = (event: TaskBook.Recorded["event"]): TaskBook.Recorded => ({ event, at: 0 })
    const logged = (date: LocalDate, undone?: boolean) =>
      routineEvent({ _tag: "HabitLogged", payload: { id: h, date, ...(undone ? { undone } : {}) } })
    const book = TaskBook.replay([
      logged(yesterday), // before the routine exists on this device: skipped
      routineEvent({ _tag: "HabitCreated", payload: { id: h, name: title("Run") } }),
      logged(day("2026-10-18")),
      logged(yesterday),
      logged(day("2026-10-19")),
      logged(yesterday),
      logged(day("2026-10-19"), true),
      created("a", Task.done(yesterday))
    ])
    expect(book.routines.get(h)?.days).toEqual([yesterday, day("2026-10-18")])
    expect(TaskBook.doneBefore(book, today).map((d) => [d.date, d.tasks.length, d.routines.map((x) => x.name)]))
      .toEqual([[yesterday, 1, ["Run"]], [day("2026-10-18"), 0, ["Run"]]])
    const archived = TaskBook.apply(book, routineEvent({ _tag: "HabitArchived", payload: { id: h, archived: true } }))
    expect(TaskBook.doneBefore(archived, today).map((d) => d.routines.length)).toEqual([0])
  })

  it("apply leaves the previous book untouched", () => {
    const before = TaskBook.replay([created("a", Task.backlog)])
    const after = TaskBook.apply(before, moved("a", Task.canceled))
    expect(before.tasks.get(id("a"))?.placement).toEqual(Task.backlog)
    expect(after.tasks.get(id("a"))?.placement).toEqual(Task.canceled)
  })
})

describe("TaskBook in the Swift core", () => {
  // A journal this big grows the core's memory on the way in, which the web app's launch replay does with a real
  // store and the small books above never do.
  it("replays a large journal in one call", () => {
    const history = Array.from({ length: 3000 }, (_, i) => ({
      ...created(`t${i}`, Task.backlog),
      event: {
        _tag: "TaskCreated" as const,
        payload: { id: id(`t${i}`), title: title(`Task ${i} ${"x".repeat(100)}`), placement: Task.backlog }
      }
    }))
    const book = TaskBook.replay(history)
    expect(book.tasks.size).toBe(3000)
    expect(TaskBook.backlog(book)).toHaveLength(3000)
  })
})
