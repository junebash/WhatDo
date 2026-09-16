import "fake-indexeddb/auto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  create,
  fold,
  mutation,
  setFields,
  uuid,
  type Mutation,
} from "@whatdo/core/workspace";
import { nodes } from "@whatdo/core/behavior";
import {
  currentSyncMessage,
  importData,
  initialize,
  inspectBackup,
  sync,
  transaction,
  write,
  type Snapshot,
} from "../src/store";

const baseline = (): Snapshot => ({
  formatVersion: 1,
  author: uuid(),
  log: [],
  pending: [],
  rejected: [],
  cursor: 0,
  world: fold([]),
});
async function rawStore(mode: IDBTransactionMode, value?: unknown) {
  const database = await new Promise<IDBDatabase>((resolve, reject) => {
    const request = indexedDB.open("whatdo", 1);
    request.onupgradeneeded = () =>
      request.result.createObjectStore("workspace");
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
  return new Promise<unknown>((resolve, reject) => {
    const tx = database.transaction("workspace", mode);
    const table = tx.objectStore("workspace");
    const request =
      mode === "readwrite" ? table.put(value, "current") : table.get("current");
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
    tx.oncomplete = () => database.close();
  });
}
const putRaw = (value: unknown) => rawStore("readwrite", value);
const getRaw = () => rawStore("readonly");

beforeEach(async () => {
  vi.unstubAllGlobals();
  vi.stubGlobal("navigator", { ...navigator, onLine: true });
  await putRaw(baseline());
});
afterEach(() => vi.useRealTimers());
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
async function waitForCalls(fetcher: ReturnType<typeof vi.fn>, count: number) {
  for (
    let turns = 0;
    fetcher.mock.calls.length < count && turns < 100;
    turns++
  ) {
    await vi.advanceTimersByTimeAsync(0);
    await new Promise<void>((resolve) => setImmediate(resolve));
  }
  expect(fetcher).toHaveBeenCalledTimes(count);
  await new Promise<void>((resolve) => setImmediate(resolve));
}
describe("durable local-first store", () => {
  it("migrates the unversioned format once without losing local state", async () => {
    const author = uuid();
    const accepted = {
      ...create(
        author,
        "action",
        { title: "Accepted", status: "triage", priority: "none" },
        "00000000-0000-0000-0000-000000000001",
      ),
      sequence: 1,
    };
    const pending = create(
      author,
      "action",
      { title: "Pending", status: "triage", priority: "none" },
      "00000000-0000-0000-0000-000000000002",
    );
    const rejected = create(
      author,
      "action",
      { title: "Rejected", status: "triage", priority: "none" },
      "00000000-0000-0000-0000-000000000003",
    );
    const old = {
      author,
      log: [accepted],
      pending: [pending],
      rejected: [{ mutation: rejected, reason: "conflict" }],
      cursor: 1,
      world: fold([accepted, pending]),
      lastSync: "2026-09-10T08:00:00.000Z",
      reminders: { dueDate: true },
      notified: ["delivery"],
      lastReminderScan: "2026-09-10T09:00:00.000Z",
    };
    await putRaw(old);

    const migrated = await transaction();

    expect(migrated).toMatchObject({
      formatVersion: 1,
      author,
      log: [accepted],
      pending: [pending],
      rejected: [{ mutation: rejected, reason: "conflict" }],
      cursor: 1,
      lastSync: "2026-09-10T08:00:00.000Z",
      reminders: { dueDate: true },
      notified: ["delivery"],
      lastReminderScan: "2026-09-10T09:00:00.000Z",
    });
    const persisted = await getRaw();
    expect(persisted).toEqual(migrated);
    await transaction();
    expect(await getRaw()).toEqual(persisted);
  });

  it("rejects malformed current data without modifying it", async () => {
    const malformed = { ...baseline(), pending: "not an outbox" };
    await putRaw(malformed);

    await expect(transaction()).rejects.toThrow(/left unchanged/);

    expect(await getRaw()).toEqual(malformed);
  });

  it("rejects unknown future formats without modifying them", async () => {
    const future = { ...baseline(), formatVersion: 2 };
    await putRaw(future);

    await expect(transaction()).rejects.toThrow(/left unchanged/);

    expect(await getRaw()).toEqual(future);
  });

  it("leaves the original unversioned record intact when migration fails", async () => {
    const broken = { ...baseline(), log: [{}] } as Record<string, unknown>;
    delete broken.formatVersion;
    await putRaw(broken);

    await expect(transaction()).rejects.toThrow(/left unchanged/);

    expect(await getRaw()).toEqual(broken);
  });

  it("imports a validated backup atomically with identity, edits, and preferences intact", async () => {
    const author = uuid();
    const accepted = {
      ...create(
        author,
        "action",
        { title: "Accepted", status: "triage", priority: "none" },
        "00000000-0000-0000-0000-000000000011",
      ),
      sequence: 1,
    };
    const pending = create(
      author,
      "action",
      { title: "Pending", status: "triage", priority: "none" },
      "00000000-0000-0000-0000-000000000012",
    );
    const rejected = create(
      author,
      "action",
      { title: "Rejected", status: "triage", priority: "none" },
      "00000000-0000-0000-0000-000000000013",
    );
    const imported: Snapshot = {
      formatVersion: 1,
      author,
      log: [accepted],
      pending: [pending],
      rejected: [{ mutation: rejected, reason: "conflict" }],
      cursor: 1,
      world: fold([accepted, pending]),
      reminders: { dueDate: true },
      notified: ["delivery"],
    };
    const value = {
      exportedAt: "2026-09-15T12:00:00.000Z",
      snapshot: imported,
    };

    expect(inspectBackup(value).exportedAt).toBe(value.exportedAt);
    await importData(value);

    expect(await transaction()).toEqual(imported);
  });

  it("rejects malformed or unsupported imports without changing current data", async () => {
    await capture();
    const original = await getRaw();
    for (const invalid of [
      { ...baseline(), pending: "broken" },
      { ...baseline(), formatVersion: 2 },
      {
        ...baseline(),
        world: fold([]),
        pending: [
          create(uuid(), "action", {
            title: "Missing projection",
            status: "triage",
            priority: "none",
          }),
        ],
      },
    ]) {
      await expect(importData(invalid)).rejects.toBeTruthy();
      expect(await getRaw()).toEqual(original);
    }
  });

  it("syncs an imported cursor and pending mutation without skipping or duplicating IDs", async () => {
    const author = uuid();
    const accepted = {
      ...create(author, "action", {
        title: "Already synced",
        status: "triage",
        priority: "none",
      }),
      sequence: 1,
    };
    const pending = create(author, "action", {
      title: "Offline edit",
      status: "triage",
      priority: "none",
    });
    await importData({
      ...baseline(),
      author,
      log: [accepted],
      pending: [pending],
      cursor: 1,
      world: fold([accepted, pending]),
    });
    const remote = {
      ...create(uuid(), "action", {
        title: "Remote edit",
        status: "triage",
        priority: "none",
      }),
      sequence: 2,
    };
    const pulledPending = { ...pending, sequence: 3 };
    let pulls = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init: RequestInit) => {
        const body = JSON.parse(String(init.body));
        if (url.endsWith("push")) {
          expect(body.mutations.map((m: Mutation) => m.id)).toEqual([
            pending.id,
          ]);
          return response({
            accepted: [pending.id],
            rejected: [],
            cursor: { lastSequence: 3 },
          });
        }
        pulls++;
        expect(body.cursor).toEqual({ lastSequence: pulls === 1 ? 1 : 3 });
        return response(
          pulls === 1
            ? {
                mutations: [remote, pulledPending],
                cursor: { lastSequence: 3 },
              }
            : { mutations: [], cursor: { lastSequence: 3 } },
        );
      }),
    );

    await sync();

    const result = await transaction();
    expect(result.cursor).toBe(3);
    expect(result.pending).toEqual([]);
    expect(result.log.map((mutation) => mutation.id)).toEqual([
      accepted.id,
      remote.id,
      pending.id,
    ]);
  });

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
  it.each([400, 401, 403, 500])(
    "fails immediately and retains pending edits on HTTP %s",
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
      expect(fetcher).toHaveBeenCalledTimes(1);
    },
  );
  it("retries transient responses with one shared flight and an identical body", async () => {
    await capture();
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    vi.spyOn(Math, "random").mockReturnValue(0.5);
    const pending = (await transaction()).pending;
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(new Response("Unavailable", { status: 503 }))
      .mockResolvedValueOnce(
        response({
          accepted: pending.map((m) => m.id),
          rejected: [],
          cursor: {},
        }),
      )
      .mockResolvedValue(response({ mutations: [], cursor: {} }));
    vi.stubGlobal("fetch", fetcher);
    const first = sync();
    expect(sync()).toBe(first);
    await waitForCalls(fetcher, 1);
    await vi.advanceTimersByTimeAsync(1000);
    await waitForCalls(fetcher, 3);
    vi.useRealTimers();
    await first;
    expect(fetcher).toHaveBeenCalledTimes(3);
    expect(fetcher.mock.calls[1][1].body).toEqual(
      fetcher.mock.calls[0][1].body,
    );
    expect((await transaction()).pending).toEqual(pending);
    expect(currentSyncMessage()).toBe("");
  });
  it("shows waking status for a slow request without failing", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    let finish!: (value: Response) => void;
    const fetcher = vi
      .fn()
      .mockImplementationOnce(
        () => new Promise<Response>((resolve) => (finish = resolve)),
      );
    vi.stubGlobal("fetch", fetcher);
    const syncing = sync();
    await waitForCalls(fetcher, 1);
    await vi.advanceTimersByTimeAsync(1500);
    expect(currentSyncMessage()).toContain("It may be waking up");
    finish(response({ mutations: [], cursor: {} }));
    await syncing;
    expect(currentSyncMessage()).toBe("");
  });
  it("retries a timed-out fetch, then succeeds", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    vi.spyOn(Math, "random").mockReturnValue(0.5);
    const fetcher = vi
      .fn()
      .mockImplementationOnce(
        (_url, init: RequestInit) =>
          new Promise<Response>((_resolve, reject) =>
            init.signal!.addEventListener("abort", () =>
              reject(init.signal!.reason),
            ),
          ),
      )
      .mockResolvedValue(response({ mutations: [], cursor: {} }));
    vi.stubGlobal("fetch", fetcher);
    const syncing = sync();
    await waitForCalls(fetcher, 1);
    await vi.advanceTimersByTimeAsync(21000);
    await syncing;
    expect(fetcher).toHaveBeenCalledTimes(2);
  });
  it("exhausts timeout recovery 45 seconds after the affected request began", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    vi.spyOn(Math, "random").mockReturnValue(0.5);
    vi.spyOn(console, "info").mockImplementation(() => {});
    const exhausted = vi.spyOn(console, "warn").mockImplementation(() => {});
    const fetcher = vi.fn(
      (_url, init: RequestInit) =>
        new Promise<Response>((_resolve, reject) =>
          init.signal!.addEventListener("abort", () =>
            reject(init.signal!.reason),
          ),
        ),
    );
    vi.stubGlobal("fetch", fetcher);
    const started = Date.now();
    const result = sync().catch((error) => error);
    await waitForCalls(fetcher, 1);
    await vi.advanceTimersByTimeAsync(45000);
    expect(await result).toMatchObject({ name: "TimeoutError" });
    expect(Date.now() - started).toBe(45000);
    expect(fetcher.mock.calls.length).toBeGreaterThan(1);
    expect(exhausted).toHaveBeenCalledWith(
      "Sync recovery exhausted",
      expect.objectContaining({ elapsed: 45000, status: "timeout" }),
    );
  });
  it("stops persistent recovery at the shared budget and preserves the last error", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    vi.spyOn(Math, "random").mockReturnValue(0.5);
    vi.spyOn(console, "info").mockImplementation(() => {});
    const exhausted = vi.spyOn(console, "warn").mockImplementation(() => {});
    const fetcher = vi
      .fn()
      .mockResolvedValue(new Response("Unavailable", { status: 503 }));
    vi.stubGlobal("fetch", fetcher);
    const started = Date.now();
    const result = sync().catch((error) => error);
    await waitForCalls(fetcher, 1);
    await vi.advanceTimersByTimeAsync(45000);
    expect(await result).toMatchObject({ cause: 503 });
    expect(Date.now() - started).toBe(45000);
    expect(fetcher.mock.calls.length).toBeGreaterThan(2);
    expect(exhausted).toHaveBeenCalledWith(
      "Sync recovery exhausted",
      expect.objectContaining({ elapsed: 45000, status: 503 }),
    );
  });
  it("does not retry invalid JSON, invalid schemas, or aborted fetches", async () => {
    const cases = [
      () => Promise.resolve(new Response("not json")),
      () => response({ mutations: "wrong", cursor: {} }),
      () => Promise.reject(new DOMException("cancelled", "AbortError")),
    ];
    for (const implementation of cases) {
      const fetcher = vi.fn(implementation);
      vi.stubGlobal("fetch", fetcher);
      await expect(sync()).rejects.toBeTruthy();
      expect(fetcher).toHaveBeenCalledTimes(1);
    }
  });
  it("cancels known-offline sync before fetching", async () => {
    vi.stubGlobal("navigator", { ...navigator, onLine: false });
    const fetcher = vi.fn();
    vi.stubGlobal("fetch", fetcher);
    await expect(sync()).rejects.toMatchObject({ name: "AbortError" });
    expect(fetcher).not.toHaveBeenCalled();
  });
  it("turns a fetch TypeError into cancellation when the browser went offline", async () => {
    const fetcher = vi.fn().mockImplementationOnce(async () => {
      vi.stubGlobal("navigator", { ...navigator, onLine: false });
      throw new TypeError("Failed to fetch");
    });
    vi.stubGlobal("fetch", fetcher);
    await expect(sync()).rejects.toMatchObject({ name: "AbortError" });
    expect(fetcher).toHaveBeenCalledTimes(1);
  });
  it("cancels an active retry sleep when the browser goes offline", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    vi.stubGlobal("window", new EventTarget());
    const fetcher = vi
      .fn()
      .mockResolvedValue(new Response("Unavailable", { status: 503 }));
    vi.stubGlobal("fetch", fetcher);
    const result = sync().catch((error) => error);
    await waitForCalls(fetcher, 1);
    expect(currentSyncMessage()).toContain("It may be waking up");
    vi.stubGlobal("navigator", { ...navigator, onLine: false });
    window.dispatchEvent(new Event("offline"));
    expect(await result).toMatchObject({ name: "AbortError" });
    expect(fetcher).toHaveBeenCalledTimes(1);
  });
  it("replays the identical mutation ID after a lost push response", async () => {
    await capture();
    const original = (await transaction()).pending[0];
    let server: Mutation[] = [];
    const submissions: string[] = [];
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    vi.spyOn(Math, "random").mockReturnValue(0.5);
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init: RequestInit) => {
        const body = JSON.parse(String(init.body));
        if (url.endsWith("push")) {
          submissions.push(body.mutations[0].id);
          if (!server.length) {
            server = [{ ...original, sequence: 1 }];
            throw Error("response lost");
          }
          return response({
            accepted: [original.id],
            rejected: [],
            cursor: { lastSequence: 1 },
          });
        }
        return response({
          mutations: body.cursor.lastSequence ? [] : server,
          cursor: { lastSequence: 1 },
        });
      }),
    );
    const syncing = sync();
    const fetcher = vi.mocked(fetch);
    await waitForCalls(fetcher, 1);
    await vi.advanceTimersByTimeAsync(1000);
    await syncing;
    vi.useRealTimers();
    const result = await transaction();
    expect(result.pending).toHaveLength(0);
    expect(result.log).toHaveLength(1);
    expect(submissions).toEqual([original.id, original.id]);
  });
  it("retains accepted pushes through an irrecoverable pull failure and resubmits the same ID", async () => {
    await capture();
    const original = (await transaction()).pending[0];
    const server = [{ ...original, sequence: 1 }];
    const submissions: string[] = [];
    let failPull = true;
    let pulled = false;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init: RequestInit) => {
        const body = JSON.parse(String(init.body));
        if (url.endsWith("push")) {
          submissions.push(body.mutations[0].id);
          return response({
            accepted: [original.id],
            rejected: [],
            cursor: { lastSequence: 1 },
          });
        }
        if (failPull) {
          failPull = false;
          return new Response("Broken", { status: 500 });
        }
        if (!pulled) {
          pulled = true;
          return response({ mutations: server, cursor: { lastSequence: 1 } });
        }
        return response({ mutations: [], cursor: { lastSequence: 1 } });
      }),
    );
    await expect(sync()).rejects.toMatchObject({ cause: 500 });
    expect((await transaction()).pending[0].id).toBe(original.id);
    expect((await transaction()).cursor).toBe(0);
    await sync();
    const result = await transaction();
    expect(result.pending).toHaveLength(0);
    expect(result.log).toEqual(server);
    expect(result.cursor).toBe(1);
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
