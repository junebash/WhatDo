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

/** IndexedDB journal + identity kept in localStorage. */
export const browser = Layer.mergeAll(
  // Not "whatdo": the previous app used that name on the same origin, with an incompatible schema.
  EventJournal.layerIndexedDb({ database: read(databaseKey) ?? "whatdo-journal" }).pipe(Layer.orDie),
  persistedIdentity
)

/** This device's sync key. Paste it on another device to share the same tasks. */
export const syncKey = () => read(identityKey) ?? ""

/**
 * Switches this device to another device's sync key and reloads.
 *
 * The journal remembers how far it has read each server, not which identity it read as, so the
 * new key gets its own database. Tasks under the old key stay in the old database untouched.
 */
export const joinSyncKey = (key: string): boolean => {
  try {
    const identity = EventLog.decodeIdentityString(key.trim())
    localStorage.setItem(identityKey, EventLog.encodeIdentityString(identity))
    localStorage.setItem(databaseKey, `whatdo-${identity.publicKey}`)
  } catch {
    return false
  }
  location.reload()
  return true
}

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
