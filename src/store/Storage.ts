import { Effect, Layer } from "effect"
import * as SwiftStore from "./SwiftStore.ts"
import type { TaskStore } from "./TaskStore.ts"

/** The app's TaskStore: the Swift store in IndexedDB, syncing with the server that served the app. Made on use: it
 * needs a browser. */
export const app: Layer.Layer<TaskStore> = Layer.suspend(() =>
  SwiftStore.layer({
    disk: SwiftStore.indexedDbDisk(),
    url: `${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/api/v1/sync`
  })
)

/** True when signed out, so sync has stopped. */
export const signedOut: Effect.Effect<boolean> = Effect.tryPromise(() =>
  fetch("/api/v1/hello", { cache: "no-store" })
).pipe(
  Effect.map((response) => response.status === 401),
  Effect.catchCause(() => Effect.succeed(false))
)
