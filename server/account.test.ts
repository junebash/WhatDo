import { Layer } from "effect"
import { HttpRouter } from "effect/http"
import { afterAll, expect, it } from "vitest"
import { Account, syncKeyRoute } from "./account.ts"

const server = HttpRouter.toWebHandler(
  syncKeyRoute.pipe(Layer.provide(Layer.succeed(Account, Account.of({ user: "junebash", key: "the-key" })))),
  { disableLogger: true }
)
afterAll(() => server.dispose())

const syncKey = (headers: Record<string, string>) =>
  server.handler(new Request("http://localhost/sync-key", { headers }))

it("hands the account's key only to the account's login", async () => {
  const signedIn = await syncKey({ "x-forwarded-user": "junebash" })
  expect(signedIn.status).toBe(200)
  expect(await signedIn.text()).toBe("the-key")
  expect(signedIn.headers.get("cache-control")).toBe("no-store")

  expect((await syncKey({ "x-forwarded-user": "someone-else" })).status).toBe(403)
  expect((await syncKey({ "x-forwarded-user": "JuneBash" })).status).toBe(403)
  expect((await syncKey({})).status).toBe(403)
})
