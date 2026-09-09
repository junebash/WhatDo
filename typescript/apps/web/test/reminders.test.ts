import "fake-indexeddb/auto";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { create, fold, uuid, type Mutation } from "@whatdo/core/workspace";
import { runReminderScan } from "../src/reminders";
import { transaction, type Snapshot } from "../src/store";

const now = new Date("2026-09-09T10:00:00.000Z");
const clock = () => now;
type Action = {
  title: string;
  dueDate?: string;
  plannedDate?: string;
  deferDate?: string;
  status?: "toDo" | "done" | "cancelled";
};

async function workspace(
  actions: Action[],
  reminders: Snapshot["reminders"] = { dueDate: true },
) {
  const author = uuid();
  const log = actions.map((action, index) => ({
    ...create(
      author,
      "action",
      { priority: "none", status: "toDo", ...action },
      `00000000-0000-0000-0000-${String(index + 1).padStart(12, "0")}`,
    ),
    sequence: index + 1,
  })) as Mutation[];
  await transaction((state) =>
    Object.assign(state, {
      author,
      log,
      pending: [],
      rejected: [],
      cursor: 0,
      world: fold(log),
      reminders,
      notified: undefined,
      lastReminderScan: undefined,
    }),
  );
}

beforeEach(() => workspace([]));

describe("persisted open-app reminder scans", () => {
  it("catches up after launch, excluding the exact 7-day retention boundary", async () => {
    const boundaryNow = new Date("2026-09-09T09:00:00.000Z");
    await workspace([
      { title: "Expired", dueDate: "2026-09-02T12:00:00.000Z" },
      { title: "Missed today", dueDate: "2026-09-09T12:00:00.000Z" },
    ]);
    const deliver = vi.fn().mockResolvedValue(undefined);

    await runReminderScan(deliver, () => boundaryNow);

    expect(
      deliver.mock.calls.flatMap(([events]) =>
        events.map((event: { title: string }) => event.title),
      ),
    ).toEqual(["Missed today"]);
    expect((await transaction()).lastReminderScan).toBe(
      boundaryNow.toISOString(),
    );
  });

  it("pages 5+ events and resumes after a partial batch failure without marking the failed content", async () => {
    await workspace(
      Array.from({ length: 6 }, (_, index) => ({
        title: `Action ${index + 1}`,
        dueDate: "2026-09-09T12:00:00.000Z",
      })),
    );
    const interrupted = vi
      .fn()
      .mockResolvedValueOnce(undefined)
      .mockRejectedValueOnce(Error("notification rejected"));

    await expect(runReminderScan(interrupted, clock)).rejects.toThrow(
      "notification rejected",
    );
    expect(interrupted.mock.calls.map(([events]) => events.length)).toEqual([
      4, 2,
    ]);
    expect((await transaction()).notified).toHaveLength(4);
    expect((await transaction()).lastReminderScan).toBeUndefined();

    const resumed = vi.fn().mockResolvedValue(undefined);
    await runReminderScan(resumed, clock);
    expect(resumed.mock.calls.map(([events]) => events.length)).toEqual([2]);
    expect((await transaction()).notified).toHaveLength(6);
    expect((await transaction()).lastReminderScan).toBe(now.toISOString());
  });

  it("deduplicates reload, backward clock correction, and later resume", async () => {
    await workspace([{ title: "Once", dueDate: "2026-09-09T12:00:00.000Z" }]);
    const first = vi.fn().mockResolvedValue(undefined);
    await runReminderScan(first, clock);

    const duplicate = vi.fn().mockResolvedValue(undefined);
    await runReminderScan(
      duplicate,
      () => new Date("2026-09-09T09:30:00.000Z"),
    );
    await runReminderScan(
      duplicate,
      () => new Date("2026-09-10T10:00:00.000Z"),
    );
    expect(first).toHaveBeenCalledOnce();
    expect(duplicate).not.toHaveBeenCalled();
  });

  it("does not replay pruned deliveries after a large forward and backward clock correction", async () => {
    await workspace([{ title: "Once", dueDate: "2026-09-09T12:00:00.000Z" }]);
    const delivered = vi.fn().mockResolvedValue(undefined);
    await runReminderScan(delivered, clock);
    await runReminderScan(
      delivered,
      () => new Date("2026-09-18T10:00:00.000Z"),
    );
    expect((await transaction()).notified).toEqual([]);

    await runReminderScan(
      delivered,
      () => new Date("2026-09-09T10:00:00.000Z"),
    );

    expect(delivered).toHaveBeenCalledOnce();
  });

  it("recognizes delivery IDs persisted by the previous app version", async () => {
    await workspace([
      { title: "Already delivered", dueDate: "2026-09-09T12:00:00.000Z" },
    ]);
    const state = await transaction();
    await transaction((saved) => {
      saved.notified = [
        `${state.log[0].entityID}:dueDate:2026-09-09T09:00:00.000Z`,
      ];
    });
    const duplicate = vi.fn().mockResolvedValue(undefined);

    await runReminderScan(duplicate, clock);

    expect(duplicate).not.toHaveBeenCalled();
  });

  it("reconciles preference changes while excluding disabled kinds and terminal actions", async () => {
    await workspace(
      [
        {
          title: "Live",
          dueDate: "2026-09-09T12:00:00.000Z",
          plannedDate: "2026-09-09T12:00:00.000Z",
          deferDate: "2026-09-09T12:00:00.000Z",
        },
        {
          title: "Finished",
          plannedDate: "2026-09-09T12:00:00.000Z",
          status: "done",
        },
      ],
      { dueDate: false, plannedDate: true, deferDate: false },
    );
    const delivered = vi.fn().mockResolvedValue(undefined);
    await runReminderScan(delivered, clock);
    expect(
      delivered.mock.calls[0][0].map((event: { body: string }) => event.body),
    ).toEqual(["Planned for today"]);

    await transaction((state) => {
      state.reminders = { dueDate: true, plannedDate: false, deferDate: false };
    });
    await runReminderScan(delivered, clock);
    expect(
      delivered.mock.calls[1][0].map((event: { body: string }) => event.body),
    ).toEqual(["Due today"]);
    expect(delivered).toHaveBeenCalledTimes(2);
  });

  it("retains delivery IDs one day beyond catch-up, then prunes them", async () => {
    const recent = `${uuid()}:dueDate:2026-09-01T22:00:00.001Z`;
    const expired = `${uuid()}:dueDate:2026-09-01T10:00:00.000Z`;
    await transaction((state) => {
      state.notified = [recent, expired];
    });

    await runReminderScan(vi.fn(), clock);

    expect((await transaction()).notified).toEqual([recent]);
  });
});
