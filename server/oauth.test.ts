import { SqliteClient } from "@effect/sql-sqlite-node"
import { createHash } from "node:crypto"
import { Effect, Layer } from "effect"
import { HttpRouter, HttpServerResponse } from "effect/http"
import { afterAll, expect, it } from "vitest"
import * as OAuth from "./oauth.ts"

// Each server has its own in-memory database.
const serve = (secret: string) =>
  HttpRouter.toWebHandler(
    Layer.unwrap(Effect.map(OAuth.make(secret, "junebash"), (oauth) =>
      Layer.merge(
        oauth.routes,
        HttpRouter.add("POST", "/mcp", HttpServerResponse.text("ok")).pipe(Layer.provide(oauth.requireToken))
      ))).pipe(Layer.provide(SqliteClient.layer({ filename: ":memory:" })), Layer.orDie),
    { disableLogger: true }
  )
const servers = [serve("sync-key"), serve("another-sync-key")]
afterAll(() => Promise.all(servers.map((s) => s.dispose())))

const call = (path: string, init?: RequestInit, server = servers[0]!) =>
  server.handler(new Request(`http://localhost${path}`, { redirect: "manual", ...init }))
// oauth2-proxy sets X-Forwarded-User from the GitHub session.
const as = (user: string) => ({ "x-forwarded-user": user })
const june = as("junebash")
const post = (path: string, body: Record<string, string>, headers: Record<string, string> = june) =>
  call(path, { method: "POST", body: new URLSearchParams(body), headers })
const mcp = (token: string, server = servers[0]) =>
  call("/mcp", { method: "POST", headers: { authorization: `Bearer ${token}` } }, server).then((r) => r.status)

const redirect = "https://claude.ai/api/mcp/auth_callback"
const verifier = "a-verifier-that-is-long-enough-for-pkce-0123456789"
const register = (redirect_uris: Array<string>) =>
  call("/register", { method: "POST", body: JSON.stringify({ redirect_uris, client_name: "Claude" }) })
const authorization = (client_id: string) => ({
  response_type: "code",
  client_id,
  redirect_uri: redirect,
  code_challenge: createHash("sha256").update(verifier).digest("base64url"),
  code_challenge_method: "S256",
  state: "xyz"
})
const approve = async (client_id: string) => {
  const approved = await post("/authorize", authorization(client_id))
  expect(approved.status).toBe(302)
  return new URL(approved.headers.get("location")!)
}
const exchange = (client_id: string, code: string) =>
  post("/token", { grant_type: "authorization_code", code, client_id, redirect_uri: redirect, code_verifier: verifier })
const refresh = (client_id: string, refresh_token: string) =>
  post("/token", { grant_type: "refresh_token", refresh_token, client_id })

/** Registers, approves and exchanges the code, as claude.ai does when you add the connector. */
const connect = async () => {
  const { client_id } = await (await register([redirect])).json()
  const code = (await approve(client_id)).searchParams.get("code")!
  return { client_id, code, tokens: await (await exchange(client_id, code)).json() }
}

it("grants a token only for the signed-in account, client, redirect and PKCE verifier", async () => {
  const unauthorized = await call("/mcp", { method: "POST" })
  expect(unauthorized.status).toBe(401)
  expect(unauthorized.headers.get("www-authenticate")).toContain(
    `resource_metadata="http://localhost/.well-known/oauth-protected-resource/mcp"`
  )

  expect((await register(["http://evil.example/cb"])).status).toBe(400)
  const { client_id } = await (await register([redirect])).json()
  const request = authorization(client_id)

  const page = (headers: Record<string, string>) => call(`/authorize?${new URLSearchParams(request)}`, { headers })
  const shown = await page(june)
  expect(shown.status).toBe(200)
  expect(shown.headers.get("content-security-policy")).toBe("frame-ancestors 'none'")
  expect((await page({})).status).toBe(403)
  expect((await post("/authorize", { ...request, redirect_uri: "https://evil.example/cb" })).status).toBe(400)
  expect((await post("/authorize", request, {})).status).toBe(403)
  expect((await post("/authorize", request, as("someone-else"))).status).toBe(403)

  const location = await approve(client_id)
  expect(location.origin + location.pathname).toBe(redirect)
  expect(location.searchParams.get("state")).toBe("xyz")
  const code = location.searchParams.get("code")!

  const token = { grant_type: "authorization_code", code, client_id, redirect_uri: redirect, code_verifier: verifier }
  expect((await post("/token", { ...token, code_verifier: "wrong-verifier" })).status).toBe(400)
  expect((await post("/token", { ...token, client_id: "someone-else" })).status).toBe(400)
  // Failed attempts don't use up the code.
  const granted = await (await post("/token", token)).json()

  expect(await mcp(granted.access_token)).toBe(200)
  expect(await mcp(granted.access_token.slice(0, -2) + "xx")).toBe(401)
  expect(await mcp(granted.refresh_token)).toBe(401)
  expect(await mcp(granted.access_token, servers[1])).toBe(401)
})

it("rotates refresh tokens and ends the grant when an old one is replayed", async () => {
  const { client_id, tokens: first } = await connect()
  const second = await (await refresh(client_id, first.refresh_token)).json()
  expect(second.refresh_token).not.toBe(first.refresh_token)
  const third = await (await refresh(client_id, second.refresh_token)).json()
  expect(await mcp(third.access_token)).toBe(200)

  // Replaying a superseded refresh token (as someone who copied it would) cuts off the current holder too.
  expect((await refresh(client_id, first.refresh_token)).status).toBe(400)
  expect(await mcp(third.access_token)).toBe(401)
  expect((await refresh(client_id, third.refresh_token)).status).toBe(400)
})

it("redeems a code once, and revokes its tokens if it comes back", async () => {
  const { client_id, code, tokens } = await connect()
  expect(await mcp(tokens.access_token)).toBe(200)
  expect((await exchange(client_id, code)).status).toBe(400)
  expect(await mcp(tokens.access_token)).toBe(401)
  expect((await refresh(client_id, tokens.refresh_token)).status).toBe(400)
})

it("lists connected apps to the account and disconnects them at once", async () => {
  const kept = await connect()
  const dropped = await connect()
  const list = async () => (await call("/connected-apps", { headers: june })).json()
  const before: Array<{ id: string; name: string; host: string }> = await list()
  expect(before.every((app) => app.name === "Claude" && app.host === "claude.ai")).toBe(true)
  expect((await call("/connected-apps", { headers: as("someone-else") })).status).toBe(403)

  // The newest grant is the one just connected.
  const id = before.at(-1)!.id
  expect((await call(`/connected-apps/${id}`, { method: "DELETE" })).status).toBe(403)
  expect(await mcp(dropped.tokens.access_token)).toBe(200)
  expect((await call(`/connected-apps/${id}`, { method: "DELETE", headers: june })).status).toBe(204)
  expect(await mcp(dropped.tokens.access_token)).toBe(401)
  expect((await refresh(dropped.client_id, dropped.tokens.refresh_token)).status).toBe(400)
  expect((await list()).map((app: { id: string }) => app.id)).toEqual(before.slice(0, -1).map((app) => app.id))
  expect(await mcp(kept.tokens.access_token)).toBe(200)
})

it("revokes a grant through /revoke (RFC 7009)", async () => {
  const { tokens } = await connect()
  expect((await post("/revoke", { token: "garbage" }, {})).status).toBe(200)
  expect(await mcp(tokens.access_token)).toBe(200)
  expect((await post("/revoke", { token: tokens.refresh_token }, {})).status).toBe(200)
  expect(await mcp(tokens.access_token)).toBe(401)
})

it("lets a native app redirect to its reverse-domain scheme, and no other kind", async () => {
  const native = "com.junebash.whatdo:/oauth"
  for (const uri of ["javascript:alert(1)", "whatdo:/oauth", "http://evil.example/cb"]) {
    expect((await register([uri])).status).toBe(400)
  }
  const registered = await call("/register", {
    method: "POST",
    body: JSON.stringify({ redirect_uris: [native], client_name: "WhatDo for Mac" })
  })
  expect(registered.status).toBe(201)
  const { client_id } = await registered.json()
  const request = { ...authorization(client_id), redirect_uri: native }
  expect(await (await call(`/authorize?${new URLSearchParams(request)}`, { headers: june })).text())
    .toContain("<b>com.junebash.whatdo</b>")
  const approved = await post("/authorize", request)
  const location = approved.headers.get("location")!
  expect(location.startsWith(`${native}?`)).toBe(true)
  const code = new URL(location).searchParams.get("code")!
  const token = { grant_type: "authorization_code", code, client_id, redirect_uri: native, code_verifier: verifier }
  expect((await post("/token", token)).status).toBe(200)
  const apps: Array<{ name: string; host: string }> = await (await call("/connected-apps", { headers: june })).json()
  expect(apps.find((app) => app.name === "WhatDo for Mac")?.host).toBe("com.junebash.whatdo")
})
