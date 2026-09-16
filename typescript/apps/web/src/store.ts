import {
  create,
  fold,
  idSchema,
  mutationSchema,
  pullSchema,
  pushSchema,
  todayView,
  uuid,
  type Mutation,
  type World,
} from "@whatdo/core/workspace";
import { validateBatch, type ReminderPreferences } from "@whatdo/core/behavior";
import { z } from "zod";

export type Snapshot = {
  formatVersion: 1;
  author: string;
  log: Mutation[];
  pending: Mutation[];
  rejected: { mutation: Mutation; reason: string }[];
  cursor: number;
  world: World;
  lastSync?: string;
  reminders?: ReminderPreferences;
  notified?: string[];
  lastReminderScan?: string;
};
const initial = (): Snapshot => ({
  formatVersion: 1,
  author: uuid(),
  log: [],
  pending: [],
  rejected: [],
  cursor: 0,
  world: fold([]),
});
const snapshotFields = {
  author: idSchema,
  log: z
    .array(mutationSchema)
    .refine((log) => log.every((mutation) => mutation.sequence != null)),
  pending: z
    .array(mutationSchema)
    .refine((pending) =>
      pending.every((mutation) => mutation.sequence == null),
    ),
  rejected: z.array(
    z.strictObject({ mutation: mutationSchema, reason: z.string() }),
  ),
  cursor: z.number().int().nonnegative(),
  world: z.unknown(),
  lastSync: z.string().optional(),
  reminders: z
    .strictObject({
      dueDate: z.boolean().optional(),
      plannedDate: z.boolean().optional(),
      deferDate: z.boolean().optional(),
    })
    .optional(),
  notified: z.array(z.string()).optional(),
  lastReminderScan: z.string().optional(),
};
const legacySnapshotSchema = z.strictObject(snapshotFields);
const snapshotSchema = z.strictObject({
  formatVersion: z.literal(1),
  ...snapshotFields,
});
const backupSchema = z.strictObject({
  exportedAt: z.string(),
  snapshot: z.unknown(),
});
function parseStored(value: unknown, versioned: boolean): Snapshot {
  const parsed = versioned
    ? snapshotSchema.parse(value)
    : legacySnapshotSchema.parse(value);
  const world = fold([...parsed.log, ...parsed.pending]);
  if (versioned && JSON.stringify(parsed.world) !== JSON.stringify(world))
    throw Error("Stored projection does not match its mutation history");
  return {
    ...parsed,
    formatVersion: 1,
    world,
  };
}
const migrations = [(value: unknown): Snapshot => parseStored(value, false)];
function decodeStored(value: unknown) {
  const raw = z.record(z.string(), z.unknown()).parse(value);
  const version = Object.hasOwn(raw, "formatVersion") ? raw.formatVersion : 0;
  if (!Number.isInteger(version) || (version as number) < 0)
    throw Error("Invalid snapshot format version");
  if ((version as number) > migrations.length)
    throw Error(
      `This local workspace uses format ${version}; this app supports format ${migrations.length}.`,
    );
  let migrated = value;
  for (let current = version as number; current < migrations.length; current++)
    migrated = migrations[current](migrated);
  return {
    state: parseStored(migrated, true),
    migrated: version !== migrations.length,
  };
}
export function inspectBackup(value: unknown) {
  const envelope = backupSchema.safeParse(value);
  const exportedAt = envelope.success ? envelope.data.exportedAt : undefined;
  if (exportedAt && Number.isNaN(Date.parse(exportedAt)))
    throw Error("Backup timestamp is invalid.");
  const snapshot = decodeStored(
    envelope.success ? envelope.data.snapshot : value,
  ).state;
  return { snapshot, exportedAt };
}
const db = new Promise<IDBDatabase>((resolve, reject) => {
  const request = indexedDB.open("whatdo", 1);
  request.onupgradeneeded = () => request.result.createObjectStore("workspace");
  request.onsuccess = () => resolve(request.result);
  request.onerror = () => reject(request.error);
  request.onblocked = () =>
    reject(Error("Close other WhatDo tabs to upgrade local storage."));
});
export const changes = new EventTarget();
export const syncChanges = new EventTarget();
let syncMessage = "";
export const currentSyncMessage = () => syncMessage;
function setSyncMessage(message: string) {
  if (syncMessage === message) return;
  syncMessage = message;
  syncChanges.dispatchEvent(new Event("change"));
}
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
    const tx = database.transaction("workspace", "readwrite");
    const table = tx.objectStore("workspace");
    const request = table.get("current");
    let state: Snapshot;
    request.onsuccess = () => {
      let decoded: ReturnType<typeof decodeStored>;
      try {
        decoded = request.result
          ? decodeStored(request.result)
          : { state: initial(), migrated: true };
      } catch (error) {
        tx.abort();
        reject(
          Error(
            "Local workspace data is invalid and was left unchanged. Export the preserved data before clearing site storage or installing a compatible app version.",
            { cause: error },
          ),
        );
        return;
      }
      try {
        state = decoded.state;
        if (update) {
          update(state);
          state.world = fold([...state.log, ...state.pending]);
        }
        if (update || decoded.migrated) {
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
type Recovery = {
  started?: number;
  deadline?: number;
  attempts: number;
  recovering: boolean;
  lastError?: unknown;
  status?: number | string;
};
const waking =
  "Connecting to sync server… It may be waking up. Local edits stay on this device.";
const retryable = new Set([502, 503, 504]);
const networkEvents = () =>
  typeof window === "undefined" ? undefined : window;
const offlineAbort = () => new DOMException("Offline", "AbortError");
const timedOut = (signal: AbortSignal) =>
  signal.reason instanceof DOMException &&
  signal.reason.name === "TimeoutError";
async function pause(ms: number) {
  if (!navigator.onLine) throw offlineAbort();
  await new Promise<void>((resolve, reject) => {
    const timer = setTimeout(done, ms);
    networkEvents()?.addEventListener("offline", abort, { once: true });
    function cleanup() {
      clearTimeout(timer);
      networkEvents()?.removeEventListener("offline", abort);
    }
    function done() {
      cleanup();
      resolve();
    }
    function abort() {
      cleanup();
      reject(offlineAbort());
    }
  });
}
async function post(path: string, body: unknown, recovery: Recovery) {
  const serialized = JSON.stringify(body);
  const requestStarted = Date.now();
  let retries = 0;
  for (;;) {
    if (!navigator.onLine) throw offlineAbort();
    if (
      recovery.recovering &&
      recovery.deadline &&
      Date.now() >= recovery.deadline
    ) {
      console.warn("Sync recovery exhausted", {
        attempts: recovery.attempts,
        elapsed: Date.now() - recovery.started!,
        status: recovery.status,
      });
      throw recovery.lastError;
    }
    recovery.attempts++;
    const remaining =
      recovery.recovering && recovery.deadline
        ? recovery.deadline - Date.now()
        : 20000;
    const controller = new AbortController();
    const timeout = setTimeout(
      () =>
        controller.abort(
          new DOMException("Sync request timed out", "TimeoutError"),
        ),
      Math.min(20000, remaining),
    );
    const slow = setTimeout(() => setSyncMessage(waking), 1500);
    const abortOffline = () => controller.abort(offlineAbort());
    networkEvents()?.addEventListener("offline", abortOffline, { once: true });
    let failure: unknown;
    let status: number | string = "transport";
    try {
      let response: Response | undefined;
      try {
        response = await fetch(`/api/sync/${path}`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: serialized,
          signal: controller.signal,
        });
      } catch (error) {
        if (
          error instanceof DOMException &&
          error.name === "AbortError" &&
          !timedOut(controller.signal)
        )
          throw error;
        if (!navigator.onLine) throw offlineAbort();
        failure = error;
        status = timedOut(controller.signal) ? "timeout" : "transport";
      }
      if (response && !response.ok) {
        const error = Error(
          `Sync server returned ${response.status}. Local changes are safe; retry when the server is available.`,
          { cause: response.status },
        );
        if (!retryable.has(response.status)) throw error;
        failure = error;
        status = response.status;
      } else if (response) {
        try {
          const result: unknown = await response.json();
          recovery.recovering = false;
          return result;
        } catch (error) {
          if (!timedOut(controller.signal)) throw error;
          failure = error;
          status = "timeout";
        }
      }
    } finally {
      clearTimeout(timeout);
      clearTimeout(slow);
      networkEvents()?.removeEventListener("offline", abortOffline);
    }
    if (recovery.started === undefined) {
      recovery.started = requestStarted;
      recovery.deadline = recovery.started + 45000;
      console.info("Sync recovery started", {
        attempts: recovery.attempts,
        elapsed: Date.now() - recovery.started,
        status,
      });
    }
    recovery.recovering = true;
    retries++;
    recovery.lastError = failure;
    recovery.status = status;
    setSyncMessage(waking);
    if (Date.now() >= recovery.deadline!) continue;
    await pause(
      Math.min(
        recovery.deadline! - Date.now(),
        Math.min(4000, 1000 * 2 ** Math.min(2, retries - 1)) *
          (0.875 + Math.random() * 0.25),
      ),
    );
  }
}
let running: Promise<void> | undefined;
export function sync(): Promise<void> {
  if (running) return running;
  const work = async () => {
    const recovery: Recovery = {
      attempts: 0,
      recovering: false,
    };
    const snapshot = await transaction();
    if (snapshot.pending.length) {
      const result = pushSchema.parse(
        await post("push", { mutations: snapshot.pending }, recovery),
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
        await post(
          "pull",
          { cursor: cursor ? { lastSequence: cursor } : {} },
          recovery,
        ),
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
    setSyncMessage("");
    running = undefined;
  });
  return running;
}
export async function exportData() {
  const s = await transaction();
  download({ exportedAt: new Date().toISOString(), snapshot: s });
}
export async function importData(value: unknown) {
  const snapshot = inspectBackup(value).snapshot;
  const replace = async () => {
    const database = await db;
    await new Promise<void>((resolve, reject) => {
      const tx = database.transaction("workspace", "readwrite");
      tx.objectStore("workspace").put(snapshot, "current");
      tx.oncomplete = () => resolve();
      tx.onerror = () =>
        reject(
          tx.error ?? Error("Backup import failed; local data is unchanged."),
        );
      tx.onabort = () =>
        reject(
          tx.error ??
            Error("Backup import was aborted; local data is unchanged."),
        );
    });
    channel?.postMessage("change");
    changes.dispatchEvent(new Event("change"));
  };
  if (navigator.locks) await navigator.locks.request("whatdo-sync", replace);
  else await replace();
}
export async function exportPreservedData() {
  const database = await db;
  const value = await new Promise<unknown>((resolve, reject) => {
    const tx = database.transaction("workspace", "readonly");
    const request = tx.objectStore("workspace").get("current");
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
  download(value);
}
function download(value: unknown) {
  const url = URL.createObjectURL(
    new Blob([JSON.stringify(value, null, 2)], { type: "application/json" }),
  );
  const a = document.createElement("a");
  a.href = url;
  a.download = `whatdo-backup-${new Date().toISOString().slice(0, 10)}.json`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
