import { BunHttpServer, BunRuntime } from "@effect/platform-bun"
import { SqliteClient } from "@effect/sql-sqlite-bun"
import { Config, Effect, Layer } from "effect"
import * as EventLogServerEncrypted from "effect/eventlog/EventLogServerEncrypted"
import * as SqlEventLogServerEncrypted from "effect/eventlog/SqlEventLogServerEncrypted"
import { HttpRouter, HttpServerRequest, HttpServerResponse, HttpStaticServer } from "effect/http"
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

// WhatFeature has no CORS, so the app asks us and we forward with the (public, read-only) evaluation token.
const Flags = HttpRouter.add(
  "POST",
  "/flags",
  Effect.fn(function*(request: HttpServerRequest.HttpServerRequest) {
    const url = yield* Config.String("WHATFEATURE_URL").pipe(Config.withDefault("https://whatfeature.fly.dev"))
    const token = yield* Config.String("WHATFEATURE_EVAL_TOKEN").pipe(Config.withDefault(""))
    const body = yield* request.text
    // Only status and body: fetch already decoded the body, so passing upstream headers (content-encoding) breaks it.
    const { status, text } = yield* Effect.promise(() =>
      fetch(`${url}/ofrep/v1/evaluate/flags`, {
        method: "POST",
        headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
        body
      }).then(async (r) => ({ status: r.status, text: await r.text() }), () => ({ status: 502, text: "" }))
    )
    return HttpServerResponse.text(text, { status, contentType: "application/json" })
  }, Effect.orDie)
)

const App = Layer.mergeAll(
  Sync,
  Flags,
  Mcp,
  HttpStaticServer.layer({ root: "dist", spa: true })
)

HttpRouter.serve(App).pipe(
  Layer.provide(BunHttpServer.layerConfig({ port: Config.Port("PORT").pipe(Config.withDefault(3000)) })),
  Layer.launch,
  BunRuntime.runMain
)
