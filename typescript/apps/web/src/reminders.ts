import { notificationEvents } from "@whatdo/core/behavior";
import { transaction } from "./store";

export const reminderCatchUpMilliseconds = 7 * 24 * 60 * 60 * 1000;
const notificationIDRetentionMilliseconds = 8 * 24 * 60 * 60 * 1000;
const displayLimit = 4;

type ReminderEvent = ReturnType<typeof notificationEvents>[number];

function legacyID(id: string) {
  const second = id.indexOf(":", id.indexOf(":") + 1);
  const fire = new Date(id.slice(second + 1));
  fire.setHours(9, 0, 0, 0);
  return `${id.slice(0, second + 1)}${fire.toISOString()}`;
}

function retained(id: string, now: Date) {
  const first = id.indexOf(":");
  const second = id.indexOf(":", first + 1);
  const scheduled = Date.parse(id.slice(second + 1));
  return (
    Number.isFinite(scheduled) &&
    scheduled > +now - notificationIDRetentionMilliseconds
  );
}

/**
 * Reconciles the bounded catch-up window until every current event is delivered.
 * The clock is injected so launch, resume, and wall-clock changes are testable.
 */
export async function runReminderScan(
  deliver: (events: ReminderEvent[]) => Promise<void>,
  clock: () => Date = () => new Date(),
) {
  const now = clock();
  for (;;) {
    const snapshot = await transaction();
    const lastScan = Date.parse(snapshot.lastReminderScan ?? "");
    const since = new Date(
      lastScan > +now ? +now : +now - reminderCatchUpMilliseconds,
    );
    const notified = new Set(snapshot.notified ?? []);
    const pending = notificationEvents(
      snapshot.world,
      snapshot.reminders ?? {},
      since,
      now,
    ).filter(
      (event) => !notified.has(event.id) && !notified.has(legacyID(event.id)),
    );
    if (!pending.length) {
      await transaction((state) => {
        state.notified = (state.notified ?? []).filter((id) =>
          retained(id, now),
        );
        state.lastReminderScan = now.toISOString();
      });
      return;
    }

    const displayed = pending.slice(0, displayLimit);
    await deliver(displayed);
    await transaction((state) => {
      state.notified = [
        ...(state.notified ?? []).filter((id) => retained(id, now)),
        ...displayed
          .map((event) => event.id)
          .filter((id) => !(state.notified ?? []).includes(id)),
      ];
    });
  }
}
