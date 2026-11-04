import { createHash } from "node:crypto"
import { Layer } from "effect"
import { HttpRouter, HttpServerResponse } from "effect/http"
import { afterAll, expect, it } from "vitest"
import * as OAuth from "./oauth.ts"

const serve = (password: string) => {
  const oauth = OAuth.make("sync-key", password)
  const mcp = HttpRouter.add("POST", "/mcp", HttpServerResponse.text("ok")).pipe(Layer.provide(oauth.requireToken))
  return HttpRouter.toWebHandler(Layer.merge(oauth.routes, mcp), { disableLogger: true })
}
const servers = [serve("correct horse battery"), serve("another password")]
afterAll(() => Promise.all(servers.map((s) => s.dispose())))

const call = (path: string, init?: RequestInit, server = servers[0]!) =>
  server.handler(new Request(`http://localhost${path}`, { redirect: "manual", ...init }))
const post = (path: string, body: Record<string, string>) =>
  call(path, { method: "POST", body: new URLSearchParams(body) })
const mcp = (token: string, server = servers[0]) =>
  call("/mcp", { method: "POST", headers: { authorization: `Bearer ${token}` } }, server).then((r) => r.status)

it("grants a token only for the right password, client, redirect and PKCE verifier", async () => {
  const unauthorized = await call("/mcp", { method: "POST" })
  expect(unauthorized.status).toBe(401)
  expect(unauthorized.headers.get("www-authenticate")).toContain(
    `resource_metadata="http://localhost/.well-known/oauth-protected-resource/mcp"`
  )

  const register = (redirect_uris: Array<string>) =>
    call("/register", { method: "POST", body: JSON.stringify({ redirect_uris, client_name: "Claude" }) })
  expect((await register(["http://evil.example/cb"])).status).toBe(400)
  const redirect = "https://claude.ai/api/mcp/auth_callback"
  const { client_id } = await (await register([redirect])).json()

  const verifier = "a-verifier-that-is-long-enough-for-pkce-0123456789"
  const request = {
    response_type: "code",
    client_id,
    redirect_uri: redirect,
    code_challenge: createHash("sha256").update(verifier).digest("base64url"),
    code_challenge_method: "S256",
    state: "xyz"
  }
  expect((await call(`/authorize?${new URLSearchParams(request)}`)).status).toBe(200)
  expect((await post("/authorize", { ...request, redirect_uri: "https://evil.example/cb", password: "correct horse battery" })).status).toBe(400)
  expect((await post("/authorize", { ...request, password: "wrong" })).status).toBe(401)

  const approved = await post("/authorize", { ...request, password: "correct horse battery" })
  expect(approved.status).toBe(302)
  const location = new URL(approved.headers.get("location")!)
  expect(location.origin + location.pathname).toBe(redirect)
  expect(location.searchParams.get("state")).toBe("xyz")
  const code = location.searchParams.get("code")!

  const exchange = { grant_type: "authorization_code", code, client_id, redirect_uri: redirect, code_verifier: verifier }
  expect((await post("/token", { ...exchange, code_verifier: "wrong-verifier" })).status).toBe(400)
  expect((await post("/token", { ...exchange, client_id: "someone-else" })).status).toBe(400)
  const granted = await (await post("/token", exchange)).json()

  expect(await mcp(granted.access_token)).toBe(200)
  expect(await mcp(granted.access_token.slice(0, -2) + "xx")).toBe(401)
  expect(await mcp(granted.refresh_token)).toBe(401)
  // A server with a different password (i.e. after changing it) rejects everything issued before.
  expect(await mcp(granted.access_token, servers[1])).toBe(401)

  const refreshed = await (await post("/token", { grant_type: "refresh_token", refresh_token: granted.refresh_token, client_id })).json()
  expect(await mcp(refreshed.access_token)).toBe(200)
})
