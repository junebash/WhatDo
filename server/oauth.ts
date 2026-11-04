import { createHash, createHmac, timingSafeEqual } from "node:crypto"
import { Effect, Layer, Schema } from "effect"
import { HttpRouter, HttpServerRequest, HttpServerResponse } from "effect/http"

// A single-user OAuth 2.1 authorization server for /mcp, the flow MCP clients such as claude.ai
// connectors speak: discovery metadata, dynamic client registration, PKCE, refresh tokens.
// It's stateless: client ids, codes and tokens are HMAC-signed claims, so there's nothing to store.
// ponytail: no revocation list; changing WHATDO_MCP_PASSWORD revokes every client and token at once.
// ponytail: a code can be redeemed more than once in its 5 minutes; PKCE makes a stolen code useless alone.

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

// Loopback http is allowed for local clients such as Claude Code.
const isRedirectUri = (uri: string) => {
  try {
    const url = new URL(uri)
    return url.protocol === "https:" || (url.protocol === "http:" && /^(localhost|127\.0\.0\.1|\[::1\])$/.test(url.hostname))
  } catch {
    return false
  }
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

export const make = (secret: string, password: string) => {
  // Keyed on the password too, so changing it invalidates everything issued before.
  const key = createHmac("sha256", secret).update(`whatdo-oauth:${password}`).digest()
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

  const passwordMatches = (attempt: string) => timingSafeEqual(sha256(attempt), sha256(password))

  const tokens = (clientId: string) =>
    json({
      access_token: sign({ kind: "access", exp: Date.now() + 60 * minutes }),
      token_type: "Bearer",
      expires_in: 3600,
      refresh_token: sign({ kind: "refresh", client: clientId, exp: Date.now() + 90 * days })
    })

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

  const page = (params: URLSearchParams, client: Client, redirectUri: string, error?: string) => {
    const fields = ["response_type", "client_id", "redirect_uri", "code_challenge", "code_challenge_method", "state"]
      .map((name) => [name, params.get(name)] as const)
      .filter(([, value]) => value !== null)
      .map(([name, value]) => `<input type="hidden" name="${name}" value="${esc(value!)}">`)
      .join("")
    return HttpServerResponse.text(`<!doctype html>
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Connect to WhatDo</title>
<form method="post" style="font:16px system-ui;max-width:22rem;margin:15vh auto;padding:0 1rem;display:grid;gap:.75rem">
<h1 style="font-size:1.25rem;margin:0">Connect to WhatDo</h1>
<p style="margin:0"><b>${esc(client.name ?? "An app")}</b> at <b>${esc(new URL(redirectUri).host)}</b> wants to read and change your tasks.</p>
${error ? `<p role="alert" style="color:#b00;margin:0">${esc(error)}</p>` : ""}
<label>Password <input type="password" name="password" required autofocus style="display:block;width:100%;font:inherit;padding:.4rem"></label>
${fields}<button style="font:inherit;padding:.5rem">Allow</button></form>`, { status: error ? 401 : 200, contentType: "text/html" })
  }

  const badRequest = HttpServerResponse.text("Invalid authorization request", { status: 400 })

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
        response_types_supported: ["code"],
        grant_types_supported: ["authorization_code", "refresh_token"],
        code_challenge_methods_supported: ["S256"],
        token_endpoint_auth_methods_supported: ["none"]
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
      return Effect.succeed(auth ? page(params, auth.client, auth.redirectUri) : badRequest)
    }),
    HttpRouter.add("POST", "/authorize", Effect.fn(function*(request: HttpServerRequest.HttpServerRequest) {
      const params = yield* form(request)
      const auth = authorizationRequest(params)
      if (!auth) return badRequest
      if (!passwordMatches(params.get("password") ?? "")) {
        // ponytail: a fixed delay instead of rate limiting; use a long password.
        yield* Effect.sleep("1 second")
        return page(params, auth.client, auth.redirectUri, "Wrong password")
      }
      const location = new URL(auth.redirectUri)
      location.searchParams.set("code", sign({
        kind: "code",
        client: auth.clientId,
        redirectUri: auth.redirectUri,
        challenge: auth.challenge,
        exp: Date.now() + 5 * minutes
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
          return ok ? tokens(code.client) : json({ error: "invalid_grant" }, 400)
        }
        case "refresh_token": {
          const refresh = verify(params.get("refresh_token"), "refresh")
          const ok = refresh !== undefined && (clientId === null || refresh.client === clientId)
          return ok ? tokens(refresh.client) : json({ error: "invalid_grant" }, 400)
        }
        default:
          return json({ error: "unsupported_grant_type" }, 400)
      }
    }, Effect.orDie))
  )

  /** Route middleware: lets requests with a valid access token through, and points everyone else at the metadata. */
  const requireToken = HttpRouter.middleware((app) =>
    Effect.gen(function*() {
      const request = yield* HttpServerRequest.HttpServerRequest
      const token = /^Bearer (.+)$/i.exec(request.headers.authorization ?? "")?.[1]
      if (verify(token, "access")) return yield* app
      return json({ error: "invalid_token" }, 401).pipe(HttpServerResponse.setHeader(
        "www-authenticate",
        `Bearer resource_metadata="${origin(request)}/.well-known/oauth-protected-resource/mcp"`
      ))
    })
  ).layer

  return { routes, requireToken }
}
