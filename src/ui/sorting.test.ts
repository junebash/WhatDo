import { assert, describe, it } from "@effect/vitest"
import { Effect, Layer, Stream } from "effect"
import { LocalDate } from "../core/LocalDate.ts"
import * as Task from "../core/Task.ts"
import * as TaskBook from "../core/TaskBook.ts"
import * as SwiftStore from "../store/SwiftStore.ts"
import { TaskStore } from "../store/TaskStore.ts"
import * as Sorting from "./sorting.ts"

const friday = LocalDate.make("2026-10-16")
const yesterday = LocalDate.make("2026-10-20")
const today = LocalDate.make("2026-10-21")
const tomorrow = LocalDate.make("2026-10-22")

const book = TaskStore.use((store) => store.changes.pipe(Stream.runHead)).pipe(
  Effect.map((book) => book._tag === "Some" ? book.value : assert.fail("no book"))
)
const taskNow = (id: Task.TaskId) =>
  Effect.map(book, (book) => book.tasks.get(id) ?? assert.fail(`no task ${id}`))

const TestStore = Layer.suspend(() => SwiftStore.layer({ disk: SwiftStore.memoryDisk() }))

describe("sorting", () => {
  it.effect("says where a task went, and undo puts it back as it was", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const id = yield* store.add("Renew passport", Task.scheduled(friday))
      yield* store.move(id, Task.scheduled(yesterday))
      const before = yield* taskNow(id)
      assert.strictEqual(Task.daysPutOff(before, today), 5)
      const cases: ReadonlyArray<readonly [Task.Placement, string]> = [
        [Task.scheduled(today), "Renew passport → Today"],
        [Task.scheduled(tomorrow), "Renew passport → Tomorrow"],
        [Task.backlog, "Renew passport → Backlog"],
        [Task.done(today), "Done: Renew passport"],
        [Task.canceled, "Dropped Renew passport"]
      ]
      for (const [to, text] of cases) {
        const decision = yield* Sorting.decide(yield* taskNow(id), to, today)
        assert.strictEqual(decision.text, text)
        assert.deepStrictEqual((yield* taskNow(id)).placement, to)

        yield* decision.undo
        assert.deepStrictEqual(yield* taskNow(id), before)
      }
      assert.deepStrictEqual(TaskBook.leftovers(yield* book, today).map((task) => task.id), [id])

      // A captured task that was put on today and taken back was never planned.
      const captured = yield* taskNow(yield* store.add("Look into standing desks", Task.inbox))
      const planned = yield* Sorting.decide(captured, Task.scheduled(today), today)
      yield* planned.undo
      assert.deepStrictEqual(yield* taskNow(captured.id), captured)
    }).pipe(Effect.provide(TestStore)))

  it.effect("sends a whole pile to the backlog, and undo puts each task back on its own day", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const taxes = yield* store.add("Taxes", Task.scheduled(friday))
      const dentist = yield* store.add("Call dentist", Task.scheduled(yesterday))
      const desk = yield* store.add("Look into standing desks", Task.inbox)
      const kept = yield* store.add("Groceries", Task.scheduled(today))
      const pile = yield* Effect.forEach([taxes, dentist, desk], taskNow)

      const decision = yield* Sorting.allToBacklog(pile)
      assert.strictEqual(decision.text, "3 moved to Backlog")
      assert.deepStrictEqual(TaskBook.backlog(yield* book).map((task) => task.id), [taxes, dentist, desk])
      assert.deepStrictEqual((yield* taskNow(kept)).placement, Task.scheduled(today))

      yield* decision.undo
      assert.deepStrictEqual((yield* taskNow(taxes)).placement, Task.scheduled(friday))
      assert.deepStrictEqual((yield* taskNow(dentist)).placement, Task.scheduled(yesterday))
      assert.deepStrictEqual((yield* taskNow(desk)).placement, Task.inbox)
      assert.deepStrictEqual(TaskBook.backlog(yield* book), [])
    }).pipe(Effect.provide(TestStore)))

  it.effect("moves none of a pile when one task can't be moved", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const taxes = yield* store.add("Taxes", Task.scheduled(friday))
      const dentist = yield* store.add("Call dentist", Task.scheduled(yesterday))
      const gone: Task.Task = { ...(yield* taskNow(dentist)), id: Task.TaskId.make("gone") }

      const error = yield* Effect.flip(Sorting.allToBacklog([yield* taskNow(taxes), yield* taskNow(dentist), gone]))
      assert.strictEqual(error._tag, "TaskNotFound")
      assert.deepStrictEqual((yield* taskNow(taxes)).placement, Task.scheduled(friday))
      assert.deepStrictEqual((yield* taskNow(dentist)).placement, Task.scheduled(yesterday))
    }).pipe(Effect.provide(TestStore)))

  it.effect("skipping counts and leaves the task where it is, and undo takes back that one skip", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const leftover = yield* store.add("Taxes", Task.scheduled(yesterday))
      const captured = yield* store.add("Ask Jo about the camping trip", Task.inbox)

      yield* Sorting.skip(yield* taskNow(leftover))
      const second = yield* Sorting.skip(yield* taskNow(leftover))
      assert.strictEqual(second.text, "Skipped Taxes. It stays here.")
      assert.strictEqual((yield* taskNow(leftover)).skips, 2)
      assert.deepStrictEqual((yield* taskNow(leftover)).placement, Task.scheduled(yesterday))

      yield* second.undo
      assert.strictEqual((yield* taskNow(leftover)).skips, 1)
      assert.deepStrictEqual((yield* taskNow(leftover)).placement, Task.scheduled(yesterday))

      const inInbox = yield* Sorting.skip(yield* taskNow(captured))
      assert.strictEqual(inInbox.text, "Skipped Ask Jo about the camping trip. It stays in the inbox.")
      assert.deepStrictEqual(TaskBook.inbox(yield* book).map((task) => task.skips), [1])
    }).pipe(Effect.provide(TestStore)))

  it.effect("puts the picked tasks first in the order picked, and undo puts back the old order", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const titles = ["Pharmacy", "Electric bill", "Lease scan", "Laundry", "Cover letter", "Library", "Passport"]
      const ids = yield* Effect.forEach(titles, (title) => store.add(title, Task.scheduled(today)))
      const onToday = () => Effect.map(book, (book) => TaskBook.scheduledOn(book, today).map((task) => task.title))
      const list = yield* Effect.forEach(ids, taskNow)

      // Picked from the bottom and out of order, so neither the old order nor list order passes.
      const decision = yield* Sorting.putFirst([list[6]!, list[1]!, list[4]!], list)
      assert.strictEqual(decision.text, "Three picked. The rest wait under “If there's time”.")
      assert.deepStrictEqual(yield* onToday(), [
        "Passport",
        "Electric bill",
        "Cover letter",
        "Pharmacy",
        "Lease scan",
        "Laundry",
        "Library"
      ])

      yield* decision.undo
      assert.deepStrictEqual(yield* onToday(), titles)
    }).pipe(Effect.provide(TestStore)))

  it.effect("puts a task up now or later today, and writes a first step above its notes, each with undo", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const titles = ["Pharmacy", "Electric bill", "Lease scan", "Laundry", "Cover letter"]
      const ids = yield* Effect.forEach(titles, (title) => store.add(title, Task.scheduled(today)))
      const onToday = () => Effect.map(book, (book) => TaskBook.scheduledOn(book, today).map((task) => task.title))
      const list = () => Effect.forEach(ids, taskNow)

      // From the middle, so the tasks around it keep their order on both sides.
      const up = yield* Sorting.putUpNow((yield* list())[3]!, yield* list())
      assert.strictEqual(up.text, "Up now: Laundry")
      assert.deepStrictEqual(yield* onToday(), ["Laundry", "Pharmacy", "Electric bill", "Lease scan", "Cover letter"])
      yield* up.undo
      assert.deepStrictEqual(yield* onToday(), titles)

      // Down to after the third, so it stays among the three and the second comes up.
      const down = yield* Sorting.putLaterToday(yield* list(), 2)
      assert.strictEqual(down.text, "Pharmacy moved down. Up now: Electric bill")
      assert.deepStrictEqual(yield* onToday(), ["Electric bill", "Lease scan", "Pharmacy", "Laundry", "Cover letter"])
      yield* down.undo
      assert.deepStrictEqual(yield* onToday(), titles)

      yield* store.setNotes(ids[1]!, "Account 4471\nDue the 20th")
      const step = yield* Sorting.addFirstStep(yield* taskNow(ids[1]!), "  Find the login  ")
      assert.strictEqual(step.text, "First step: Find the login")
      assert.strictEqual((yield* taskNow(ids[1]!)).notes, "Find the login\nAccount 4471\nDue the 20th")
      yield* step.undo
      assert.strictEqual((yield* taskNow(ids[1]!)).notes, "Account 4471\nDue the 20th")

      const bare = yield* Sorting.addFirstStep(yield* taskNow(ids[2]!), "Open the scanner app")
      assert.strictEqual((yield* taskNow(ids[2]!)).notes, "Open the scanner app")
      yield* bare.undo
      assert.strictEqual((yield* taskNow(ids[2]!)).notes, undefined)
    }).pipe(Effect.provide(TestStore)))

  it.effect("rewrites a task as its first step, keeping the old title as its project when asked", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const id = yield* store.add("Taxes", Task.scheduled(friday))
      yield* store.skip(id)
      yield* store.move(id, Task.scheduled(yesterday))

      yield* Sorting.rewriteAsFirstStep(yield* taskNow(id), "Find last year's return", true)
      const step = yield* taskNow(id)
      assert.strictEqual(step.title, "Find last year's return")
      assert.strictEqual(step.skips, 0)
      assert.strictEqual(Task.daysPutOff(step, today), 0)
      assert.deepStrictEqual(step.placement, Task.scheduled(yesterday))
      const [entry] = TaskBook.projects(yield* book)
      assert.strictEqual(entry?.project.name, "Taxes")
      assert.deepStrictEqual(entry?.steps.map((task) => task.id), [id])

      // Taking back when it was planned for doesn't bring back how long the old title was put off.
      const when = yield* Sorting.decide(step, Task.scheduled(tomorrow), today)
      yield* when.undo
      assert.deepStrictEqual(yield* taskNow(id), step)
      assert.strictEqual(Task.daysPutOff(yield* taskNow(id), today), 0)

      yield* Sorting.rewriteAsFirstStep(yield* taskNow(id), "Open the shoebox", false)
      assert.strictEqual((yield* taskNow(id)).title, "Open the shoebox")
      assert.strictEqual(TaskBook.projects(yield* book).length, 1)
    }).pipe(Effect.provide(TestStore)))
})
