import {
  configID,
  create,
  defaults,
  mutation,
  setFields,
  type Entity,
} from "@whatdo/core/workspace";
import { deleteMutations, nodes, reminderKinds } from "@whatdo/core/behavior";
import { exportData, transaction } from "./store";
import { label, useWorkspace } from "./ui";

export function NamedItems({ kind }: { kind: "tag" | "energyOption" }) {
  const { snapshot, commit, select } = useWorkspace();
  const w = snapshot.world;
  const items = nodes(w, kind).sort((a, b) =>
    kind === "energyOption"
      ? a.sortIndex! - b.sortIndex!
      : a.name!.localeCompare(b.name!),
  );
  const remove = (e: Entity) => {
    if (
      confirm(
        `Delete “${e.name}”? ${kind === "tag" ? "Memberships" : "Assignments"} will be cleared, not the actions.`,
      )
    )
      void commit((s) => deleteMutations(s.author, e, s.world));
  };
  return (
    <section>
      <form
        className="inline"
        onSubmit={async (ev) => {
          ev.preventDefault();
          const form = ev.currentTarget;
          const name = String(new FormData(form).get("name")).trim();
          if (
            await commit((s) => [
              create(s.author, kind, {
                name,
                ...(kind === "tag"
                  ? { coefficient: 0 }
                  : { sortIndex: items.length }),
              }),
            ])
          )
            form.reset();
        }}
      >
        <label>
          New {kind === "tag" ? "tag" : "energy option"}
          <input
            name="name"
            required
            placeholder={kind === "tag" ? "e.g. @home" : "e.g. Deep focus"}
          />
        </label>
        <button>Add</button>
      </form>
      {!items.length && (
        <p>
          No {kind === "tag" ? "tags" : "energy options"} yet. Add one above.
        </p>
      )}
      {items.map((e, index) => (
        <div className="named-item" key={e.id}>
          <form
            className="inline"
            onSubmit={(ev) => {
              ev.preventDefault();
              const data = new FormData(ev.currentTarget);
              void commit((s) => [
                setFields(s.author, e, {
                  name: String(data.get("name")).trim(),
                  ...(kind === "tag"
                    ? { coefficient: Number(data.get("coefficient")) }
                    : {}),
                }),
              ]);
            }}
          >
            <label>
              Name
              <input key={e.name} name="name" required defaultValue={e.name} />
            </label>
            {kind === "tag" && (
              <label>
                Urgency coefficient
                <input
                  key={e.coefficient}
                  name="coefficient"
                  type="number"
                  step="any"
                  required
                  defaultValue={e.coefficient}
                />
              </label>
            )}
            <button>Save</button>
          </form>
          <div className="inline">
            {kind === "energyOption" &&
              [-1, 1].map((delta) => (
                <button
                  key={delta}
                  disabled={!items[index + delta]}
                  onClick={() =>
                    commit((s) => {
                      const reordered = [...items];
                      [reordered[index], reordered[index + delta]] = [
                        reordered[index + delta],
                        reordered[index],
                      ];
                      return reordered.map((item, i) =>
                        setFields(s.author, item, { sortIndex: i }),
                      );
                    })
                  }
                >
                  {delta < 0 ? "Move up" : "Move down"}
                </button>
              ))}
            <button className="danger" onClick={() => remove(e)}>
              Delete
            </button>
          </div>
          {kind === "tag" && (
            <details>
              <summary>
                {
                  new Set(
                    nodes(w, "tagMembership")
                      .filter((m) => m.tagID === e.id)
                      .map((m) => m.actionID),
                  ).size
                }{" "}
                tagged actions
              </summary>
              {nodes(w, "action")
                .filter((a) =>
                  nodes(w, "tagMembership").some(
                    (m) => m.tagID === e.id && m.actionID === a.id,
                  ),
                )
                .map((a) => (
                  <button
                    className="child"
                    key={a.id}
                    onClick={() => select(a)}
                  >
                    {a.title}
                  </button>
                ))}
            </details>
          )}
        </div>
      ))}
    </section>
  );
}
export function Settings() {
  const { snapshot, commit } = useWorkspace();
  const setCoefficient = (key: string, value: number | null) =>
    commit((s) => [
      mutation(s.author, "coefficientConfig", configID, {
        setFields: {
          _0: [
            {
              [["none", "low", "medium", "high"].includes(key)
                ? "coefficient"
                : key]: ["none", "low", "medium", "high"].includes(key)
                ? { _0: key, _1: value }
                : { _0: value },
            },
          ],
        },
      }),
    ]);
  return (
    <div className="settings">
      <p className="notice">
        Private workspace only. The retained Swift server has no account
        authentication. Deploy behind an authenticated, same-origin HTTPS
        gateway; do not expose the API publicly.
      </p>
      <section>
        <h2>Urgency, your way</h2>
        <p>
          Scores are recomputed, never stored. Reset clears an override rather
          than pinning today’s default.
        </p>
        {Object.entries(defaults).map(([key, value]) => (
          <form
            className="coefficient"
            key={key}
            onSubmit={(e) => {
              e.preventDefault();
              void setCoefficient(
                key,
                Number(new FormData(e.currentTarget).get("value")),
              );
            }}
          >
            <label>
              {["none", "low", "medium", "high"].includes(key)
                ? `Priority · ${label(key)}`
                : label(key)}
              <input
                key={snapshot.world.config[key]}
                name="value"
                aria-label={`Coefficient ${key}`}
                type="number"
                step="any"
                required
                defaultValue={snapshot.world.config[key] ?? value}
              />
            </label>
            <button>Apply</button>
            <button
              type="button"
              disabled={snapshot.world.config[key] == null}
              onClick={() => setCoefficient(key, null)}
            >
              Reset
            </button>
          </form>
        ))}
      </section>
      <section>
        <h2>Energy options</h2>
        <NamedItems kind="energyOption" />
      </section>
      <section>
        <h2>Notifications & installation</h2>
        <p>
          Browser reminders work while WhatDo is open. Reliable scheduled
          notifications while closed and system-wide capture shortcuts need OS
          integration or a push service; this PWA does not pretend to provide
          them.
        </p>
        {reminderKinds.map((kind) => (
          <label className="check" key={kind}>
            <input
              type="checkbox"
              checked={!!snapshot.reminders?.[kind]}
              onChange={async (e) => {
                const checked = e.target.checked;
                if (!checked) {
                  await transaction((s) => {
                    s.reminders = { ...s.reminders, [kind]: false };
                  });
                  return;
                }
                if (!("Notification" in window)) {
                  alert("Notifications are not supported in this browser.");
                  return;
                }
                const permission = await Notification.requestPermission();
                if (permission === "granted")
                  await transaction((s) => {
                    s.reminders = { ...s.reminders, [kind]: true };
                  });
                else
                  alert(
                    "Notifications were not allowed. You can change this in browser site settings.",
                  );
              }}
            />
            {kind === "deferDate" ? "Defer date reached" : label(kind)}{" "}
            reminders
          </label>
        ))}
        <p>
          Reminders fire at 9am local time on the stored day, while this app is
          open. On launch or resume, reminders from the previous 7×24 hours are
          caught up. Local timezone rules, including daylight-saving changes,
          determine 9am; changing timezone does not repeat a reminder already
          delivered for the same stored date. Delivery IDs are retained for 8
          days, then pruned. A defer reminder does not mean blocked work is
          available.
        </p>
        <p>
          Use your browser’s Install app / Add to Home Screen command. On iOS,
          use Safari’s Share menu. Capture is also available from an installed
          app’s share target where supported.
        </p>
        <button
          onClick={async () => {
            const granted = await navigator.storage?.persist?.();
            alert(
              granted
                ? "Persistent storage granted."
                : "Browser controls storage persistence. Export backups regularly.",
            );
          }}
        >
          Request persistent storage
        </button>
      </section>
      <section>
        <h2>Sync & recovery</h2>
        <p>
          {snapshot.pending.length} pending · {snapshot.log.length} server
          mutations · cursor {snapshot.cursor}
        </p>
        <p>
          Last successful pull:{" "}
          {snapshot.lastSync
            ? new Date(snapshot.lastSync).toLocaleString()
            : "Not yet synced"}
        </p>
        <button onClick={() => exportData()}>Export local backup</button>
        <p className="hint">
          Backups contain your data, log, and rejected edits. Keep them private.
          Never clear site data before unsynced changes are backed up.
        </p>
        {snapshot.rejected.map((r, i) => (
          <article className="rejection" key={r.mutation.id}>
            <h3>Rejected {Object.keys(r.mutation.operation)[0]}</h3>
            <p>{r.reason}</p>
            <details>
              <summary>Retained edit</summary>
              <pre>{JSON.stringify(r.mutation, null, 2)}</pre>
            </details>
            <div className="inline">
              <button
                onClick={async () => {
                  if (
                    await commit((s) => [
                      mutation(
                        s.author,
                        r.mutation.entityKind,
                        r.mutation.entityID,
                        r.mutation.operation,
                      ),
                    ])
                  )
                    await transaction((s) => {
                      s.rejected = s.rejected.filter(
                        (x) => x.mutation.id !== r.mutation.id,
                      );
                    });
                }}
              >
                Retry as new edit
              </button>
              <button
                onClick={() => {
                  if (
                    confirm(
                      "Dismiss this retained rejected edit? Export a backup first if needed.",
                    )
                  )
                    void transaction((s) => {
                      s.rejected = s.rejected.filter((_, j) => j !== i);
                    });
                }}
              >
                Dismiss
              </button>
            </div>
          </article>
        ))}
        {!snapshot.rejected.length && <p>No rejected edits.</p>}
      </section>
    </div>
  );
}
