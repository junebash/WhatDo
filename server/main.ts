import { BunHttpServer, BunRuntime } from "@effect/platform-bun"
import { SqliteClient } from "@effect/sql-sqlite-bun"
import { Config, Layer } from "effect"
import * as EventLogServerEncrypted from "effect/eventlog/EventLogServerEncrypted"
import * as SqlEventLogServerEncrypted from "effect/eventlog/SqlEventLogServerEncrypted"
import { HttpRouter, HttpStaticServer } from "effect/http"
import { RpcSerialization, RpcServer } from "effect/rpc"
import { Mcp } from "./mcp.ts"

// The server only relays and stores encrypted entries; it can't read tasks.
// One process, one SQLite file: serves the built PWA and the sync socket at /sync.
const Sync = EventLogServerEncrypted.layer.pipe(
  Layer.provide(RpcServer.layerProtocolWebsocket({ path: "/sync" })),
  Layer.provide(SqlEventLogServerEncrypted.layerStorageSubtle()),
  Layer.provide(SqliteClient.layerConfig({ filename: Config.String("DB").pipe(Config.withDefault("whatdo.db")) })),
  Layer.provide(RpcSerialization.layerSchemaBinary())
)

const App = Layer.mergeAll(
  Sync,
  Mcp,
  HttpStaticServer.layer({ root: "dist", spa: true })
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
