import "fake-indexeddb/auto";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  create,
  fold,
  mutation,
  setFields,
  uuid,
  type Mutation,
} from "@whatdo/core/workspace";
import { nodes } from "@whatdo/core/behavior";
import { initialize, sync, transaction, write } from "../src/store";

beforeEach(async () => {
  vi.unstubAllGlobals();
  await transaction((s) =>
    Object.assign(s, {
      author: uuid(),
      log: [],
      pending: [],
      rejected: [],
      cursor: 0,
      world: fold([]),
    }),
  );
});
const capture = () =>
  write((s) => [
    create(s.author, "action", {
      title: "Local thought",
      status: "triage",
      priority: "none",
    }),
  ]);
const response = (data: unknown) =>
  new Response(JSON.stringify(data), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });
describe("durable local-first store", () => {
  it("commits projection and outbox atomically; rejected local batch leaves neither", async () => {
    await capture();
    const saved = await transaction();
    expect(saved.pending).toHaveLength(1);
    expect(nodes(saved.world, "action")[0].title).toBe("Local thought");
    await expect(
      write((s) => [
        setFields(s.author, nodes(s.world, "action")[0], { status: "toDo" }),
      ]),
    ).rejects.toThrow(/Choose/);
    expect((await transaction()).pending).toHaveLength(1);
    expect(nodes((await transaction()).world, "action")[0].status).toBe(
      "triage",
    );
  });
  it("serializes concurrent writes and reloads a durable author", async () => {
    const first = await initialize();
    await Promise.all([capture(), capture(), capture()]);
    const next = await transaction();
    expect(next.author).toBe(first.author);
    expect(nodes(next.world, "action")).toHaveLength(3);
    expect(
      new Set(
        next.pending
          .filter((m) => m.entityKind === "action")
          .map((m) => m.timestamp),
      ).size,
    ).toBe(3);
  });
  it("never resurrects deleted shipped defaults", async () => {
    await initialize();
    await write((s) => [
      mutation(s.author, "energyOption", nodes(s.world, "energyOption")[0].id, {
        delete: {},
      }),
    ]);
    await initialize();
    expect(nodes((await transaction()).world, "energyOption")).toHaveLength(2);
  });
  it.each([401, 503])(
    "retains pending edits on HTTP %s and retries the same IDs",
    async (status) => {
      await capture();
      const pending = (await transaction()).pending;
      const fetcher = vi
        .fn()
        .mockResolvedValue(new Response("Unavailable", { status }));
      vi.stubGlobal("fetch", fetcher);
      await expect(sync()).rejects.toMatchObject({ cause: status });
      expect((await transaction()).pending).toEqual(pending);
      expect((await transaction()).rejected).toEqual([]);
      await expect(sync()).rejects.toMatchObject({ cause: status });
      expect(fetcher.mock.calls[1][1].body).toEqual(
        fetcher.mock.calls[0][1].body,
      );
    },
  );
  it("keeps accepted edits durable through pull failure and retries identical mutation IDs", async () => {
    await capture();
    const original = (await transaction()).pending[0];
    let server: Mutation[] = [];
    let fail = true;
    const submissions: string[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init: RequestInit) => {
        const body = JSON.parse(String(init.body));
        if (url.endsWith("push")) {
          submissions.push(body.mutations[0].id);
          if (!server.length) server = [{ ...original, sequence: 1 }];
          return response({
            accepted: [original.id],
            rejected: [],
            cursor: { lastSequence: 1 },
          });
        }
        if (fail) throw Error("network gone");
        return response({
          mutations: body.cursor.lastSequence ? [] : server,
          cursor: { lastSequence: 1 },
        });
      }),
    );
    await expect(sync()).rejects.toThrow("network gone");
    expect((await transaction()).pending[0].id).toBe(original.id);
    expect((await transaction()).cursor).toBe(0);
    fail = false;
    await sync();
    const result = await transaction();
    expect(result.pending).toHaveLength(0);
    expect(result.log).toHaveLength(1);
    expect(submissions).toEqual([original.id, original.id]);
  });
  it("does not adopt push cursor, pulls other clients, and replays concurrent local edits", async () => {
    await capture();
    const local = (await transaction()).pending[0];
    const remote = create(uuid(), "action", {
      title: "Other device",
      status: "triage",
      priority: "none",
    });
    let pullCount = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init: RequestInit) => {
        const body = JSON.parse(String(init.body));
        if (url.endsWith("push"))
          return response({
            accepted: [local.id],
            rejected: [],
            cursor: { lastSequence: 2 },
          });
        pullCount++;
        if (pullCount === 1) {
          expect(body.cursor).toEqual({});
          await write((s) => [
            setFields(s.author, nodes(s.world, "action")[0], {
              title: "Edited while syncing",
            }),
          ]);
          return response({
            mutations: [
              { ...remote, sequence: 1 },
              { ...local, sequence: 2 },
            ],
            cursor: { lastSequence: 2 },
          });
        }
        return response({ mutations: [], cursor: { lastSequence: 2 } });
      }),
    );
    await sync();
    const s = await transaction();
    expect(s.pending).toHaveLength(1);
    expect(
      nodes(s.world, "action")
        .map((a) => a.title)
        .sort(),
    ).toEqual(["Edited while syncing", "Other device"]);
  });
  it("rolls back rejected optimistic state but retains the rejected mutation for recovery", async () => {
    await capture();
    const local = (await transaction()).pending[0];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string) =>
        response(
          url.endsWith("push")
            ? {
                accepted: [],
                rejected: [{ id: local.id, reason: { kindConflict: {} } }],
                cursor: {},
              }
            : { mutations: [], cursor: {} },
        ),
      ),
    );
    await sync();
    const s = await transaction();
    expect(nodes(s.world, "action")).toHaveLength(0);
    expect(s.pending).toHaveLength(0);
    expect(s.rejected[0].mutation.id).toBe(local.id);
  });
  it("refuses malformed acknowledgements or cursor leaps without losing the outbox", async () => {
    await capture();
    vi.stubGlobal(
      "fetch",
      vi.fn(async () =>
        response({ accepted: [], rejected: [], cursor: { lastSequence: 999 } }),
      ),
    );
    await expect(sync()).rejects.toThrow(/acknowledgement/);
    expect((await transaction()).pending).toHaveLength(1);
    await transaction((s) => {
      s.pending = [];
    });
    vi.stubGlobal(
      "fetch",
      vi.fn(async () =>
        response({ mutations: [], cursor: { lastSequence: 999 } }),
      ),
    );
    await expect(sync()).rejects.toThrow(/cursor/);
    expect((await transaction()).cursor).toBe(0);
  });
});
