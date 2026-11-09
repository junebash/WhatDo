import { Effect, Layer, Schedule } from "effect"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import * as EventLogEncryption from "effect/eventlog/EventLogEncryption"
import * as EventLogRemote from "effect/eventlog/EventLogRemote"
import { RpcClient, RpcSerialization } from "effect/rpc"
import * as Socket from "effect/socket/Socket"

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
