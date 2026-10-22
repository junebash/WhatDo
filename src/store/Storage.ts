import { Effect, Layer } from "effect"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import * as EventLogEncryption from "effect/eventlog/EventLogEncryption"

const identityKey = "whatdo.identity"

// The identity only matters once sync exists, but it must stay stable from the first write so this device's history can be claimed later.
const persistedIdentity = Layer.effect(
  EventLog.Identity,
  Effect.gen(function*() {
    const stored = yield* Effect.try(() => localStorage.getItem(identityKey)).pipe(Effect.orElseSucceed(() => null))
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
  EventJournal.layerIndexedDb({ database: "whatdo" }).pipe(Layer.orDie),
  persistedIdentity
)

export const ephemeralIdentity = Layer.effect(EventLog.Identity, EventLog.makeIdentity).pipe(
  Layer.provide(EventLogEncryption.layerSubtle)
)

/** Fresh, throwaway storage. Each build starts empty. */
export const memory = Layer.merge(EventJournal.layerMemory, ephemeralIdentity)
