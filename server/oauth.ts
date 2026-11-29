import { createHash, createHmac, randomUUID, timingSafeEqual } from "node:crypto"
import { Effect, Layer, Schema } from "effect"
import { HttpRouter, HttpServerRequest, HttpServerResponse } from "effect/http"
import * as SqlClient from "effect/sql/SqlClient"

// A single-user OAuth 2.1 authorization server for /mcp, the flow MCP clients such as claude.ai
// connectors speak: discovery metadata, dynamic client registration, PKCE, refresh tokens, revocation (RFC 7009).
// Approval needs the account's GitHub sign-in: /authorize sits behind oauth2-proxy, which sets X-Forwarded-User.
// Its session cookie is SameSite=Lax, so another site can't submit the Allow form on the user's behalf.
//
// Each approval is a grant row in SQLite; client ids, codes and tokens are HMAC-signed claims that name it.
// Deleting the row (Disconnect, /revoke) cuts the client off at once, access tokens included.
// Refresh tokens rotate: each grant accepts only its latest one, and replaying an older one (or a used code)
// deletes the grant, per the OAuth security BCP (RFC 9700), since only a copied token gets replayed.

const minutes = 60_000
const days = 24 * 60 * minutes

const sha256 = (s: string) => createHash("sha256").update(s).digest()

/** The URL this server is reached at. Behind a proxy that doesn't set x-forwarded-proto, assumes https. */
const origin = (request: HttpServerRequest.HttpServerRequest) => {
  const host = request.headers.host ?? "localhost"
  const local = /^(localhost|127\.0\.0\.1|\[::1\])(:|$)/.test(host)
  return `${request.headers["x-forwarded-proto"] ?? (local ? "http" : "https")}://${host}`
}

const json = (body: unknown, status = 200) =>
  HttpServerResponse.text(JSON.stringify(body), {
    status,
    contentType: "application/json",
    headers: { "cache-control": "no-store" }
  })

const form = (request: HttpServerRequest.HttpServerRequest) =>
  Effect.map(request.text, (body) => new URLSearchParams(body))

const query = (request: HttpServerRequest.HttpServerRequest) => new URL(request.url, "http://x").searchParams

const esc = (s: string) => s.replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`)

// Loopback http is allowed for local clients such as Claude Code, and a reverse-domain private-use scheme
// (RFC 8252 §7.1) for native apps such as the Mac app (com.junebash.whatdo:/oauth). PKCE keeps a code
// intercepted by another app claiming the scheme useless to it.
const isRedirectUri = (uri: string) => {
  try {
    const url = new URL(uri)
    return url.protocol === "https:" || (url.protocol === "http:" && /^(localhost|127\.0\.0\.1|\[::1\])$/.test(url.hostname)) ||
      /^[a-z][a-z0-9-]*(\.[a-z0-9-]+)+:$/.test(url.protocol)
  } catch {
    return false
  }
}

/** Where a redirect goes, as the consent page and Connected apps show it: its host, or a native app's scheme. */
const redirectTarget = (uri: string) => {
  const url = new URL(uri)
  return url.host || url.protocol.slice(0, -1)
}

const Registration = Schema.Struct({
  redirect_uris: Schema.NonEmptyArray(Schema.String),
  client_name: Schema.optional(Schema.String)
})

interface Client {
  readonly kind: "client"
  readonly redirectUris: ReadonlyArray<string>
  readonly name?: string
}

export const make = Effect.fnUntraced(function*(secret: string, user: string) {
  const sql = yield* SqlClient.SqlClient
  // generation: 0 while the code is unredeemed, then the number of the one refresh token that still works.
  yield* sql`CREATE TABLE IF NOT EXISTS whatdo_mcp_grants (
    id TEXT PRIMARY KEY,
    client_name TEXT,
    redirect_host TEXT NOT NULL,
    generation INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    used_at INTEGER NOT NULL
  )`

  const key = createHmac("sha256", secret).update(`whatdo-oauth:${user}`).digest()
  const mac = (body: string) => createHmac("sha256", key).update(body).digest("base64url")

  const sign = (claims: object) => {
    const body = Buffer.from(JSON.stringify(claims)).toString("base64url")
    return `${body}.${mac(body)}`
  }

  const verify = (token: string | null | undefined, kind: string): Record<string, any> | undefined => {
    const [body, sig, extra] = (token ?? "").split(".")
    if (!body || !sig || extra !== undefined) return undefined
    const expected = Buffer.from(mac(body))
    if (sig.length !== expected.length || !timingSafeEqual(Buffer.from(sig), expected)) return undefined
    const claims = JSON.parse(Buffer.from(body, "base64url").toString())
    return claims.kind === kind && (claims.exp === undefined || claims.exp > Date.now()) ? claims : undefined
  }

  const signedIn = (request: HttpServerRequest.HttpServerRequest) => request.headers["x-forwarded-user"] === user

  /**
   * Moves a grant from one generation to the next and issues the tokens for it. When the grant isn't at that
   * generation, the code or refresh token was already used, so the grant is deleted.
   */
  const advance = (grant: string, generation: number, clientId: string) =>
    Effect.gen(function*() {
      const now = Date.now()
      const rows = yield* sql`UPDATE whatdo_mcp_grants SET generation = ${generation + 1}, used_at = ${now}
        WHERE id = ${grant} AND generation = ${generation} RETURNING id`
      if (rows.length === 0) {
        yield* sql`DELETE FROM whatdo_mcp_grants WHERE id = ${grant}`
        return json({ error: "invalid_grant" }, 400)
      }
      return json({
        access_token: sign({ kind: "access", grant, exp: now + 60 * minutes }),
        token_type: "Bearer",
        expires_in: 3600,
        refresh_token: sign({ kind: "refresh", grant, generation: generation + 1, client: clientId, exp: now + 90 * days })
      })
    })

  const grantExists = (grant: unknown) =>
    typeof grant === "string"
      ? Effect.map(sql`SELECT 1 FROM whatdo_mcp_grants WHERE id = ${grant}`, (rows) => rows.length > 0)
      : Effect.succeed(false)

  // The authorization request, checked the same way on GET (show the page) and POST (approve).
  const authorizationRequest = (params: URLSearchParams) => {
    const clientId = params.get("client_id") ?? ""
    const client = verify(clientId, "client") as Client | undefined
    const redirectUri = params.get("redirect_uri") ?? ""
    const challenge = params.get("code_challenge") ?? ""
    if (!client || !client.redirectUris.includes(redirectUri)) return undefined
    if (params.get("response_type") !== "code" || params.get("code_challenge_method") !== "S256" || !challenge) {
      return undefined
    }
    return { client, clientId, redirectUri, challenge, state: params.get("state") }
  }

  const page = (params: URLSearchParams, client: Client, redirectUri: string) => {
    const fields = ["response_type", "client_id", "redirect_uri", "code_challenge", "code_challenge_method", "state"]
      .map((name) => [name, params.get(name)] as const)
      .filter(([, value]) => value !== null)
      .map(([name, value]) => `<input type="hidden" name="${name}" value="${esc(value!)}">`)
      .join("")
    return HttpServerResponse.text(`<!doctype html>
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Connect to WhatDo</title>
<form method="post" style="font:16px system-ui;max-width:22rem;margin:15vh auto;padding:0 1rem;display:grid;gap:.75rem">
<h1 style="font-size:1.25rem;margin:0">Connect to WhatDo</h1>
<p style="margin:0"><b>${esc(client.name ?? "An app")}</b> at <b>${esc(redirectTarget(redirectUri))}</b> wants to read and change your tasks.</p>
${fields}<button autofocus style="font:inherit;padding:.5rem">Allow</button></form>`, {
      contentType: "text/html",
      // No framing, so another page can't overlay it and trick a click on Allow.
      headers: { "content-security-policy": "frame-ancestors 'none'", "x-frame-options": "DENY" }
    })
  }

  const badRequest = HttpServerResponse.text("Invalid authorization request", { status: 400 })
  const forbidden = HttpServerResponse.text(`Sign in to WhatDo as ${user} first`, { status: 403 })

  const routes = Layer.mergeAll(
    HttpRouter.add("GET", "/.well-known/oauth-protected-resource", (request) =>
      Effect.succeed(json({ resource: `${origin(request)}/mcp`, authorization_servers: [origin(request)] }))),
    HttpRouter.add("GET", "/.well-known/oauth-protected-resource/mcp", (request) =>
      Effect.succeed(json({ resource: `${origin(request)}/mcp`, authorization_servers: [origin(request)] }))),
    HttpRouter.add("GET", "/.well-known/oauth-authorization-server", (request) => {
      const base = origin(request)
      return Effect.succeed(json({
        issuer: base,
        authorization_endpoint: `${base}/authorize`,
        token_endpoint: `${base}/token`,
        registration_endpoint: `${base}/register`,
        revocation_endpoint: `${base}/revoke`,
        response_types_supported: ["code"],
        grant_types_supported: ["authorization_code", "refresh_token"],
        code_challenge_methods_supported: ["S256"],
        token_endpoint_auth_methods_supported: ["none"],
        revocation_endpoint_auth_methods_supported: ["none"]
      }))
    }),
    HttpRouter.add("POST", "/register", (request) =>
      request.json.pipe(
        Effect.flatMap(Schema.decodeUnknownEffect(Registration)),
        Effect.map(({ redirect_uris, client_name }) => {
          if (!redirect_uris.every(isRedirectUri)) return json({ error: "invalid_redirect_uri" }, 400)
          const client: Client = { kind: "client", redirectUris: redirect_uris, ...(client_name ? { name: client_name.slice(0, 100) } : {}) }
          return json({
            client_id: sign(client),
            client_name,
            redirect_uris,
            grant_types: ["authorization_code", "refresh_token"],
            response_types: ["code"],
            token_endpoint_auth_method: "none"
          }, 201)
        }),
        Effect.catch(() => Effect.succeed(json({ error: "invalid_client_metadata" }, 400)))
      )),
    HttpRouter.add("GET", "/authorize", (request) => {
      const params = query(request)
      const auth = authorizationRequest(params)
      if (!auth) return Effect.succeed(badRequest)
      return Effect.succeed(signedIn(request) ? page(params, auth.client, auth.redirectUri) : forbidden)
    }),
    HttpRouter.add("POST", "/authorize", Effect.fn(function*(request: HttpServerRequest.HttpServerRequest) {
      const params = yield* form(request)
      const auth = authorizationRequest(params)
      if (!auth) return badRequest
      if (!signedIn(request)) return forbidden
      const grant = randomUUID()
      const now = Date.now()
      // Drops grants nobody has refreshed in 90 days (their refresh tokens have expired) and codes never redeemed.
      yield* sql`DELETE FROM whatdo_mcp_grants WHERE used_at < ${now - 90 * days} OR (generation = 0 AND created_at < ${now - 5 * minutes})`
      yield* sql`INSERT INTO whatdo_mcp_grants (id, client_name, redirect_host, generation, created_at, used_at)
        VALUES (${grant}, ${auth.client.name ?? null}, ${redirectTarget(auth.redirectUri)}, 0, ${now}, ${now})`
      const location = new URL(auth.redirectUri)
      location.searchParams.set("code", sign({
        kind: "code",
        grant,
        client: auth.clientId,
        redirectUri: auth.redirectUri,
        challenge: auth.challenge,
        exp: now + 5 * minutes
      }))
      if (auth.state !== null) location.searchParams.set("state", auth.state)
      location.searchParams.set("iss", origin(request))
      return HttpServerResponse.redirect(location)
    }, Effect.orDie)),
    HttpRouter.add("POST", "/token", Effect.fn(function*(request: HttpServerRequest.HttpServerRequest) {
      const params = yield* form(request)
      const clientId = params.get("client_id")
      switch (params.get("grant_type")) {
        case "authorization_code": {
          const code = verify(params.get("code"), "code")
          const verifier = params.get("code_verifier") ?? ""
          const ok = code !== undefined && code.client === clientId && code.redirectUri === params.get("redirect_uri") &&
            sha256(verifier).toString("base64url") === code.challenge
          return ok ? yield* advance(code.grant, 0, code.client) : json({ error: "invalid_grant" }, 400)
        }
        case "refresh_token": {
          const refresh = verify(params.get("refresh_token"), "refresh")
          const ok = refresh !== undefined && (clientId === null || refresh.client === clientId)
          return ok ? yield* advance(refresh.grant, refresh.generation, refresh.client) : json({ error: "invalid_grant" }, 400)
        }
        default:
          return json({ error: "unsupported_grant_type" }, 400)
      }
    }, Effect.orDie)),
    // RFC 7009: revoking either token ends the whole grant. Always 200, so it reveals nothing about the token.
    HttpRouter.add("POST", "/revoke", Effect.fn(function*(request: HttpServerRequest.HttpServerRequest) {
      const token = (yield* form(request)).get("token")
      const claims = verify(token, "refresh") ?? verify(token, "access")
      if (claims) yield* sql`DELETE FROM whatdo_mcp_grants WHERE id = ${claims.grant}`
      return HttpServerResponse.empty({ status: 200 })
    }, Effect.orDie)),
    // The app's Connected apps list, for the signed-in account (behind oauth2-proxy like /sync-key).
    HttpRouter.add("GET", "/connected-apps", Effect.fn(function*(request: HttpServerRequest.HttpServerRequest) {
      if (!signedIn(request)) return HttpServerResponse.empty({ status: 403 })
      const rows = yield* sql<{ id: string; client_name: string | null; redirect_host: string; created_at: number }>`
        SELECT id, client_name, redirect_host, created_at FROM whatdo_mcp_grants
        WHERE generation > 0 AND used_at >= ${Date.now() - 90 * days} ORDER BY created_at`
      return json(rows.map((row) => ({
        id: row.id,
        name: row.client_name,
        host: row.redirect_host,
        connectedAt: row.created_at
      })))
    }, Effect.orDie)),
    HttpRouter.add("DELETE", "/connected-apps/:id", Effect.fn(function*(request: HttpServerRequest.HttpServerRequest) {
      if (!signedIn(request)) return HttpServerResponse.empty({ status: 403 })
      const { id } = yield* HttpRouter.params
      yield* sql`DELETE FROM whatdo_mcp_grants WHERE id = ${id ?? ""}`
      return HttpServerResponse.empty({ status: 204 })
    }, Effect.orDie))
  )

  /** Route middleware: lets requests with a valid access token through, and points everyone else at the metadata. */
  const requireToken = HttpRouter.middleware((app) =>
    Effect.gen(function*() {
      const request = yield* HttpServerRequest.HttpServerRequest
      const token = /^Bearer (.+)$/i.exec(request.headers.authorization ?? "")?.[1]
      if (yield* grantExists(verify(token, "access")?.grant).pipe(Effect.orDie)) return yield* app
      return json({ error: "invalid_token" }, 401).pipe(HttpServerResponse.setHeader(
        "www-authenticate",
        `Bearer resource_metadata="${origin(request)}/.well-known/oauth-protected-resource/mcp"`
      ))
    })
  ).layer

  return { routes, requireToken }
})
