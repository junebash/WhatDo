import { assert, describe, it } from "@effect/vitest"
import { Effect, Exit, Layer, Scope, Stream } from "effect"
import { LocalDate } from "../core/LocalDate.ts"
import * as Task from "../core/Task.ts"
import * as SwiftStore from "./SwiftStore.ts"
import { TaskStore } from "./TaskStore.ts"

const today = LocalDate.make("2026-10-21")
const tomorrow = LocalDate.make("2026-10-22")

/** The sync protocol's server side, in memory, as swift/Server/Sources/Server/Sync.swift answers it. */
const makeServer = () => {
  const log: Array<SwiftStore.Entry & { seq: number }> = []
  const clients = new Set<FakeSocket>()
  let online = true
  class FakeSocket {
    onopen: (() => void) | null = null
    onmessage: ((m: { data: string }) => void) | null = null
    onclose: (() => void) | null = null
    constructor(readonly url: string) {
      queueMicrotask(() => {
        if (!online) return this.onclose?.()
        clients.add(this)
        this.onopen?.()
      })
    }
    send(text: string) {
      const message = JSON.parse(text)
      if (message.type === "hello") {
        const events = log.filter((e) => e.seq > message.after)
        this.deliver({ type: "events", events, through: log.length })
      } else if (message.type === "push") {
        const fresh = message.events.filter((e: SwiftStore.Entry) => !log.some((l) => l.id === e.id))
        const sequenced = fresh.map((e: SwiftStore.Entry) => ({ ...e, seq: log.length + 1 + fresh.indexOf(e) }))
        log.push(...sequenced)
        if (sequenced.length > 0) {
          for (const c of clients) c.deliver({ type: "events", events: sequenced, through: log.length })
        }
        this.deliver({ type: "ack", ids: message.events.map((e: SwiftStore.Entry) => e.id) })
      }
    }
    deliver(message: unknown) {
      queueMicrotask(() => this.onmessage?.({ data: JSON.stringify(message) }))
    }
    close() {
      clients.delete(this)
    }
  }
  return {
    log,
    Socket: FakeSocket as unknown as typeof WebSocket,
    setOnline: (value: boolean) => {
      online = value
    }
  }
}

const settle = Effect.promise(() => new Promise((resolve) => setTimeout(resolve, 20)))

const current = TaskStore.use((store) => store.changes.pipe(Stream.runHead)).pipe(
  Effect.map((book) => book._tag === "Some" ? book.value : assert.fail("no book"))
)

/** A device: its own store over `disk`, built in its own scope so a test can close it like quitting the app. */
const device = (options: SwiftStore.Options) =>
  Effect.gen(function*() {
    const scope = yield* Scope.make()
    const context = yield* Layer.buildWithScope(SwiftStore.layer(options), scope)
    return {
      run: <A, E>(effect: Effect.Effect<A, E, TaskStore>) => Effect.provide(effect, context),
      close: Scope.close(scope, Exit.void)
    }
  })

describe("SwiftStore", () => {
  it.effect("keeps writes on its disk, and syncs them once a server answers", () =>
    Effect.gen(function*() {
      const disk = SwiftStore.memoryDisk()
      const offline = yield* device({ disk })
      const id = yield* offline.run(TaskStore.use((s) => s.add("  Water plants ", Task.scheduled(today))))
      yield* offline.run(TaskStore.use((s) => s.move(id, Task.scheduled(tomorrow))))
      yield* offline.close
      assert.deepStrictEqual([...disk.entries.values()].map((e) => e.pending), [true, true])

      const server = makeServer()
      const online = yield* device({ disk, url: "ws://x", WebSocket: server.Socket })
      const task = (yield* online.run(current)).tasks.get(id)
      assert.strictEqual(task?.title, "Water plants")
      assert.strictEqual(task?.deferrals, 1)
      yield* settle
      assert.strictEqual(server.log.length, 2)
      assert.deepStrictEqual([...disk.entries.values()].map((e) => e.pending), [false, false])
      yield* online.close
    }))

  it.effect("brings devices to the same book, the newest edit winning", () =>
    Effect.gen(function*() {
      const server = makeServer()
      const a = yield* device({ disk: SwiftStore.memoryDisk(), url: "ws://x", WebSocket: server.Socket })
      const b = yield* device({ disk: SwiftStore.memoryDisk(), url: "ws://x", WebSocket: server.Socket })
      yield* settle
      const id = yield* a.run(TaskStore.use((s) => s.add("Call Sam", Task.inbox)))
      yield* settle
      assert.strictEqual((yield* b.run(current)).tasks.get(id)?.title, "Call Sam")

      // C joins later, gets everything, and two renames from two devices settle on the newer one everywhere.
      const c = yield* device({ disk: SwiftStore.memoryDisk(), url: "ws://x", WebSocket: server.Socket })
      yield* settle
      yield* c.run(TaskStore.use((s) => s.rename(id, "Older")))
      yield* a.run(TaskStore.use((s) => s.rename(id, "Newest")))
      yield* settle
      const books = [yield* a.run(current), yield* c.run(current)]
      assert.deepStrictEqual(books.map((book) => book.tasks.get(id)?.title as string), ["Newest", "Newest"])
      assert.deepStrictEqual([...books[0]!.tasks.values()], [...books[1]!.tasks.values()])
      yield* a.close
      yield* b.close
      yield* c.close
    }))

  it.effect("opens a store big enough to grow the core's memory", () =>
    Effect.gen(function*() {
      const disk = SwiftStore.memoryDisk()
      // About 100 KB of entries, where 16 KB was enough to break step 3's first build.
      yield* Effect.promise(() =>
        disk.run({
          type: "save",
          pending: false,
          entries: Array.from({ length: 600 }, (_, i) => ({
            id: SwiftStore.uuidV7(1_790_000_000_000 + i),
            at: 1_790_000_000_000 + i,
            event: { _tag: "TaskCreated", payload: { id: `t${i}`, title: `Task ${i} `.repeat(8).trim(), placement: { _tag: "Inbox" } } }
          }))
        })
      )
      const d = yield* device({ disk })
      assert.strictEqual((yield* d.run(current)).tasks.size, 600)
      yield* d.close
    }))

  it.effect("refuses to change a task it doesn't have, writing nothing", () =>
    Effect.gen(function*() {
      const disk = SwiftStore.memoryDisk()
      const d = yield* device({ disk })
      const missing = Task.TaskId.make("nope")
      const result = yield* d.run(TaskStore.use((s) => s.rename(missing, "x"))).pipe(Effect.flip)
      assert.strictEqual(result._tag, "TaskNotFound")
      // Habits and projects name nothing that has to exist.
      yield* d.run(TaskStore.use((s) => s.addHabit("Run")))
      assert.strictEqual(disk.entries.size, 1)
      yield* d.close
    }))

  it.effect("copies the journal from before it in once, and pushes it", () =>
    Effect.gen(function*() {
      const server = makeServer()
      const disk = SwiftStore.memoryDisk()
      const old: Array<SwiftStore.Entry> = [{
        id: "01a22e12-4677-7000-a3f5-9be0118b8691",
        at: 1_790_000_000_000,
        event: { _tag: "TaskCreated", payload: { id: "t", title: "From before", placement: { _tag: "Inbox" } } }
      }]
      let reads = 0
      const legacy = Effect.sync(() => {
        reads++
        return old
      })
      const first = yield* device({ disk, legacy, url: "ws://x", WebSocket: server.Socket })
      yield* settle
      assert.strictEqual((yield* first.run(current)).tasks.get(Task.TaskId.make("t"))?.createdAt, 1_790_000_000_000)
      assert.deepStrictEqual(server.log.map((e) => e.id), [old[0]!.id])
      yield* first.close
      const second = yield* device({ disk, legacy, url: "ws://x", WebSocket: server.Socket })
      yield* settle
      assert.strictEqual(reads, 1)
      assert.strictEqual(server.log.length, 1)
      yield* second.close
    }))
})
