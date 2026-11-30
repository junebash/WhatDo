import { Effect, Layer, Schedule } from "effect"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import * as EventLogEncryption from "effect/eventlog/EventLogEncryption"
import * as EventLogRemote from "effect/eventlog/EventLogRemote"
import { RpcClient, RpcSerialization } from "effect/rpc"
import * as Socket from "effect/socket/Socket"
import * as SwiftStore from "./SwiftStore.ts"
import { decodeEntry, TaskStore } from "./TaskStore.ts"

const identityKey = "whatdo.identity"
const databaseKey = "whatdo.database"

const read = (key: string) => {
  try {
    return localStorage.getItem(key)
  } catch {
    return null
  }
}

// The identity is also the sync key: every device holding it reads and writes the same encrypted store.
// A device starts with its own and switches to the account's once signed in (adoptAccountKey).
const persistedIdentity = Layer.effect(
  EventLog.Identity,
  Effect.gen(function*() {
    const stored = read(identityKey)
    if (stored !== null) {
      const decoded = yield* Effect.try(() => EventLog.decodeIdentityString(stored)).pipe(Effect.option)
      if (decoded._tag === "Some") return decoded.value
    }
    const identity = yield* EventLog.makeIdentity
    yield* Effect.try(() => localStorage.setItem(identityKey, EventLog.encodeIdentityString(identity))).pipe(
      Effect.ignore
    )
    return identity
  })
).pipe(Layer.provide(EventLogEncryption.layerSubtle))

const currentDatabase = () => read(databaseKey) ?? "whatdo-journal"

/** IndexedDB journal + identity kept in localStorage. */
export const browser = Layer.mergeAll(
  // Not "whatdo": the previous app used that name on the same origin, with an incompatible schema.
  EventJournal.layerIndexedDb({ database: currentDatabase() }).pipe(Layer.orDie),
  persistedIdentity
)

/**
 * Copies every entry from one journal into another, keeping their ids, so they upload under the
 * other journal's key. Ids make it idempotent: a copy that already happened, or the same entries
 * arriving from another device, merge instead of duplicating.
 */
const copyJournal = (from: string, to: string) =>
  Effect.gen(function*() {
    const entries = yield* (yield* EventJournal.makeIndexedDb({ database: from })).entries
    if (entries.length === 0) return
    const target = yield* EventJournal.makeIndexedDb({ database: to })
    // Written as if from a remote that isn't the sync server, so the next sync uploads them all.
    // The task list is rebuilt from the journal on the reload that follows, so nothing to apply here.
    yield* target.writeFromRemote({
      remoteId: EventJournal.makeRemoteIdUnsafe(),
      entries: entries.map((entry, i) => new EventJournal.RemoteEntry({ remoteSequence: i, entry })),
      effect: () => Effect.void
    })
  }).pipe(Effect.scoped)

/**
 * Joins the signed-in account's store, bringing this device's tasks along, and reloads.
 * The server hands the key only to the account's login (server/account.ts). Succeeds with true
 * when the session has expired; offline, or without an account, the device keeps its own key.
 *
 * The journal remembers how far it has read the server, not which key it read as, so each key
 * gets its own database. The old one stays behind, untouched.
 */
export const adoptAccountKey: Effect.Effect<boolean> = Effect.gen(function*() {
  const response = yield* Effect.tryPromise(() => fetch("/sync-key"))
  if (response.status === 401) return true
  if (!response.ok) return false
  const identity = EventLog.decodeIdentityString((yield* Effect.tryPromise(() => response.text())).trim())
  const key = EventLog.encodeIdentityString(identity)
  if (key === read(identityKey)) return false
  const database = `whatdo-${identity.publicKey}`
  yield* copyJournal(currentDatabase(), database)
  localStorage.setItem(identityKey, key)
  localStorage.setItem(databaseKey, database)
  location.reload()
  return false
}).pipe(
  Effect.tapCause(Effect.logWarning),
  Effect.catchCause(() => Effect.succeed(false))
)

export const ephemeralIdentity = Layer.effect(EventLog.Identity, EventLog.makeIdentity).pipe(
  Layer.provide(EventLogEncryption.layerSubtle)
)

/** Fresh, throwaway storage. Each build starts empty. */
export const memory = Layer.merge(EventJournal.layerMemory, ephemeralIdentity)

const remote = (url: Effect.Effect<string>) => EventLogRemote.layerEncrypted.pipe(
  Layer.provide(RpcClient.layerProtocolSocket({ retryTransientErrors: true })),
  Layer.provide(Socket.layerWebSocket(url)),
  Layer.provide(Socket.layerWebSocketConstructorGlobal),
  Layer.provide(RpcSerialization.layerSchemaBinary())
)

/**
 * Syncs with a server's /sync socket. Runs in the background so an unreachable server
 * never blocks startup; local writes queue until it's back.
 */
export const syncTo = (url: Effect.Effect<string>): Layer.Layer<never, never, EventLog.Registry> => Layer.effectDiscard(
  Layer.build(remote(url)).pipe(
    Effect.andThen(Effect.never),
    Effect.scoped,
    Effect.tapCause(Effect.logWarning),
    Effect.retry(Schedule.spaced("5 seconds")),
    Effect.forkScoped
  )
)

/** Syncs with the server that served the app. */
export const sync = syncTo(
  Effect.sync(() => `${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/sync`)
)

// MARK: Choosing a backend (step 4 of the Swift move)

const backendKey = "whatdo.backend"

/**
 * Which store this device runs: "swift" when the server answers the Swift server's GET /api/v1/hello, "effect" when it
 * answers anything else (the Bun server serves the app there). Signed out or offline, the last answer. So one build
 * runs on either server, and switching the server, or switching it back, switches every device on its next start.
 */
export const backend: Effect.Effect<"swift" | "effect"> = Effect.tryPromise(async () => {
  const response = await fetch("/api/v1/hello", { cache: "no-store", signal: AbortSignal.timeout(3_000) })
  if (response.status === 401 || response.status === 403) return undefined
  const body = response.ok && response.headers.get("content-type")?.includes("json") ? await response.json() : {}
  return body?.protocol === 1 ? "swift" as const : "effect" as const
}).pipe(
  Effect.catchCause(() => Effect.succeed(undefined)),
  Effect.map((answer) => {
    if (answer === undefined) return read(backendKey) === "swift" ? "swift" : "effect"
    try {
      localStorage.setItem(backendKey, answer)
    } catch {
      // Private browsing: ask again next time.
    }
    return answer
  })
)

/**
 * The entries of the journal this device kept before the Swift store, in the shape it stores them, for it to copy in
 * once. Entries the app couldn't read are left out, as the app always left them out of the book.
 */
const legacyEntries: Effect.Effect<ReadonlyArray<SwiftStore.Entry>> = Effect.gen(function*() {
  const entries = yield* (yield* EventJournal.makeIndexedDb({ database: currentDatabase() })).entries
  const decoded: Array<SwiftStore.Entry> = []
  for (const entry of entries) {
    const recorded = yield* decodeEntry(entry)
    if (recorded !== undefined) decoded.push({ id: entry.idString, at: entry.createdAtMillis, event: recorded.event })
  }
  return decoded
}).pipe(
  Effect.scoped,
  Effect.tapCause(Effect.logWarning),
  Effect.catchCause(() => Effect.succeed([]))
)

/** The Swift store in IndexedDB, syncing with the server that served the app. Made on use: it needs a browser. */
const swiftBrowser = () =>
  SwiftStore.layer({
    disk: SwiftStore.indexedDbDisk(),
    url: `${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/api/v1/sync`,
    legacy: legacyEntries
  })

/** The app's TaskStore, on whichever backend `backend` picks. */
export const app: Layer.Layer<TaskStore> = Layer.unwrap(
  Effect.map(backend, (which) =>
    which === "swift" ? swiftBrowser() : sync.pipe(Layer.provideMerge(TaskStore.layer), Layer.provide(browser)))
)

/** True when signed out, so sync has stopped. On the Effect backend, first joins the account's key (adoptAccountKey). */
export const signedOut: Effect.Effect<boolean> = Effect.flatMap(backend, (which) =>
  which === "effect"
    ? adoptAccountKey
    : Effect.tryPromise(() => fetch("/api/v1/hello", { cache: "no-store" })).pipe(
      Effect.map((response) => response.status === 401),
      Effect.catchCause(() => Effect.succeed(false))
    ))
