import { BunHttpServer, BunRuntime } from "@effect/platform-bun"
import { SqliteClient } from "@effect/sql-sqlite-bun"
import { Config, Effect, Layer, Option } from "effect"
import * as EventLogServerEncrypted from "effect/eventlog/EventLogServerEncrypted"
import * as SqlEventLogServerEncrypted from "effect/eventlog/SqlEventLogServerEncrypted"
import { HttpRouter, HttpStaticServer } from "effect/http"
import { RpcSerialization, RpcServer } from "effect/rpc"
import { Account, syncKeyRoute } from "./account.ts"
import { Mcp } from "./mcp.ts"

// The server only relays and stores encrypted entries; it can't read tasks.
// One process, one SQLite file: serves the built PWA and the sync socket at /sync.
const Sync = EventLogServerEncrypted.layer.pipe(
  Layer.provide(RpcServer.layerProtocolWebsocket({ path: "/sync" })),
  Layer.provide(SqlEventLogServerEncrypted.layerStorageSubtle()),
  Layer.provide(RpcSerialization.layerSchemaBinary())
)

// Off unless WHATDO_ACCOUNT_USER names the GitHub login oauth2-proxy signs in.
const AccountRoutes = Layer.unwrap(Effect.gen(function*() {
  const user = yield* Config.option(Config.String("WHATDO_ACCOUNT_USER"))
  if (Option.isNone(user)) return Layer.empty
  return Layer.merge(syncKeyRoute, Mcp).pipe(Layer.provide(Account.layer(user.value)))
}).pipe(Effect.orDie))

const App = Layer.mergeAll(
  Sync,
  AccountRoutes,
  // Revalidated on every load (cheap for the hashed bundles): a browser keeping index.html by heuristic would load a
  // bundle the deploy removed.
  HttpStaticServer.layer({ root: "dist", spa: true, cacheControl: "no-cache" })
).pipe(
  Layer.provide(SqliteClient.layerConfig({ filename: Config.String("DB").pipe(Config.withDefault("whatdo.db")) }))
)

HttpRouter.serve(App).pipe(
  Layer.provide(
    BunHttpServer.layerConfig({
      hostname: Config.String("HOST").pipe(Config.withDefault("0.0.0.0")),
      port: Config.Port("PORT").pipe(Config.withDefault(3000))
    })
  ),
  Layer.launch,
  BunRuntime.runMain
)
