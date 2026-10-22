import { assert, describe, it } from "@effect/vitest"
import { Effect, Layer, Stream } from "effect"
import * as EventJournal from "effect/eventlog/EventJournal"
import { LocalDate } from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import * as Storage from "./Storage.ts"
import { TaskStore } from "./TaskStore.ts"

const today = LocalDate.make("2026-10-21")
const tomorrow = LocalDate.make("2026-10-22")

const current = TaskStore.use((store) => store.changes.pipe(Stream.runHead)).pipe(
  Effect.map((book) => book._tag === "Some" ? book.value : assert.fail("no book"))
)

const TestStore = TaskStore.layer.pipe(Layer.provide(Storage.memory))

describe("TaskStore", () => {
  it.effect("adds, defers and completes a task", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const id = yield* store.add("  Water plants  ", Task.scheduled(today))
      yield* store.move(id, Task.scheduled(tomorrow))
      yield* store.move(id, Task.done(tomorrow))

      const task = (yield* current).get(id)
      assert.strictEqual(task?.title, "Water plants")
      assert.deepStrictEqual(task?.placement, Task.done(tomorrow))
      assert.strictEqual(task?.deferrals, 1)
    }).pipe(Effect.provide(TestStore)))

  it.effect("rejects blank titles without writing anything", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const error = yield* Effect.flip(store.add("   ", Task.backlog))
      assert.strictEqual(error._tag, "InvalidTitle")
      assert.strictEqual((yield* current).size, 0)
    }).pipe(Effect.provide(TestStore)))

  it.effect("refuses to change a task that doesn't exist", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const error = yield* Effect.flip(store.move(Task.TaskId.make("nope"), Task.canceled))
      assert.strictEqual(error._tag, "TaskNotFound")
      const journal = yield* EventJournal.EventJournal
      assert.strictEqual((yield* journal.entries).length, 0)
    }).pipe(Effect.provide(Layer.provideMerge(TaskStore.layer, Storage.memory))))

  it.effect("rebuilds the same book from the journal on restart", () =>
    Effect.gen(function*() {
      const journal = yield* EventJournal.makeMemory
      const session = TaskStore.layer.pipe(
        Layer.provide(Layer.merge(Layer.succeed(EventJournal.EventJournal, journal), Storage.ephemeralIdentity)),
        Layer.fresh
      )

      const id = yield* Effect.gen(function*() {
        const store = yield* TaskStore
        const id = yield* store.add("Call mom", Task.scheduled(today))
        yield* store.rename(id, "Call Mom")
        yield* store.move(id, Task.backlog)
        return id
      }).pipe(Effect.provide(session))

      const restored = yield* current.pipe(Effect.provide(session))
      assert.strictEqual(restored.get(id)?.title, "Call Mom")
      assert.deepStrictEqual(restored.get(id)?.placement, Task.backlog)
    }))
})
