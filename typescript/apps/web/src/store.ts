import {
  create,
  fold,
  mutationSchema,
  pullSchema,
  pushSchema,
  todayView,
  uuid,
  type Mutation,
  type World,
} from "@whatdo/core/workspace";
import { validateBatch, type ReminderPreferences } from "@whatdo/core/behavior";

export type Snapshot = {
  author: string;
  log: Mutation[];
  pending: Mutation[];
  rejected: { mutation: Mutation; reason: string }[];
  cursor: number;
  world: World;
  lastSync?: string;
  reminders?: ReminderPreferences;
  notified?: string[];
};
const initial = (): Snapshot => ({
  author: uuid(),
  log: [],
  pending: [],
  rejected: [],
  cursor: 0,
  world: fold([]),
});
const db = new Promise<IDBDatabase>((resolve, reject) => {
  const request = indexedDB.open("whatdo", 1);
  request.onupgradeneeded = () => request.result.createObjectStore("workspace");
  request.onsuccess = () => resolve(request.result);
  request.onerror = () => reject(request.error);
  request.onblocked = () =>
    reject(Error("Close other WhatDo tabs to upgrade local storage."));
});
export const changes = new EventTarget();
const channel =
  typeof BroadcastChannel !== "undefined"
    ? new BroadcastChannel("whatdo")
    : null;
channel?.addEventListener("message", () =>
  changes.dispatchEvent(new Event("change")),
);
// ponytail: one atomic snapshot record; split indexed tables if log replay becomes measurable.
export async function transaction(
  update?: (state: Snapshot) => void,
): Promise<Snapshot> {
  const database = await db;
  return new Promise((resolve, reject) => {
    const tx = database.transaction(
      "workspace",
      update ? "readwrite" : "readonly",
    );
    const table = tx.objectStore("workspace");
    const request = table.get("current");
    let state: Snapshot;
    request.onsuccess = () => {
      try {
        state = request.result ?? initial();
        if (update) {
          update(state);
          state.world = fold([...state.log, ...state.pending]);
          table.put(state, "current");
        }
      } catch (error) {
        tx.abort();
        reject(error);
      }
    };
    tx.oncomplete = () => {
      if (update) {
        channel?.postMessage("change");
        changes.dispatchEvent(new Event("change"));
      }
      resolve(state);
    };
    tx.onerror = () =>
      reject(
        tx.error ?? Error("Local storage failed. Your edit was not saved."),
      );
    tx.onabort = () =>
      reject(tx.error ?? Error("Local storage transaction aborted."));
  });
}
export async function initialize() {
  return transaction((s) => {
    const exists = (kind: string, id: string) =>
      [...s.log, ...s.pending].some(
        (m) => m.entityKind === kind && m.entityID === id,
      );
    for (const [index, name] of ["High", "Medium", "Low"].entries()) {
      const id = `00000000-0000-0000-0000-00000000EE0${index + 1}`;
      if (!exists("energyOption", id))
        s.pending.push(
          create(
            s.author,
            "energyOption",
            { name, sortIndex: index, createdAt: "1970-01-01T00:00:00.000Z" },
            id,
          ),
        );
    }
    const id = "00000000-0000-0000-0000-00000000700D";
    if (!exists("preset", id))
      s.pending.push(
        create(
          s.author,
          "preset",
          { name: "Today", view: todayView, sortIndex: 0, isSeeded: true },
          id,
        ),
      );
  });
}
export async function write(build: (state: Snapshot) => Mutation[]) {
  return transaction((s) => {
    const batch = build(s).map((m) => mutationSchema.parse(m));
    // Preserve dependency order even when several writes share the clock's millisecond.
    let time = Math.max(
      Date.now(),
      ...s.pending.map((m) => Date.parse(m.timestamp) + 1),
    );
    for (const m of batch) {
      m.timestamp = new Date(time++).toISOString();
      delete m.sequence;
    }
    validateBatch([...s.log, ...s.pending], batch);
    s.pending.push(...batch);
  });
}
async function post(path: string, body: unknown) {
  const response = await fetch(`/api/sync/${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(20000),
  });
  if (!response.ok)
    throw Error(
      `Sync server returned ${response.status}. Local changes are safe; retry when the server is available.`,
      { cause: response.status },
    );
  return response.json();
}
let running: Promise<void> | undefined;
export function sync(): Promise<void> {
  if (running) return running;
  const work = async () => {
    const snapshot = await transaction();
    if (snapshot.pending.length) {
      const result = pushSchema.parse(
        await post("push", { mutations: snapshot.pending }),
      );
      const submitted = new Set(snapshot.pending.map((m) => m.id));
      const decisions = [
        ...result.accepted,
        ...result.rejected.map((r) => r.id),
      ];
      if (
        new Set(decisions).size !== decisions.length ||
        decisions.some((id) => !submitted.has(id)) ||
        decisions.length !== submitted.size
      )
        throw Error(
          "Invalid push acknowledgement; changes retained for safe retry.",
        );
      await transaction((s) => {
        for (const rejected of result.rejected) {
          const m = s.pending.find((m) => m.id === rejected.id);
          if (m)
            s.rejected.push({
              mutation: m,
              reason: JSON.stringify(rejected.reason),
            });
        }
        s.pending = s.pending.filter(
          (m) => !result.rejected.some((r) => r.id === m.id),
        );
        // Accepted IDs stay durable/optimistic until their sequenced rows arrive.
        // A push cursor is NOT a pull cursor: adopting it would skip other clients.
      });
    }
    for (;;) {
      const { cursor } = await transaction();
      const page = pullSchema.parse(
        await post("pull", { cursor: cursor ? { lastSequence: cursor } : {} }),
      );
      const next = page.cursor.lastSequence ?? 0;
      if (
        next < cursor ||
        page.mutations.some((m) => m.sequence! <= cursor) ||
        (!page.mutations.length && next > cursor)
      )
        throw Error("Invalid pull cursor; local log was not advanced.");
      await transaction((s) => {
        const ids = new Set(s.log.map((m) => m.id));
        s.log.push(...page.mutations.filter((m) => !ids.has(m.id)));
        const pulled = new Set(s.log.map((m) => m.id));
        s.pending = s.pending.filter((m) => !pulled.has(m.id));
        s.cursor = Math.max(s.cursor, next);
        s.lastSync = new Date().toISOString();
      });
      if (!page.mutations.length || next === cursor) break;
    }
  };
  running = (async () => {
    if (navigator.locks) await navigator.locks.request("whatdo-sync", work);
    else await work();
  })().finally(() => {
    running = undefined;
  });
  return running;
}
export async function exportData() {
  const s = await transaction();
  const url = URL.createObjectURL(
    new Blob([JSON.stringify(s, null, 2)], { type: "application/json" }),
  );
  const a = document.createElement("a");
  a.href = url;
  a.download = `whatdo-backup-${new Date().toISOString().slice(0, 10)}.json`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
