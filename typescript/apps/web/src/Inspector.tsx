import { useEffect, useLayoutEffect, useRef, useState } from "react";
import {
  ancestors,
  create,
  descendants,
  entityKey,
  frequencies,
  nextReview,
  refID,
  reference,
  reviewCadenceChanges,
  setFields,
  terminal,
  type Entity,
} from "@whatdo/core/workspace";
import {
  conversionMutations,
  deleteMutations,
  exclusion,
  nodes,
  resolveMutations,
  title,
  urgency,
} from "@whatdo/core/behavior";
import {
  dateValue,
  label,
  localDate,
  Modal,
  Options,
  urgencyHeat,
  useWorkspace,
} from "./ui";

export function CreateContainer({
  onCreated,
}: {
  onCreated?: (e: Entity) => void;
}) {
  const { commit } = useWorkspace();
  return (
    <form
      className="inline-create"
      onSubmit={async (event) => {
        event.preventDefault();
        const form = event.currentTarget;
        const data = new FormData(form);
        let made: Entity;
        if (
          await commit((s) => {
            const kind = data.get("kind") as "area" | "project";
            const m = create(s.author, kind, {
              title: String(data.get("title")).trim(),
              status: kind === "area" ? "active" : "onHold",
              reviewChecklist: [],
            });
            made = { ...(Object.values(m.operation)[0]._0 as Entity), kind };
            return [m];
          })
        ) {
          form.reset();
          onCreated?.(made!);
        }
      }}
    >
      <label>
        New container
        <select name="kind">
          <option value="area">Area</option>
          <option value="project">Project (on hold)</option>
        </select>
      </label>
      <label>
        Name
        <input name="title" required placeholder="e.g. Personal" />
      </label>
      <button>Create container</button>
    </form>
  );
}
export function Inspector({
  entity: e,
  close,
}: {
  entity: Entity;
  close: () => void;
}) {
  const { snapshot, commit, select, now, error } = useWorkspace();
  const initial = useRef(e).current;
  const panel = useRef<HTMLDialogElement>(null);
  const previous = useRef<HTMLElement | null>(null);
  const [modal, setModal] = useState(
    () => matchMedia("(max-width: 650px)").matches,
  );
  useEffect(() => {
    const media = matchMedia("(max-width: 650px)");
    const change = () => setModal(media.matches);
    media.addEventListener("change", change);
    return () => media.removeEventListener("change", change);
  }, []);
  useLayoutEffect(() => {
    const dialog = panel.current!;
    if (!previous.current && document.activeElement instanceof HTMLElement)
      previous.current = document.activeElement;
    if (dialog.open) dialog.close();
    if (modal) dialog.showModal();
    else dialog.show();
    dialog.focus();
  }, [modal]);
  useEffect(() => {
    return () => {
      const target =
        previous.current?.isConnected && previous.current !== document.body
          ? previous.current
          : document.querySelector<HTMLElement>(
              `[data-inspector-return="${CSS.escape(entityKey(e.kind, e.id))}"]`,
            );
      requestAnimationFrame(() => {
        if (target?.isConnected) target.focus();
      });
    };
  }, [e.id, e.kind]);
  const w = snapshot.world;
  const [parent, setParent] = useState(refID(e.parent) ?? "");
  const [confirm, setConfirm] = useState<
    "delete" | "resolve" | "cancel" | "convert" | null
  >(null);
  const [linkKind, setLinkKind] = useState("blocksLink");
  const containers = nodes(w).filter(
    (n) =>
      ["area", "project"].includes(n.kind) &&
      n.id !== e.id &&
      !ancestors(n, w).some((a) => a.id === e.id) &&
      (e.kind !== "area" || n.kind === "area"),
  );
  const children = descendants(e, w);
  const terms = e.kind === "action" ? urgency(e, w, now) : [];
  const total = terms.reduce((sum, term) => sum + term.value, 0);
  const update = (changes: Record<string, unknown>) =>
    commit((s) => [
      setFields(
        s.author,
        s.world.entities[entityKey(e.kind, e.id)] ?? e,
        changes,
      ),
    ]);
  const issue = exclusion(
    {
      ...e,
      parent: parent
        ? e.kind === "area"
          ? parent
          : reference(
              containers.find((n) => n.id === parent)?.kind ?? "area",
              parent,
            )
        : null,
    },
    w,
    now,
  );
  return (
    <dialog
      ref={panel}
      tabIndex={-1}
      className="inspector"
      role={modal ? undefined : "complementary"}
      aria-label={`${label(e.kind)} details`}
      onCancel={(event) => {
        if (event.target !== event.currentTarget) return;
        event.preventDefault();
        close();
      }}
    >
      <div className="dialog-heading">
        <p className="eyebrow">{label(e.kind)} details</p>
        <button onClick={close} aria-label="Close details">
          ×
        </button>
      </div>
      <h2>{title(e)}</h2>
      {e.kind === "action" && (
        <details className="urgency-panel">
          <summary>
            Why this urgency?{" "}
            <span className={`heat-${urgencyHeat(total)}`}>
              {total.toFixed(1)}
            </span>
          </summary>
          <dl className="ledger">
            {terms.map((t) => (
              <div key={t.name}>
                <dt>
                  {t.name}
                  <small>{t.detail}</small>
                </dt>
                <dd>{t.value.toFixed(2)}</dd>
              </div>
            ))}
          </dl>
          <p className={`ledger-total heat-${urgencyHeat(total)}`}>
            <span>Total urgency</span>
            <span>{total.toFixed(1)}</span>
          </p>
        </details>
      )}
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      {e.status === "triage" && (
        <p className="notice">
          What is the next action? File it in an area or project to clarify it,
          or convert a multi-step outcome to a project.
        </p>
      )}
      <form
        onSubmit={async (event) => {
          event.preventDefault();
          const data = new FormData(event.currentTarget);
          const chosen = containers.find((n) => n.id === parent);
          const changes: Record<string, unknown> = {
            title: String(data.get("title")).trim(),
            status: data.get("status"),
            parent: chosen
              ? e.kind === "area"
                ? chosen.id
                : reference(chosen.kind, chosen.id)
              : null,
          };
          if (e.kind !== "area")
            for (const key of ["dueDate", "deferDate", "plannedDate"])
              changes[key] = dateValue(data.get(key));
          if (e.kind === "action")
            Object.assign(changes, {
              priority: data.get("priority"),
              timeAvailable: data.get("effort")
                ? Number(data.get("effort")) * 60
                : null,
              energy: data.get("energy") || null,
            });
          else
            Object.assign(changes, {
              urgencyCoefficient: data.get("coefficient")
                ? Number(data.get("coefficient"))
                : null,
              reviewChecklist: String(data.get("checklist") ?? "")
                .split("\n")
                .map((s) => s.trim())
                .filter(Boolean),
              reviewFrequency: data.get("frequency") || null,
              reviewDate: dateValue(data.get("reviewDate")),
            });
          // Send only fields the user changed, not stale defaults over another device's edits.
          for (const key of Object.keys(changes)) {
            const old = initial[key as keyof Entity] ?? null;
            const same = [
              "dueDate",
              "deferDate",
              "plannedDate",
              "reviewDate",
            ].includes(key)
              ? localDate(old as string | null) ===
                localDate(changes[key] as string | null)
              : JSON.stringify(old) === JSON.stringify(changes[key]);
            if (same) delete changes[key];
          }
          if ("reviewFrequency" in changes && !("reviewDate" in changes)) {
            Object.assign(
              changes,
              reviewCadenceChanges(
                initial,
                changes.reviewFrequency as Entity["reviewFrequency"],
                now,
              ),
            );
          }
          if (!Object.keys(changes).length || (await update(changes))) close();
        }}
      >
        <label>
          Title
          <input name="title" required defaultValue={e.title} />
        </label>
        <div className="field-grid">
          <label>
            Status
            <select name="status" defaultValue={e.status}>
              <Options
                values={
                  e.kind === "action"
                    ? ["triage", "toDo", "backlog", "done", "cancelled"]
                    : e.kind === "project"
                      ? ["active", "onHold", "done", "cancelled"]
                      : ["active", "onHold", "retired"]
                }
              />
            </select>
          </label>
          {e.kind === "action" && (
            <label>
              Priority
              <select name="priority" defaultValue={e.priority}>
                <Options values={["none", "low", "medium", "high"]} />
              </select>
            </label>
          )}
        </div>
        <label>
          Container
          <select value={parent} onChange={(ev) => setParent(ev.target.value)}>
            <option value="">
              {e.kind === "action"
                ? "Unfiled (inbox / terminal only)"
                : "Top level"}
            </option>
            {containers.map((n) => (
              <option key={n.id} value={n.id}>
                {ancestors(n, w)
                  .reverse()
                  .map(title)
                  .concat(title(n))
                  .join(" / ")}{" "}
                · {label(n.status!)}
              </option>
            ))}
          </select>
        </label>
        {issue && (
          <p className="notice">
            Not available in Engage: {issue}. Find it in Planning.
          </p>
        )}
        {e.kind !== "area" && (
          <fieldset>
            <legend>Dates · local time</legend>
            {["dueDate", "deferDate", "plannedDate"].map((key) => (
              <label key={key}>
                {key === "deferDate" ? "Available from" : label(key)}
                <input
                  type="datetime-local"
                  name={key}
                  defaultValue={localDate(e[key as "dueDate"])}
                />
              </label>
            ))}
          </fieldset>
        )}
        {e.kind === "action" ? (
          <div className="field-grid">
            <label>
              Effort (minutes)
              <input
                name="effort"
                type="number"
                min="0"
                step="1"
                defaultValue={
                  e.timeAvailable == null ? "" : e.timeAvailable / 60
                }
              />
            </label>
            <label>
              Energy
              <select name="energy" defaultValue={e.energy ?? ""}>
                <option value="">Unspecified</option>
                {nodes(w, "energyOption")
                  .sort((a, b) => a.sortIndex! - b.sortIndex!)
                  .map((n) => (
                    <option key={n.id} value={n.id}>
                      {n.name}
                    </option>
                  ))}
              </select>
            </label>
          </div>
        ) : (
          <fieldset>
            <legend>Review & urgency</legend>
            <label>
              Inherited coefficient
              <input
                name="coefficient"
                type="number"
                step="any"
                defaultValue={e.urgencyCoefficient ?? ""}
              />
            </label>
            <label>
              Review cadence
              <select name="frequency" defaultValue={e.reviewFrequency ?? ""}>
                <option value="">One-off</option>
                <Options values={frequencies} />
              </select>
            </label>
            <label>
              Next review
              <input
                type="datetime-local"
                name="reviewDate"
                defaultValue={localDate(e.reviewDate)}
              />
            </label>
            <label>
              Checklist · one item per line
              <textarea
                name="checklist"
                defaultValue={e.reviewChecklist?.join("\n")}
              />
            </label>
          </fieldset>
        )}
        <button className="primary">Save changes</button>
      </form>
      <details>
        <summary>Create a container here</summary>
        <CreateContainer onCreated={(n) => setParent(n.id)} />
      </details>
      {e.status === "triage" && (
        <button
          className="primary"
          disabled={!parent}
          onClick={async () => {
            const n = containers.find((n) => n.id === parent)!;
            if (
              await update({
                parent: reference(n.kind, n.id),
                status: "backlog",
              })
            )
              close();
          }}
        >
          Clarify → Backlog
        </button>
      )}
      {e.kind === "action" && (
        <fieldset>
          <legend>Tags</legend>
          {nodes(w, "tag").map((t) => {
            const membership = nodes(w, "tagMembership").filter(
              (m) => m.actionID === e.id && m.tagID === t.id,
            );
            return (
              <label className="check" key={t.id}>
                <input
                  type="checkbox"
                  checked={!!membership.length}
                  onChange={() =>
                    commit((s) =>
                      membership.length
                        ? membership.flatMap((m) =>
                            deleteMutations(s.author, m, s.world),
                          )
                        : [
                            create(s.author, "tagMembership", {
                              actionID: e.id,
                              tagID: t.id,
                            }),
                          ],
                    )
                  }
                />
                {t.name}
              </label>
            );
          })}
          <form
            className="inline"
            onSubmit={async (ev) => {
              ev.preventDefault();
              const form = ev.currentTarget;
              const name = String(new FormData(form).get("tag")).trim();
              if (
                await commit((s) => {
                  const m = create(s.author, "tag", { name, coefficient: 0 });
                  return [
                    m,
                    create(s.author, "tagMembership", {
                      actionID: e.id,
                      tagID: m.entityID,
                    }),
                  ];
                })
              )
                form.reset();
            }}
          >
            <input
              name="tag"
              aria-label="New tag"
              required
              placeholder="New tag"
            />
            <button>Add tag</button>
          </form>
        </fieldset>
      )}
      <details>
        <summary>Relationships</summary>
        <ul className="plain">
          {nodes(w)
            .filter(
              (n) => n.from && (refID(n.from) === e.id || refID(n.to) === e.id),
            )
            .map((l) => {
              const other = nodes(w).find(
                (n) =>
                  n.id ===
                  (refID(l.from) === e.id ? refID(l.to) : refID(l.from)),
              );
              return (
                <li key={l.id}>
                  <button
                    disabled={!other}
                    onClick={() => other && select(other)}
                  >
                    {l.kind === "relatesToLink"
                      ? "Related to"
                      : refID(l.from) === e.id
                        ? "Blocks"
                        : "Blocked by"}{" "}
                    {other ? title(other) : "Deleted item"}
                  </button>
                  <button
                    onClick={() =>
                      commit((s) => deleteMutations(s.author, l, s.world))
                    }
                    aria-label="Remove relationship"
                  >
                    ×
                  </button>
                </li>
              );
            })}
        </ul>
        <form
          onSubmit={async (ev) => {
            ev.preventDefault();
            const data = new FormData(ev.currentTarget);
            const target = nodes(w).find((n) => n.id === data.get("target"));
            if (target)
              await commit((s) => [
                create(
                  s.author,
                  e.kind === "area"
                    ? "relatesToLink"
                    : (linkKind as "blocksLink" | "relatesToLink"),
                  {
                    from: reference(e.kind, e.id),
                    to: reference(target.kind, target.id),
                  },
                ),
              ]);
          }}
        >
          <label>
            Relationship
            <select
              value={e.kind === "area" ? "relatesToLink" : linkKind}
              onChange={(ev) => setLinkKind(ev.target.value)}
            >
              {e.kind !== "area" && <option value="blocksLink">Blocks</option>}
              <option value="relatesToLink">Related to</option>
            </select>
          </label>
          <label>
            Target
            <select name="target" required>
              <option value="">Choose item</option>
              {nodes(w)
                .filter(
                  (n) =>
                    n.id !== e.id &&
                    (["action", "project"].includes(n.kind) ||
                      ((linkKind === "relatesToLink" || e.kind === "area") &&
                        n.kind === "area")),
                )
                .map((n) => (
                  <option key={n.id} value={n.id}>
                    {label(n.kind)} · {title(n)}
                  </option>
                ))}
            </select>
          </label>
          <button>Add relationship</button>
        </form>
      </details>
      {e.kind !== "action" && (
        <>
          <p>
            {children.length} descendants ·{" "}
            {children.filter((n) => n.kind === "action" && !terminal(n)).length}{" "}
            unfinished actions
          </p>
          <button
            onClick={() =>
              update({ reviewDate: nextReview(e.reviewFrequency, now) })
            }
          >
            Mark reviewed
          </button>
          <details>
            <summary>Contents</summary>
            {children.map((n) => (
              <button className="child" key={n.id} onClick={() => select(n)}>
                {label(n.kind)} · {title(n)}
              </button>
            ))}
          </details>
          <button onClick={() => setConfirm("resolve")}>
            Resolve all as done
          </button>
          <button onClick={() => setConfirm("cancel")}>
            Cancel all unfinished work
          </button>
        </>
      )}
      {e.kind !== "area" && (
        <button onClick={() => setConfirm("convert")}>
          Convert to {e.kind === "action" ? "project" : "action"}
        </button>
      )}
      <button className="danger" onClick={() => setConfirm("delete")}>
        Delete {label(e.kind).toLowerCase()}
      </button>
      {confirm && (
        <Modal
          title={
            confirm === "delete"
              ? "Permanently delete?"
              : confirm === "convert"
                ? "Change item kind?"
                : "Resolve descendants?"
          }
          close={() => setConfirm(null)}
        >
          <p>
            {confirm === "delete"
              ? `This deletes “${title(e)}”, ${children.length} descendants and their links on all synced devices. Export a backup in Settings first if needed.`
              : confirm === "convert"
                ? "The UUID and common fields survive. Priority, energy and review settings are cleared. Tags and relationship endpoints are retained as in native clients; action tags return if converted back. Projects must have no children to become actions. Inbox and backlog actions become On hold projects."
                : `Update ${children.filter((n) => !terminal(n)).length} unfinished descendants and this container. Completed work is left unchanged.`}
          </p>
          <div className="inline">
            <button onClick={() => setConfirm(null)}>Keep unchanged</button>
            <button
              className="danger"
              onClick={async () => {
                if (
                  await commit((s) =>
                    confirm === "delete"
                      ? deleteMutations(s.author, e, s.world)
                      : confirm === "convert"
                        ? conversionMutations(s.author, e)
                        : resolveMutations(
                            s.author,
                            e,
                            s.world,
                            confirm === "cancel",
                          ),
                  )
                )
                  close();
              }}
            >
              Confirm {confirm}
            </button>
          </div>
        </Modal>
      )}
    </dialog>
  );
}
