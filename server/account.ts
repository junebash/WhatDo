import { Context, Effect, Layer } from "effect"
import * as EventLog from "effect/eventlog/EventLog"
import * as EventLogEncryption from "effect/eventlog/EventLogEncryption"
import { HttpRouter, HttpServerRequest, HttpServerResponse } from "effect/http"
import * as SqlClient from "effect/sql/SqlClient"

/**
 * The one account: a GitHub login and the sync key every device signed in as it shares.
 * The server creates the key once and keeps it in SQLite, so nobody copies keys between devices.
 */
export class Account extends Context.Service<Account, {
  readonly user: string
  readonly key: string
}>()("whatdo/server/Account") {
  static readonly layer = (user: string) =>
    Layer.effect(
      Account,
      Effect.gen(function*() {
        const sql = yield* SqlClient.SqlClient
        yield* sql`CREATE TABLE IF NOT EXISTS whatdo_account (user TEXT PRIMARY KEY, sync_key TEXT NOT NULL)`
        const created = EventLog.encodeIdentityString(yield* EventLog.makeIdentity)
        // Keeps the existing key; a later start must never replace it.
        yield* sql`INSERT INTO whatdo_account (user, sync_key) VALUES (${user}, ${created}) ON CONFLICT (user) DO NOTHING`
        const [row] = yield* sql<{ sync_key: string }>`SELECT sync_key FROM whatdo_account WHERE user = ${user}`
        return Account.of({ user, key: row!.sync_key })
      }).pipe(Effect.provide(EventLogEncryption.layerSubtle), Effect.orDie)
    )
}

/**
 * GET /sync-key hands the account's key to its signed-in user; the app switches to it on launch.
 * Trusts X-Forwarded-User, so it's only safe behind oauth2-proxy, which strips the incoming header
 * and sets it from the session (deploy/oauth2-proxy.yaml).
 */
export const syncKeyRoute = HttpRouter.use((router) =>
  Effect.gen(function*() {
    const account = yield* Account
    yield* router.add("GET", "/sync-key", (request: HttpServerRequest.HttpServerRequest) =>
      Effect.succeed(
        request.headers["x-forwarded-user"] === account.user
          ? HttpServerResponse.text(account.key, { headers: { "cache-control": "no-store" } })
          : HttpServerResponse.empty({ status: 403 })
      ))
  })
)
