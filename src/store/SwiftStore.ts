import { Effect, Layer, SubscriptionRef } from "effect"
import * as Core from "../core/wasm.ts"
import type { TaskId } from "../core/Task.ts"
import { TaskNotFound } from "../core/Task.ts"
import * as TaskBook from "../core/TaskBook.ts"
import type { TaskEvent } from "../core/TaskEvents.ts"
import { makeTaskStore, StorageError, TaskStore } from "./TaskStore.ts"

/**
 * TaskStore on the Swift device store (WhatDoSync.Store in the core), which syncs with the Swift server
 * (swift/Server) over its own protocol. The store decides everything; this file only keeps its entries on a `Disk`,
 * carries its messages over a WebSocket, and runs the commands it returns, in order.
 */

/** An event as it's stored and synced. */
export interface Entry {
  readonly id: string
  readonly at: number
  readonly event: unknown
}

type Command =
  | { readonly type: "save"; readonly entries: ReadonlyArray<Entry>; readonly pending: boolean }
  | { readonly type: "acked"; readonly ids: ReadonlyArray<string> }
  | { readonly type: "cursor"; readonly seq: number }
  | { readonly type: "send"; readonly text: string }

/** Where a device keeps its entries, which ones the server hasn't acked, and how far it has read the server. */
export interface Disk {
  readonly load: () => Promise<{ entries: Array<Entry>; pending: Array<string>; cursor: number }>
  readonly run: (command: Exclude<Command, { type: "send" }>) => Promise<void>
  /** Whether the journal from before the Swift store was already copied in, and marking it done. */
  readonly imported: () => Promise<boolean>
  readonly markImported: () => Promise<void>
}

export const memoryDisk = (): Disk & { readonly entries: Map<string, Entry & { pending: boolean }> } => {
  const entries = new Map<string, Entry & { pending: boolean }>()
  let cursor = 0
  let imported = false
  return {
    entries,
    load: async () => ({
      entries: [...entries.values()].map(({ id, at, event }) => ({ id, at, event })),
      pending: [...entries.values()].filter((e) => e.pending).map((e) => e.id),
      cursor
    }),
    run: async (command) => {
      if (command.type === "save") for (const e of command.entries) entries.set(e.id, { ...e, pending: command.pending })
      if (command.type === "acked") for (const id of command.ids) entries.get(id)!.pending = false
      if (command.type === "cursor") cursor = command.seq
    },
    imported: async () => imported,
    markImported: async () => void (imported = true)
  }
}

const request = <T>(r: IDBRequest<T>) =>
  new Promise<T>((resolve, reject) => {
    r.onsuccess = () => resolve(r.result)
    r.onerror = () => reject(r.error)
  })

/** IndexedDB, in its own database: the Effect journal's stays as it was, for switching back. */
export const indexedDbDisk = (name = "whatdo-store-v1"): Disk => {
  const open = new Promise<IDBDatabase>((resolve, reject) => {
    const r = indexedDB.open(name, 1)
    r.onupgradeneeded = () => {
      r.result.createObjectStore("entries", { keyPath: "id" })
      r.result.createObjectStore("meta")
    }
    r.onsuccess = () => resolve(r.result)
    r.onerror = () => reject(r.error)
  })
  const tx = async (mode: IDBTransactionMode, work: (entries: IDBObjectStore, meta: IDBObjectStore) => void) => {
    const t = (await open).transaction(["entries", "meta"], mode)
    work(t.objectStore("entries"), t.objectStore("meta"))
    await new Promise<void>((resolve, reject) => {
      t.oncomplete = () => resolve()
      t.onerror = t.onabort = () => reject(t.error)
    })
  }
  const meta = async (key: string) =>
    request((await open).transaction("meta").objectStore("meta").get(key)) as Promise<unknown>
  return {
    load: async () => {
      const db = await open
      const stored = await request(db.transaction("entries").objectStore("entries").getAll()) as Array<
        Entry & { pending: boolean }
      >
      return {
        entries: stored.map(({ id, at, event }) => ({ id, at, event })),
        pending: stored.filter((e) => e.pending).map((e) => e.id),
        cursor: (await meta("cursor") as number | undefined) ?? 0
      }
    },
    run: async (command) => {
      if (command.type === "save") {
        await tx("readwrite", (entries) => {
          for (const e of command.entries) entries.put({ ...e, pending: command.pending })
        })
      } else if (command.type === "acked") {
        const db = await open
        const t = db.transaction("entries", "readwrite")
        const entries = t.objectStore("entries")
        await Promise.all(command.ids.map(async (id) => {
          const e = await request(entries.get(id))
          if (e) entries.put({ ...e, pending: false })
        }))
      } else {
        await tx("readwrite", (_, meta) => meta.put(command.seq, "cursor"))
      }
    },
    imported: async () => (await meta("imported")) === true,
    markImported: () => tx("readwrite", (_, meta) => meta.put(true, "imported"))
  }
}

/** A time-ordered id (UUIDv7), like the server gives the events it records. */
export const uuidV7 = (millis = Date.now()): string => {
  const bytes = crypto.getRandomValues(new Uint8Array(16))
  for (let i = 0; i < 6; i++) bytes[i] = Math.floor(millis / 2 ** (8 * (5 - i))) & 0xff
  bytes[6] = 0x70 | (bytes[6]! & 0x0f)
  bytes[8] = 0x80 | (bytes[8]! & 0x3f)
  const hex = [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("")
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}

/** The tasks an event changes, which must exist for it to be recorded, as the Effect store's handlers check. */
const tasksNamed = (event: TaskEvent): ReadonlyArray<TaskId> => {
  if (event._tag === "TaskCreated" || !event._tag.startsWith("Task")) return []
  const payload = event.payload as { readonly id: TaskId; readonly anchor?: TaskId }
  return payload.anchor === undefined ? [payload.id] : [payload.id, payload.anchor]
}

export interface Options {
  readonly disk: Disk
  /** The sync socket's URL; without one the store stays offline. */
  readonly url?: string | undefined
  /** Entries recorded before the Swift store (the Effect journal), copied in once. */
  readonly legacy?: Effect.Effect<ReadonlyArray<Entry>> | undefined
  readonly WebSocket?: typeof globalThis.WebSocket
}

export const layer = (options: Options): Layer.Layer<TaskStore> =>
  Layer.effect(
    TaskStore,
    Effect.gen(function*() {
      const store = yield* Effect.acquireRelease(Effect.sync(Core.storeOpen), (handle) =>
        Effect.sync(() => Core.storeClose(handle)))
      const book = yield* SubscriptionRef.make(TaskBook.empty)
      let socket: WebSocket | undefined
      let open = false
      // Inputs go to the store one at a time, and each one's commands run before the next input.
      let queue: Promise<void> = Promise.resolve()
      const feed = (input: unknown): Promise<void> => {
        const run = queue.then(async () => {
          const answer = Core.storeInput(store, input)
          if (answer.book) {
            const next = TaskBook.adopt(Effect.runSync(SubscriptionRef.get(book)), answer.book)
            Effect.runSync(SubscriptionRef.set(book, next))
          }
          for (const command of answer.commands as ReadonlyArray<Command>) {
            if (command.type === "send") {
              if (open) socket?.send(command.text)
            } else await options.disk.run(command)
          }
        })
        queue = run.catch(() => {})
        return run
      }

      const stored = yield* Effect.promise(() => options.disk.load())
      yield* Effect.promise(() => feed({ type: "loaded", ...stored }))
      if (options.legacy && !(yield* Effect.promise(() => options.disk.imported()))) {
        const entries = yield* options.legacy
        yield* Effect.promise(async () => {
          if (entries.length > 0) await feed({ type: "imported", entries })
          await options.disk.markImported()
        })
      }

      const url = options.url
      if (url !== undefined) {
        const Socket = options.WebSocket ?? globalThis.WebSocket
        let stopped = false
        const connect = () => {
          if (stopped) return
          const ws = new Socket(url)
          socket = ws
          ws.onopen = () => {
            open = true
            void feed({ type: "connected" })
          }
          ws.onmessage = (message) => void feed({ type: "received", text: String(message.data) })
          ws.onclose = () => {
            if (socket !== ws) return
            open = false
            void feed({ type: "disconnected" })
            // An unreachable server never blocks anything: writes wait on the disk until it's back.
            setTimeout(connect, 5_000)
          }
        }
        connect()
        yield* Effect.addFinalizer(() =>
          Effect.sync(() => {
            stopped = true
            socket?.close()
          })
        )
      }

      return makeTaskStore(SubscriptionRef.changes(book), (event) =>
        Effect.gen(function*() {
          const current = yield* SubscriptionRef.get(book)
          const missing = tasksNamed(event).find((id) => !current.tasks.has(id))
          if (missing !== undefined) return yield* new TaskNotFound({ id: missing })
          yield* Effect.tryPromise({
            try: () => feed({ type: "write", event, id: uuidV7(), now: Date.now() }),
            catch: (cause) => new StorageError({ cause })
          })
        }))
    })
  )
