import { assert, describe, it, vi } from "@effect/vitest"
import { Context, Effect, Exit, Layer, Schedule, Scope, Stream } from "effect"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import * as EventLogEncryption from "effect/eventlog/EventLogEncryption"
import { EventLogCompactionRpcs, EventLogRemoteRpcs } from "effect/eventlog/EventLogMessage"
import * as EventLogRemote from "effect/eventlog/EventLogRemote"
import * as EventLogServerEncrypted from "effect/eventlog/EventLogServerEncrypted"
import { RpcTest } from "effect/rpc"
import { Context as TaskContext } from "../domain/Context.ts"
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

      const task = (yield* current).tasks.get(id)
      assert.strictEqual(task?.title, "Water plants")
      assert.deepStrictEqual(task?.placement, Task.done(tomorrow))
      assert.strictEqual(task?.deferrals, 1)
    }).pipe(Effect.provide(TestStore)))

  it.effect("rejects blank titles without writing anything", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const error = yield* Effect.flip(store.add("   ", Task.backlog))
      assert.strictEqual(error._tag, "InvalidTitle")
      assert.strictEqual((yield* current).tasks.size, 0)
    }).pipe(Effect.provide(TestStore)))

  it.effect("refuses to change a task that doesn't exist", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const error = yield* Effect.flip(store.move(Task.TaskId.make("nope"), Task.canceled))
      assert.strictEqual(error._tag, "TaskNotFound")
      const journal = yield* EventJournal.EventJournal
      assert.strictEqual((yield* journal.entries).length, 0)
    }).pipe(Effect.provide(Layer.provideMerge(TaskStore.layer, Storage.memory))))

  it.effect("replays rapid writes in the order they were made", () =>
    Effect.gen(function*() {
      const journal = yield* EventJournal.makeMemory
      const session = TaskStore.layer.pipe(
        Layer.provide(Layer.merge(Layer.succeed(EventJournal.EventJournal, journal), Storage.ephemeralIdentity)),
        Layer.fresh
      )
      const placements = [Task.backlog, Task.scheduled(today), Task.canceled, Task.scheduled(tomorrow)]

      const id = yield* Effect.gen(function*() {
        const store = yield* TaskStore
        const id = yield* store.add("Flip-flop", Task.backlog)
        for (let i = 0; i < 20; i++) yield* store.move(id, placements[i % placements.length]!)
        return id
      }).pipe(Effect.provide(session))

      const stamps = (yield* journal.entries).map((e) => e.createdAtMillis)
      assert.deepStrictEqual(stamps, [...new Set(stamps)].sort((a, b) => a - b))
      const restored = yield* current.pipe(Effect.provide(session))
      assert.deepStrictEqual(restored.tasks.get(id)?.placement, Task.scheduled(tomorrow))
    }))

  it.effect("keeps habits, their days and rhythm across a restart", () =>
    Effect.gen(function*() {
      const journal = yield* EventJournal.makeMemory
      const session = TaskStore.layer.pipe(
        Layer.provide(Layer.merge(Layer.succeed(EventJournal.EventJournal, journal), Storage.ephemeralIdentity)),
        Layer.fresh
      )
      const id = yield* Effect.gen(function*() {
        const store = yield* TaskStore
        const id = yield* store.addHabit(" Water plants ", { min: 3, max: 3 })
        yield* store.logHabit(id, today)
        yield* store.logHabit(id, tomorrow)
        yield* store.logHabit(id, tomorrow, false)
        yield* store.putOffHabit(id, { until: tomorrow, on: today })
        return id
      }).pipe(Effect.provide(session))

      const habit = (yield* current.pipe(Effect.provide(session))).habits.get(id)
      assert.strictEqual(habit?.name, "Water plants")
      assert.deepStrictEqual(habit?.rhythm, { min: 3, max: 3 })
      assert.deepStrictEqual(habit?.days, [today])
      assert.deepStrictEqual(habit?.putOff, { until: tomorrow, on: today })
    }))

  it.effect("keeps writing when the wall clock stalls", () =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const now = vi.spyOn(Date, "now").mockReturnValue(Date.UTC(2026, 9, 21))
      yield* Effect.addFinalizer(() => Effect.sync(() => now.mockRestore()))
      const id = yield* store.add("Frozen", Task.backlog)
      yield* store.move(id, Task.scheduled(today))
      assert.deepStrictEqual((yield* current).tasks.get(id)?.placement, Task.scheduled(today))
    }).pipe(Effect.scoped, Effect.provide(TestStore)))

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
      assert.strictEqual(restored.tasks.get(id)?.title, "Call Mom")
      assert.deepStrictEqual(restored.tasks.get(id)?.placement, Task.backlog)
    }))

  it.effect("keeps skips, undone skips and moves, and a fresh start across a restart", () =>
    Effect.gen(function*() {
      const journal = yield* EventJournal.makeMemory
      const session = TaskStore.layer.pipe(
        Layer.provide(Layer.merge(Layer.succeed(EventJournal.EventJournal, journal), Storage.ephemeralIdentity)),
        Layer.fresh
      )

      const { taxes, garage } = yield* Effect.gen(function*() {
        const store = yield* TaskStore
        const taxes = yield* store.add("Taxes", Task.scheduled(today))
        const garage = yield* store.add("Clean out garage", Task.inbox)
        for (let i = 0; i < 3; i++) yield* store.skip(taxes)
        yield* store.undoSkip(taxes)
        const before = (yield* current).tasks.get(taxes) ?? assert.fail("no task")
        yield* store.move(taxes, Task.scheduled(tomorrow))
        yield* store.undoMove(before)
        yield* store.skip(garage)
        yield* store.restart(garage)
        assert.strictEqual((yield* Effect.flip(store.skip(Task.TaskId.make("nope"))))._tag, "TaskNotFound")
        return { taxes, garage }
      }).pipe(Effect.provide(session))

      const restored = yield* current.pipe(Effect.provide(session))
      assert.strictEqual(restored.tasks.get(taxes)?.skips, 2)
      assert.deepStrictEqual(restored.tasks.get(taxes)?.placement, Task.scheduled(today))
      assert.strictEqual(restored.tasks.get(taxes)?.deferrals, 0)
      assert.strictEqual(restored.tasks.get(garage)?.skips, 0)
      assert.deepStrictEqual(restored.tasks.get(garage)?.placement, Task.inbox)
    }))

  it.effect("keeps contexts, projects and notes across a restart", () =>
    Effect.gen(function*() {
      const journal = yield* EventJournal.makeMemory
      const session = TaskStore.layer.pipe(
        Layer.provide(Layer.merge(Layer.succeed(EventJournal.EventJournal, journal), Storage.ephemeralIdentity)),
        Layer.fresh
      )
      const errands = TaskContext.make("errands")

      const written = yield* Effect.gen(function*() {
        const store = yield* TaskStore
        assert.strictEqual((yield* Effect.flip(store.createProject("  ")))._tag, "InvalidTitle")
        const trip = yield* store.createProject(" Trip to Lisbon ")
        const done = yield* store.createProject("Done with")
        const flights = yield* store.add("Book flights", Task.backlog, { context: errands, project: trip })
        const pack = yield* store.add("Pack", Task.scheduled(today), { notes: "  passport\n\n  chargers  " })
        const call = yield* store.add("Call dentist", Task.inbox, { notes: "   " })
        yield* store.setNotes(call, "555-0134, ask for Dr. Ruiz")
        yield* store.setNotes(flights, "TAP")
        yield* store.setNotes(flights, " \n ")
        assert.strictEqual((yield* Effect.flip(store.setNotes(pack, "x".repeat(5001))))._tag, "InvalidNotes")
        yield* store.setProject(pack, trip)
        yield* store.setContext(pack, errands)
        yield* store.setContext(flights, undefined)
        yield* store.setProject(flights, undefined)
        yield* store.closeProject(done)
        return { book: yield* current, trip, done, flights, pack, call }
      }).pipe(Effect.provide(session))

      const { book, trip, done, flights, pack, call } = written
      assert.strictEqual(book.projects.get(trip)?.name, "Trip to Lisbon")
      assert.strictEqual(book.projects.get(done)?.closed, true)
      assert.strictEqual(book.tasks.get(flights)?.context, undefined)
      assert.strictEqual(book.tasks.get(flights)?.project, undefined)
      assert.strictEqual(book.tasks.get(pack)?.context, errands)
      assert.strictEqual(book.tasks.get(pack)?.project, trip)
      assert.strictEqual(book.tasks.get(pack)?.notes, "passport\n\n  chargers")
      assert.strictEqual(book.tasks.get(call)?.notes, "555-0134, ask for Dr. Ruiz")
      assert.strictEqual(book.tasks.get(flights)?.notes, undefined)

      const restored = yield* current.pipe(Effect.provide(session))
      assert.deepStrictEqual([...restored.tasks], [...book.tasks])
      assert.deepStrictEqual([...restored.projects], [...book.projects])
    }))

  it.live("devices sharing a sync key converge when an older edit syncs late", () =>
    Effect.gen(function*() {
      const server = yield* Layer.build(
        EventLogServerEncrypted.layerRpcHandlers.pipe(Layer.provide(EventLogServerEncrypted.layerStorageMemory))
      )
      const remote = Layer.effect(EventLogRemote.EventLogRemote, EventLogRemote.makeEncrypted).pipe(
        Layer.provide(
          Layer.effect(
            EventLogRemote.EventLogRemoteClient,
            RpcTest.makeClient(EventLogRemoteRpcs.merge(EventLogCompactionRpcs))
          )
        ),
        Layer.provide(EventLogEncryption.layerSubtle),
        Layer.provide(Layer.succeedContext(server))
      )
      const identity = yield* EventLog.makeIdentity.pipe(Effect.provide(EventLogEncryption.layerSubtle))
      const device = () =>
        Layer.build(
          TaskStore.layer.pipe(
            Layer.provide(Layer.merge(EventJournal.layerMemory, Layer.succeed(EventLog.Identity, identity))),
            Layer.fresh
          )
        )
      const goOnline = (device: Context.Context<EventLog.Registry>) =>
        Effect.gen(function*() {
          const scope = yield* Scope.make()
          yield* Layer.buildWithScope(remote.pipe(Layer.provide(Layer.succeedContext(device))), scope)
          return scope
        })
      const titleOn = (device: Context.Context<TaskStore>, id: Task.TaskId) =>
        current.pipe(Effect.map((book) => book.tasks.get(id)?.title), Effect.provide(device))
      const eventually = (check: Effect.Effect<boolean>) =>
        check.pipe(
          Effect.flatMap((ok) => ok ? Effect.void : Effect.fail("not yet")),
          Effect.retry({ schedule: Schedule.spaced("10 millis"), times: 300 }),
          Effect.orDie
        )

      const a = yield* device()
      const b = yield* device()
      yield* goOnline(a)
      const bOnline = yield* goOnline(b)

      const id = yield* TaskStore.use((store) => store.add("Water plants", Task.backlog)).pipe(Effect.provide(a))
      yield* eventually(titleOn(b, id).pipe(Effect.map((title) => title === "Water plants")))

      yield* Scope.close(bOnline, Exit.void)
      yield* TaskStore.use((store) => store.rename(id, "Older, from A")).pipe(Effect.provide(a))
      yield* Effect.sleep("5 millis")
      yield* TaskStore.use((store) => store.rename(id, "Newer, from B")).pipe(Effect.provide(b))
      const bBackOnline = yield* goOnline(b)

      // B receives A's rename after its own newer one; both must settle on the newer title.
      yield* eventually(
        Effect.zipWith(titleOn(a, id), titleOn(b, id), (ta, tb) => ta === "Newer, from B" && tb === "Newer, from B")
      )
      yield* Effect.sleep("50 millis")
      assert.strictEqual(yield* titleOn(b, id), "Newer, from B")

      // Reorders of different tasks still depend on each other, so a late one must replay with the rest.
      const later = yield* Effect.forEach(["Second", "Third"], (title) =>
        TaskStore.use((store) => store.add(title, Task.backlog)).pipe(Effect.provide(a)))
      const [first, second, third] = [id, later[0]!, later[1]!]
      const orderOn = (device: Context.Context<TaskStore>) =>
        current.pipe(Effect.map((book) => [...book.tasks.keys()].join()), Effect.provide(device))
      yield* eventually(orderOn(b).pipe(Effect.map((order) => order === [first, second, third].join())))

      yield* Scope.close(bBackOnline, Exit.void)
      yield* TaskStore.use((store) => store.reorder(first, third, "after")).pipe(Effect.provide(a))
      yield* Effect.sleep("5 millis")
      yield* TaskStore.use((store) => store.reorder(third, second, "before")).pipe(Effect.provide(b))
      yield* goOnline(b)

      const expected = [third, second, first].join()
      yield* eventually(Effect.zipWith(orderOn(a), orderOn(b), (oa, ob) => oa === expected && ob === expected))
      yield* Effect.sleep("50 millis")
      assert.strictEqual(yield* orderOn(b), expected)
    }).pipe(Effect.scoped))
})
