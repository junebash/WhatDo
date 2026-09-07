import { readFileSync, writeFileSync } from "node:fs";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { createServer } from "node:http";
import { randomBytes } from "node:crypto";

// Run only in a disposable container: this replaces GitHub with a local test server.
const grants = new Map();
const github = createServer(async (req, res) => {
  const path = new URL(req.url, "http://github.test").pathname;
  const token = req.headers.authorization?.split(" ").at(-1);
  res.setHeader("content-type", "application/json");
  if (path === "/token") {
    let body = "";
    for await (const chunk of req) body += chunk;
    const code = new URLSearchParams(body).get("code");
    res.end(JSON.stringify({ access_token: code, token_type: "bearer" }));
  } else if (path === "/user/orgs" || path === "/user/teams") {
    if (!grants.get(token)?.has("read:org")) {
      res.statusCode = 403;
      res.end(JSON.stringify({ message: "read:org scope is required" }));
    } else {
      res.end("[]");
    }
  } else if (path === "/user/emails") {
    if (!grants.get(token)?.has("user:email")) {
      res.statusCode = 403;
      res.end(JSON.stringify({ message: "user:email scope is required" }));
      return;
    }
    res.end(
      JSON.stringify([
        { email: "person@example.com", primary: true, verified: true },
      ]),
    );
  } else if (path === "/user") {
    res.end(
      JSON.stringify({ login: req.headers.authorization?.split(" ").at(-1) }),
    );
  } else if (path === "/") {
    res.end("{}");
  } else {
    res.statusCode = 404;
    res.end(JSON.stringify({ message: `Unexpected test endpoint ${path}` }));
  }
});
github.listen(9000, "127.0.0.1");
await once(github, "listening");
const origin = "http://127.0.0.1:8080";
const env = {
  ...process.env,
  OAUTH2_PROXY_CLIENT_ID: "test",
  OAUTH2_PROXY_CLIENT_SECRET: "test",
  OAUTH2_PROXY_COOKIE_SECRET: randomBytes(32).toString("base64url"),
  OAUTH2_PROXY_COOKIE_NAME: "whatdo-test",
  OAUTH2_PROXY_COOKIE_SECURE: "false",
  OAUTH2_PROXY_REDIRECT_URL: `${origin}/oauth2/callback`,
  OAUTH2_PROXY_ALPHA_CONFIG: "/tmp/whatdo-test-upstreams.yaml",
};
writeFileSync(
  env.OAUTH2_PROXY_ALPHA_CONFIG,
  readFileSync("deploy/upstreams.yaml", "utf8").replace(
    "    provider: github",
    `    provider: github
    loginURL: http://127.0.0.1:9000/login
    redeemURL: http://127.0.0.1:9000/token
    validateURL: http://127.0.0.1:9000/`,
  ),
);
let child;
let output = "";
async function start() {
  child = spawn("bash", ["deploy/start.sh"], {
    env,
    stdio: ["ignore", "pipe", "pipe"],
  });
  child.stdout.on("data", (data) => {
    output += data;
  });
  child.stderr.on("data", (data) => {
    output += data;
  });
  for (let attempt = 0; attempt < 100; attempt++) {
    if (child.exitCode !== null) throw new Error(output);
    try {
      if (
        (await fetch(`${origin}/ping`)).ok &&
        (await fetch("http://127.0.0.1:3001/health")).ok
      )
        return;
    } catch {}
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error(`Service did not start: ${output}`);
}
async function stop() {
  if (child.exitCode !== null) return;
  const exited = once(child, "exit");
  child.kill("SIGTERM");
  await exited;
}
const cookies = (response) =>
  response.headers
    .getSetCookie()
    .map((value) => value.split(";", 1)[0])
    .join("; ");
async function login(username) {
  const started = await fetch(`${origin}/oauth2/start?rd=%2F`, {
    redirect: "manual",
  });
  assert.equal(started.status, 302);
  const parameters = new URL(started.headers.get("location")).searchParams;
  grants.set(username, new Set(parameters.get("scope").split(" ")));
  const state = parameters.get("state");
  return fetch(
    `${origin}/oauth2/callback?${new URLSearchParams({ code: username, state })}`,
    {
      redirect: "manual",
      headers: { cookie: cookies(started) },
    },
  );
}
async function sync(cookie, mutations = []) {
  return fetch(`${origin}/api/sync/push`, {
    method: "POST",
    redirect: "manual",
    headers: { cookie, "content-type": "application/json" },
    body: JSON.stringify({ mutations }),
  });
}
try {
  await start();
  for (const path of ["/", "/index.html", "/sw.js", "/manifest.webmanifest"]) {
    const response = await fetch(origin + path, { redirect: "manual" });
    assert.ok(
      [302, 403].includes(response.status),
      `${path} must require login`,
    );
  }
  assert.equal((await sync("")).status, 401);
  assert.equal((await fetch(`${origin}/api/health`)).status, 401);
  assert.equal(
    (
      await fetch(`${origin}/api/health`, {
        headers: {
          "X-Forwarded-User": "junebash",
          "X-Auth-Request-User": "junebash",
          Authorization: "Bearer fabricated",
        },
      })
    ).status,
    401,
  );
  const denied = await login("someone-else");
  assert.ok(
    [403, 500].includes(denied.status),
    "another GitHub account must be denied",
  );
  assert.match(output, /missing github user/);
  assert.equal((await sync(cookies(denied))).status, 401);
  const owner = await login("junebash");
  assert.equal(owner.status, 302, output);
  const cookie = cookies(owner);
  assert.equal((await fetch(origin, { headers: { cookie } })).status, 200);
  assert.equal(
    (await fetch(`${origin}/sw.js`, { headers: { cookie } })).status,
    200,
  );
  const pushed = await sync(cookie);
  assert.equal(pushed.status, 200);
  assert.deepEqual((await pushed.json()).accepted, []);
  const entry = JSON.parse(readFileSync("deploy/fixture.json", "utf8"))
    .pullResponse.mutations[0];
  delete entry.sequence;
  const saved = await sync(cookie, [entry]);
  assert.equal(saved.status, 200);
  assert.deepEqual((await saved.json()).accepted, [entry.id]);
  const pull = () =>
    fetch(`${origin}/api/sync/pull`, {
      method: "POST",
      headers: { cookie, "content-type": "application/json" },
      body: JSON.stringify({ cursor: {} }),
    });
  assert.equal((await pull()).status, 200);
  await stop();
  await start();
  const restored = await pull();
  assert.equal(restored.status, 200);
  assert.ok((await restored.json()).mutations.some((m) => m.id === entry.id));
  assert.equal((await sync(cookie + "tampered")).status, 401);
  console.log(
    "PASS: protected assets/API, forged headers, denied account, owner login, push/pull routing, persistence after restart, and tampered cookies",
  );
} catch (error) {
  console.error(output);
  throw error;
} finally {
  await stop();
  github.close();
}
