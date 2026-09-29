import { StrictMode, useCallback, useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  ancestors,
  create,
  defaultView,
  entityKey,
  nextReview,
  parentOf,
  setFields,
  terminal,
  type Entity,
  type View,
} from "@whatdo/core/workspace";
import {
  evaluate,
  exclusion,
  nodes,
  score,
  title,
} from "@whatdo/core/behavior";
import {
  changes,
  currentSyncMessage,
  exportPreservedData,
  initialize,
  sync,
  syncChanges,
  transaction,
  write,
  type Snapshot,
} from "./store";
import {
  dateValue,
  Empty,
  Icon,
  label,
  localDate,
  Options,
  urgencyHeat,
  useWorkspace,
  WorkspaceContext,
  type Commit,
} from "./ui";
import { CreateContainer, Inspector } from "./Inspector";
import { NamedItems, Settings } from "./Settings";
import { ViewEditor } from "./ViewEditor";
import { registerPWA } from "./pwa";
import { runReminderScan } from "./reminders";
import "./style.css";

const destinations = [
  "engage",
  "inbox",
  "planning",
  "review",
  "tags",
  "settings",
] as const;
function route() {
  const [page, id] = location.hash.slice(1).split("/");
  const sharedCapture = ["text", "title", "url"].some((key) =>
    new URLSearchParams(location.search).has(key),
  );
  return {
    page: sharedCapture
      ? "inbox"
      : (destinations.find((destination) => destination === page) ?? "engage"),
    id,
  };
}
function routeWithInspectorHistory() {
  const next = route();
  if (next.id && !history.state?.whatdoInspector) {
    history.replaceState(null, "", `#${next.page}`);
    history.pushState(
      { whatdoInspector: true },
      "",
      `#${next.page}/${next.id}`,
    );
  }
  return next;
}
function App() {
  const [snapshot, setSnapshot] = useState<Snapshot>();
  const [error, setError] = useState("");
  const [syncError, setSyncError] = useState("");
  const [syncStatus, setSyncStatus] = useState(currentSyncMessage);
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const [needsLogin, setNeedsLogin] = useState(false);
  const [now, setNow] = useState(new Date());
  const reminderScanRunning = useRef(false);
  const syncFailed = useRef(false);
  const [locationState, setLocation] = useState(route);
  const [selected, setSelected] = useState<string | null>(route().id ?? null);
  const [capture, setCapture] = useState(
    new URLSearchParams(location.search).has("text") ||
      new URLSearchParams(location.search).has("title") ||
      new URLSearchParams(location.search).has("url"),
  );
  const [online, setOnline] = useState(navigator.onLine);
  const [update, setUpdate] = useState(false);
  const closeInspector = useCallback(() => {
    const current = route();
    setSelected(null);
    if (history.state?.whatdoInspector) history.back();
    else history.replaceState(null, "", `#${current.page}`);
  }, []);
  const refresh = useCallback(() => {
    void transaction()
      .then(setSnapshot)
      .catch((e) => setError(String(e)));
  }, []);
  const synchronize = useCallback(async () => {
    setBusy(true);
    try {
      await sync();
      syncFailed.current = false;
      setNeedsLogin(false);
      setSyncError("");
      setMessage("Up to date");
    } catch (e) {
      if (e instanceof DOMException && e.name === "AbortError") return;
      syncFailed.current = true;
      setNeedsLogin(e instanceof Error && e.cause === 401);
      setMessage("Sync paused — local edits are safe");
      setSyncError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  }, []);
  useEffect(() => {
    void initialize()
      .then((s) => {
        setSnapshot(s);
        void synchronize();
      })
      .catch((e) => setError(String(e)));
    changes.addEventListener("change", refresh);
    const refreshSyncStatus = () => setSyncStatus(currentSyncMessage());
    syncChanges.addEventListener("change", refreshSyncStatus);
    const timer = setInterval(() => {
      setNow(new Date());
      if (navigator.onLine && !syncFailed.current) void synchronize();
    }, 60000);
    const onOnline = () => {
      setOnline(navigator.onLine);
      if (navigator.onLine) void synchronize();
    };
    const hash = () => {
      const next = routeWithInspectorHistory();
      setLocation(next);
      setSelected(next.id ?? null);
    };
    hash();
    const key = (e: KeyboardEvent) => {
      // A modal owns Escape and focus; do not dismiss the inspector behind it.
      if (document.querySelector("dialog:modal")) return;
      if (
        (e.ctrlKey || e.metaKey) &&
        e.shiftKey &&
        e.key.toLowerCase() === "k"
      ) {
        e.preventDefault();
        setCapture(true);
        setSelected(null);
        history.replaceState(
          null,
          "",
          `${location.pathname}${location.search}#inbox`,
        );
        setLocation(route());
      }
      if (e.key === "Escape" && route().id) closeInspector();
    };
    const updateAvailable = () => setUpdate(true);
    const resume = () => {
      if (document.visibilityState === "visible") setNow(new Date());
    };
    window.addEventListener("online", onOnline);
    window.addEventListener("offline", onOnline);
    window.addEventListener("hashchange", hash);
    window.addEventListener("keydown", key);
    window.addEventListener("pwa-update-available", updateAvailable);
    document.addEventListener("visibilitychange", resume);
    return () => {
      changes.removeEventListener("change", refresh);
      syncChanges.removeEventListener("change", refreshSyncStatus);
      clearInterval(timer);
      window.removeEventListener("online", onOnline);
      window.removeEventListener("offline", onOnline);
      window.removeEventListener("hashchange", hash);
      window.removeEventListener("keydown", key);
      window.removeEventListener("pwa-update-available", updateAvailable);
      document.removeEventListener("visibilitychange", resume);
    };
  }, [closeInspector, refresh, synchronize]);
  useEffect(() => {
    if (
      !snapshot?.reminders ||
      reminderScanRunning.current ||
      !("Notification" in window) ||
      Notification.permission !== "granted"
    )
      return;
    reminderScanRunning.current = true;
    void (async () => {
      await runReminderScan(async (events) => {
        const registration = await navigator.serviceWorker?.getRegistration();
        const body = events
          .map((event) => `${event.title} — ${event.body}`)
          .join(" · ");
        if (registration)
          await registration.showNotification("WhatDo · work needs attention", {
            body,
            tag: `whatdo-due:${events[0].id}`,
          });
        else
          new Notification("WhatDo · work needs attention", {
            body,
            tag: `whatdo-due:${events[0].id}`,
          });
      });
    })()
      .catch((e) => setError(`Reminder failed: ${String(e)}`))
      .finally(() => (reminderScanRunning.current = false));
  }, [snapshot, now]);
  const commit: Commit = async (build) => {
    try {
      await write(build);
      setError("");
      setMessage("Saved on this device");
      if (navigator.onLine) void synchronize();
      return true;
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
      return false;
    }
  };
  const select = (e: Entity | null) => {
    if (!e) {
      closeInspector();
      return;
    }
    const key = entityKey(e.kind, e.id);
    setSelected(key);
    history[history.state?.whatdoInspector ? "replaceState" : "pushState"](
      { whatdoInspector: true },
      "",
      `#${locationState.page}/${key}`,
    );
  };
  const openCapture = () => {
    setCapture(true);
    setSelected(null);
    if (locationState.page !== "inbox") {
      history.replaceState(
        null,
        "",
        `${location.pathname}${location.search}#inbox`,
      );
      setLocation(route());
    }
  };
  const entity =
    snapshot && selected ? snapshot.world.entities[selected] : undefined;
  if (!snapshot)
    return (
      <main className="startup">
        <h1>WhatDo</h1>
        {error ? (
          <>
            <p role="alert">{error}</p>
            <button onClick={() => location.reload()}>
              Retry opening local workspace
            </button>
            <button onClick={() => exportPreservedData()}>
              Export preserved local data
            </button>
          </>
        ) : (
          <p role="status">Opening your local workspace…</p>
        )}
      </main>
    );
  const inbox = nodes(snapshot.world, "action").filter(
    (e) => e.status === "triage",
  ).length;
  const reviews = nodes(snapshot.world).filter(
    (e) => e.reviewDate && !terminal(e) && Date.parse(e.reviewDate) <= +now,
  ).length;
  return (
    <WorkspaceContext value={{ snapshot, commit, select, now, error }}>
      <a className="skip" href="#content">
        Skip to content
      </a>
      <div className={`app ${entity ? "with-inspector" : ""}`}>
        <nav className="sidebar" aria-label="Main navigation">
          <a className="brand" href="#engage">
            <img src="/icons/logomark.svg" width="28" height="28" alt="" />
            WhatDo
          </a>
          <button className="capture primary" onClick={openCapture}>
            ＋ Capture <kbd>⇧⌘K</kbd>
          </button>
          <p className="eyebrow nav-label">Views</p>
          {destinations.map((page) => (
            <a
              key={page}
              href={`#${page}`}
              aria-current={locationState.page === page ? "page" : undefined}
            >
              <Icon name={page} />
              {label(page)}
              {page === "inbox" && !!inbox && <b>{inbox}</b>}
              {page === "review" && !!reviews && <b>{reviews}</b>}
            </a>
          ))}
          <div className="sidebar-areas">
            <p className="eyebrow nav-label">Areas</p>
            {nodes(snapshot.world, "area")
              .filter((e) => !terminal(e))
              .map((area) => (
                <a
                  key={area.id}
                  href={`#planning/${entityKey(area.kind, area.id)}`}
                  aria-current={
                    selected === entityKey(area.kind, area.id)
                      ? "page"
                      : undefined
                  }
                >
                  <Icon name="area" />
                  <span>{title(area)}</span>
                </a>
              ))}
            {!nodes(snapshot.world, "area").some((e) => !terminal(e)) && (
              <a href="#planning">
                <Icon name="area" />
                Create an area
              </a>
            )}
          </div>
          <div className="sidebar-foot">
            <span className={`dot ${online ? "" : "offline"}`} />
            {online ? "Local-first workspace" : "Offline · keep working"}
            <small>Capture → Clarify → Engage</small>
          </div>
        </nav>
        <div className="workspace">
          <header className="topbar">
            <div className="workspace-path">
              <Icon name={locationState.page} />
              <strong>{label(locationState.page)}</strong>
              <span className="path-divider">/</span>
              <span>Workspace</span>
            </div>
            <span className="today">
              {now.toLocaleDateString(undefined, {
                weekday: "long",
                month: "long",
                day: "numeric",
              })}
            </span>
            <button disabled={busy || !online} onClick={() => synchronize()}>
              {busy
                ? "Syncing…"
                : snapshot.pending.length
                  ? `Sync · ${snapshot.pending.length} pending`
                  : "↻ Sync now"}
            </button>
          </header>
          <div className="statusbar" role="status">
            {!online
              ? "Offline. Edits are saved on this device and will sync when reconnected."
              : syncStatus || message}
            {needsLogin && (
              <a href="/oauth2/start?rd=%2F"> · Sign in with GitHub</a>
            )}
            {snapshot.rejected.length > 0 && (
              <a href="#settings">
                {" "}
                · {snapshot.rejected.length} rejected edits need attention
              </a>
            )}
          </div>
          {error && (
            <div className="error" role="alert">
              <span>{error}</span>
              <button onClick={() => setError("")} aria-label="Dismiss error">
                ×
              </button>
            </div>
          )}
          {syncError && (
            <div className="error" role="alert">
              <span>{syncError}</span>
              <button
                onClick={() => setSyncError("")}
                aria-label="Dismiss sync error"
              >
                ×
              </button>
            </div>
          )}
          {update && (
            <p className="notice">
              An update is ready. Finish and save edits, then close all WhatDo
              tabs and reopen to update safely.
            </p>
          )}
          <main id="content">
            <div className="page-heading">
              <div>
                <h1>{label(locationState.page)}</h1>
              </div>
              {locationState.page === "inbox" && (
                <button className="primary" onClick={openCapture}>
                  ＋ Capture
                </button>
              )}
            </div>
            {locationState.page === "engage" && <Engage />}
            {locationState.page === "inbox" && (
              <Inbox
                capture={capture}
                closeCapture={() => {
                  setCapture(false);
                  if (location.search)
                    history.replaceState(
                      null,
                      "",
                      location.pathname + location.hash,
                    );
                }}
              />
            )}
            {locationState.page === "planning" && <Planning />}
            {locationState.page === "review" && <Review />}
            {locationState.page === "tags" && (
              <>
                <p className="intro">
                  Contexts that connect work across projects. Their coefficients
                  add to urgency.
                </p>
                <NamedItems kind="tag" />
              </>
            )}
            {locationState.page === "settings" && <Settings />}
          </main>
        </div>
        {entity && (
          <Inspector
            key={entityKey(entity.kind, entity.id)}
            entity={entity}
            close={() => select(null)}
          />
        )}
      </div>
    </WorkspaceContext>
  );
}
function Capture({ close }: { close: () => void }) {
  const { commit } = useWorkspace();
  const params = new URLSearchParams(location.search);
  const shared = ["text", "title", "url"].some((key) => params.has(key));
  const sharedNotes = [params.get("text"), params.get("url")]
    .filter(Boolean)
    .join("\n");
  const [draft, setDraft] = useState(
    () =>
      params.get("title")?.trim() ||
      (!shared ? sessionStorage.getItem("capture-draft") : "") ||
      "",
  );
  const [saving, setSaving] = useState(false);
  const finish = async (form: HTMLFormElement) => {
    if (saving) return;
    const data = new FormData(form);
    setSaving(true);
    const title = draft.trim();
    if (
      title &&
      (await commit((s) => [
        create(s.author, "action", {
          title,
          notes: data.get("notes") || null,
          status: "triage",
          priority: "none",
          dueDate: dateValue(data.get("dueDate")),
          deferDate: dateValue(data.get("deferDate")),
        }),
      ]))
    ) {
      sessionStorage.removeItem("capture-draft");
      sessionStorage.removeItem("capture-notes-draft");
      if (location.search)
        history.replaceState(null, "", location.pathname + location.hash);
      close();
    }
    setSaving(false);
  };
  return (
    <section className="inline-capture" aria-label="Capture to inbox">
      <form
        onSubmit={(e) => {
          e.preventDefault();
          void finish(e.currentTarget);
        }}
        onKeyDown={(e) => {
          if (e.key === "Escape") {
            e.preventDefault();
            e.stopPropagation();
            close();
          } else if (e.key === "Enter" && e.metaKey) {
            e.preventDefault();
            e.currentTarget.requestSubmit();
          }
        }}
      >
        <div className="capture-line">
          <span className="capture-checkbox" aria-hidden="true" />
          <textarea
            autoFocus
            aria-label="What’s on your mind?"
            required
            value={draft}
            onChange={(e) => {
              setDraft(e.target.value);
              sessionStorage.setItem("capture-draft", e.target.value);
            }}
            placeholder="An idea, a task, something to remember…"
            rows={2}
          />
        </div>
        <details>
          <summary>Add details</summary>
          <label>
            Notes
            <textarea
              name="notes"
              rows={4}
              defaultValue={
                shared
                  ? sharedNotes
                  : (sessionStorage.getItem("capture-notes-draft") ?? "")
              }
              onChange={(event) =>
                sessionStorage.setItem(
                  "capture-notes-draft",
                  event.target.value,
                )
              }
            />
          </label>
          <div className="capture-details">
            <label>
              Due date
              <input type="datetime-local" name="dueDate" />
            </label>
            <label>
              Defer until
              <input type="datetime-local" name="deferDate" />
            </label>
          </div>
        </details>
        <div className="inline">
          <button className="primary" disabled={saving || !draft.trim()}>
            {saving ? (
              "Saving…"
            ) : (
              <>
                Add to inbox <kbd aria-hidden="true">⌘↵</kbd>
              </>
            )}
          </button>
        </div>
      </form>
    </section>
  );
}
function ActionRow({ entity: e }: { entity: Entity }) {
  const { snapshot, commit, select, now } = useWorkspace();
  const w = snapshot.world;
  const reason = exclusion(e, w, now);
  const value = score(e, w, now);
  return (
    <article className={`action-row ${terminal(e) ? "terminal" : ""}`}>
      <button
        className="completion"
        disabled={terminal(e)}
        aria-label={`Complete ${title(e)}`}
        onClick={() =>
          commit((s) => [setFields(s.author, e, { status: "done" })])
        }
      >
        <span aria-hidden="true">{terminal(e) ? "✓" : ""}</span>
      </button>
      <button className="row-main" onClick={() => select(e)}>
        <strong>{e.title}</strong>
        <span>
          <Icon name="area" /> {parentOf(e, w)?.title ?? "Inbox"} ·{" "}
          <em className={`state state-${e.status}`}>{label(e.status!)}</em>
          {e.timeAvailable != null &&
            ` · ${Math.round(e.timeAvailable / 60)} min`}
          {reason && ` · ${reason}`}
        </span>
      </button>
      {e.dueDate && (
        <time
          className={Date.parse(e.dueDate) < +now ? "overdue" : ""}
          dateTime={e.dueDate}
        >
          {new Date(e.dueDate).toLocaleDateString(undefined, {
            month: "short",
            day: "numeric",
          })}
        </time>
      )}
      <button
        className={`score heat-${urgencyHeat(value)}`}
        onClick={() => select(e)}
        aria-label={`Urgency ${value.toFixed(1)} for ${e.title}`}
      >
        {value.toFixed(1)}
        <span className="heat-bar" aria-hidden="true">
          <i style={{ width: `${Math.min(100, Math.max(0, value * 2))}%` }} />
        </span>
      </button>
    </article>
  );
}
function Engage() {
  const { snapshot, now } = useWorkspace();
  const presets = nodes(snapshot.world, "preset").sort(
    (a, b) => a.sortIndex! - b.sortIndex!,
  );
  const [active, setActive] = useState(
    () =>
      localStorage.getItem("active-preset") ??
      "00000000-0000-0000-0000-00000000700D",
  );
  const [draft, setDraft] = useState<View>();
  const [search, setSearch] = useState("");
  const preset = presets.find((p) => p.id === active);
  const view = draft ?? preset?.view ?? defaultView;
  const result = evaluate(view, snapshot.world, now);
  const change = (id: string) => {
    setActive(id);
    setDraft(undefined);
    localStorage.setItem("active-preset", id);
  };
  return (
    <>
      <p className="intro">
        Your next actions, ordered by what needs you most.
      </p>
      <div className="pills" aria-label="Saved views">
        <button aria-pressed={!active} onClick={() => change("")}>
          All available
        </button>
        {presets.map((p) => (
          <button
            key={p.id}
            aria-pressed={p.id === active}
            onClick={() => change(p.id)}
          >
            {p.name}
          </button>
        ))}
      </div>
      <div className="view-tools">
        <ViewEditor
          key={active}
          preset={preset}
          view={view}
          onChange={setDraft}
          onSelect={change}
        />
        <label className="search">
          <span className="sr-only">Find in this view</span>
          <Icon name="search" />
          <input
            type="search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Search actions…"
          />
        </label>
      </div>
      <div className="list-heading">
        <span>
          {draft ? "Unsaved view · " : ""}
          {result.count} actions · {result.matched} matched
        </span>
        <span>Urgency</span>
      </div>
      {result.count === 0 ? (
        <Empty title="A little breathing room">
          Nothing matches this view. Capture something new, clarify your inbox,
          or check Planning for work that is on hold, blocked or deferred.
        </Empty>
      ) : (
        [...result.groups].map(([group, actions]) => (
          <section key={group}>
            {group && <h2 className="group-title">{group}</h2>}
            {actions
              .filter((e) =>
                title(e).toLowerCase().includes(search.toLowerCase()),
              )
              .map((e) => (
                <ActionRow key={e.id} entity={e} />
              ))}
          </section>
        ))
      )}
      {search &&
        ![...result.groups.values()]
          .flat()
          .some((e) =>
            title(e).toLowerCase().includes(search.toLowerCase()),
          ) && <p>No matching actions. Try a different search.</p>}
    </>
  );
}
function InboxRow({
  entity: e,
  expanded,
  expand,
  collapse,
}: {
  entity: Entity;
  expanded: boolean;
  expand: () => void;
  collapse: () => void;
}) {
  const { commit, select } = useWorkspace();
  const form = useRef<HTMLFormElement>(null);
  const saving = useRef(false);
  const [titleDraft, setTitleDraft] = useState(e.title ?? "");
  const finish = async (after?: () => void) => {
    if (saving.current || !form.current?.reportValidity()) return;
    saving.current = true;
    const data = new FormData(form.current);
    const changes = {
      title: titleDraft.trim(),
      priority: data.get("priority"),
      dueDate: dateValue(data.get("dueDate")),
      deferDate: dateValue(data.get("deferDate")),
    };
    const changed = Object.fromEntries(
      Object.entries(changes).filter(([key, value]) => {
        const previous = e[key as keyof Entity] ?? null;
        return ["dueDate", "deferDate"].includes(key)
          ? localDate(previous as string | null) !==
              localDate(value as string | null)
          : previous !== value;
      }),
    );
    if (
      !Object.keys(changed).length ||
      (await commit((s) => [
        setFields(
          s.author,
          s.world.entities[entityKey("action", e.id)] ?? e,
          changed,
        ),
      ]))
    ) {
      collapse();
      after?.();
    }
    saving.current = false;
  };
  useEffect(() => {
    if (!expanded) return;
    const away = (event: PointerEvent) => {
      if (!form.current?.contains(event.target as Node)) void finish();
    };
    document.addEventListener("pointerdown", away);
    return () => document.removeEventListener("pointerdown", away);
  });
  if (!expanded)
    return (
      <article className="action-row inbox-row">
        <button
          className="completion"
          aria-label={`Complete ${title(e)}`}
          onClick={() =>
            commit((s) => [setFields(s.author, e, { status: "done" })])
          }
        >
          <span aria-hidden="true" />
        </button>
        <button
          className="row-main"
          onClick={expand}
          aria-expanded="false"
          data-inspector-return={entityKey(e.kind, e.id)}
        >
          <strong>{e.title}</strong>
          <span>
            <em className="state state-triage">Inbox</em>
            {e.dueDate && ` · Due ${new Date(e.dueDate).toLocaleDateString()}`}
          </span>
        </button>
      </article>
    );
  return (
    <article className="inbox-row expanded">
      <form
        ref={form}
        onSubmit={(event) => {
          event.preventDefault();
          void finish();
        }}
        onKeyDown={(event) => {
          if (event.key === "Escape") {
            event.preventDefault();
            event.stopPropagation();
            void finish();
          }
        }}
      >
        <div className="inbox-title">
          <span className="capture-checkbox" aria-hidden="true" />
          <label>
            <span className="sr-only">Title</span>
            <input
              autoFocus
              required
              value={titleDraft}
              onChange={(event) => setTitleDraft(event.target.value)}
            />
          </label>
        </div>
        <div className="inbox-fields">
          <label>
            Priority
            <select name="priority" defaultValue={e.priority}>
              <Options values={["none", "low", "medium", "high"]} />
            </select>
          </label>
          <label>
            Due date
            <input
              type="datetime-local"
              name="dueDate"
              defaultValue={localDate(e.dueDate)}
            />
          </label>
          <label>
            Available from
            <input
              type="datetime-local"
              name="deferDate"
              defaultValue={localDate(e.deferDate)}
            />
          </label>
        </div>
        <div className="inbox-row-foot">
          <p className="hint">
            Return, Escape, or click away to save and close.
          </p>
          <button type="button" onClick={() => void finish(() => select(e))}>
            More details…
          </button>
        </div>
      </form>
    </article>
  );
}
function Inbox({
  capture,
  closeCapture,
}: {
  capture: boolean;
  closeCapture: () => void;
}) {
  const { snapshot, select } = useWorkspace();
  const [editing, setEditing] = useState<string | null>(null);
  const actions = nodes(snapshot.world, "action").filter(
    (e) => e.status === "triage",
  );
  return (
    <>
      <p className="intro">
        A safe place for loose ends. Give each one a home and a next step.
      </p>
      {capture && <Capture close={closeCapture} />}
      {actions.length ? (
        <>
          <button className="primary" onClick={() => select(actions[0])}>
            Clarify oldest · {actions.length} remaining
          </button>
          {actions.map((e) => (
            <InboxRow
              key={e.id}
              entity={e}
              expanded={editing === e.id}
              expand={() => setEditing(e.id)}
              collapse={() =>
                setEditing((current) => (current === e.id ? null : current))
              }
            />
          ))}
        </>
      ) : (
        <Empty title="Your inbox is clear">
          Capture ideas as they arrive. You don’t need to organize them yet.
        </Empty>
      )}
    </>
  );
}
function Planning() {
  const { snapshot, select, now } = useWorkspace();
  const [search, setSearch] = useState("");
  const [filter, setFilter] = useState("all");
  const [expanded, setExpanded] = useState(true);
  const w = snapshot.world;
  const all = nodes(w).filter((e) =>
    ["action", "project", "area"].includes(e.kind),
  );
  const matches = (e: Entity) =>
    title(e).toLowerCase().includes(search.toLowerCase()) &&
    (filter === "available"
      ? e.kind === "action" && e.status === "toDo" && !exclusion(e, w, now)
      : filter === "all" || filter === "unfinished"
        ? !terminal(e) || filter === "all"
        : terminal(e));
  const shown = all.filter(
    (e) =>
      matches(e) ||
      all.some((n) => matches(n) && ancestors(n, w).some((a) => a.id === e.id)),
  );
  const branch = (parent?: Entity, seen: string[] = []): React.ReactNode =>
    shown
      .filter((e) =>
        parent ? parentOf(e, w)?.id === parent.id : !parentOf(e, w),
      )
      .sort((a, b) => title(a).localeCompare(title(b)))
      .map((e) =>
        e.kind === "action" ? (
          <ActionRow key={e.id} entity={e} />
        ) : seen.includes(e.id) ? null : (
          <details
            className="tree"
            key={`${e.id}:${expanded}`}
            open={expanded || !!search}
          >
            <summary>
              <span className="kind">{e.kind === "area" ? "▱" : "▸"}</span>
              <button
                onClick={(ev) => {
                  ev.preventDefault();
                  select(e);
                }}
              >
                {e.title}
              </button>
              <span className="badge">{label(e.status!)}</span>
            </summary>
            <div className="tree-children">
              {branch(e, [...seen, e.id])}
              <button className="child" onClick={() => select(e)}>
                Manage {e.kind} →
              </button>
            </div>
          </details>
        ),
      );
  return (
    <>
      <p className="intro">
        The whole picture. Paused, blocked, deferred and finished work stays
        here.
      </p>
      <details>
        <summary>＋ New area or project</summary>
        <CreateContainer onCreated={select} />
      </details>
      <div className="toolbar">
        <label>
          Search
          <input
            type="search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
          />
        </label>
        <label>
          Show
          <select value={filter} onChange={(e) => setFilter(e.target.value)}>
            <option value="all">All work</option>
            <option value="available">Available</option>
            <option value="unfinished">Unfinished</option>
            <option value="finished">Finished</option>
          </select>
        </label>
        <button onClick={() => setExpanded(!expanded)}>
          {expanded ? "Collapse all" : "Expand all"}
        </button>
      </div>
      {shown.length ? (
        branch()
      ) : (
        <Empty title="Give your work a home">
          Create an area for an ongoing responsibility, or a project for a
          finishable outcome. Projects begin On hold.
        </Empty>
      )}
    </>
  );
}
function Review() {
  const { snapshot, commit, select, now } = useWorkspace();
  const [tab, setTab] = useState("due");
  const [session, setSession] = useState<string[] | null>(null);
  const [index, setIndex] = useState(0);
  const [checked, setChecked] = useState<number[]>([]);
  const all = nodes(snapshot.world).filter(
    (e) => ["area", "project"].includes(e.kind) && !terminal(e),
  );
  const due = all
    .filter((e) => e.reviewDate && Date.parse(e.reviewDate) <= +now)
    .sort((a, b) => a.reviewDate!.localeCompare(b.reviewDate!));
  const upcoming = all.filter(
    (e) => e.reviewDate && Date.parse(e.reviewDate) > +now,
  );
  const unscheduled = all.filter((e) => !e.reviewDate);
  const list =
    tab === "due" ? due : tab === "upcoming" ? upcoming : unscheduled;
  const current = session
    ? all.find((e) => e.id === session[index])
    : undefined;
  const advance = () => {
    setIndex(index + 1);
    setChecked([]);
  };
  const mark = (e: Entity) =>
    commit((s) => [
      setFields(s.author, e, {
        reviewDate: nextReview(e.reviewFrequency, now),
      }),
    ]);
  return (
    <>
      <p className="intro">
        Step back, reconnect with your commitments, and trust your system.
      </p>
      <div className="pills">
        {[
          ["due", due],
          ["upcoming", upcoming],
          ["unscheduled", unscheduled],
        ].map(([key, items]) => (
          <button
            key={String(key)}
            aria-pressed={tab === key}
            onClick={() => setTab(String(key))}
          >
            {label(String(key))} · {items.length}
          </button>
        ))}
      </div>
      <button
        className="primary"
        disabled={!due.length}
        onClick={() => {
          setSession(due.map((e) => e.id));
          setIndex(0);
          setChecked([]);
        }}
      >
        Start review · {due.length} due
      </button>
      {session && (
        <section className="review-session">
          <p className="eyebrow">
            Review session · {Math.min(index + 1, session.length)} /{" "}
            {session.length}
          </p>
          {index >= session.length ? (
            <>
              <h2>Review complete</h2>
              <p>
                Skipped items stay due. Everything marked reviewed has its next
                date set.
              </p>
              <button onClick={() => setSession(null)}>Finish session</button>
            </>
          ) : current ? (
            <>
              <h2>{current.title}</h2>
              <p>
                {current.reviewFrequency
                  ? `Repeats ${current.reviewFrequency}`
                  : "One-off review"}
              </p>
              {(current.reviewChecklist ?? []).map((text, i) => (
                <label key={i} className="check">
                  <input
                    type="checkbox"
                    checked={checked.includes(i)}
                    onChange={() =>
                      setChecked(
                        checked.includes(i)
                          ? checked.filter((n) => n !== i)
                          : [...checked, i],
                      )
                    }
                  />
                  {text}
                </label>
              ))}
              <div className="inline">
                <button onClick={() => select(current)}>
                  Inspect contents
                </button>
                <button onClick={advance}>Skip for now</button>
                <button
                  className="primary"
                  onClick={async () => {
                    if (await mark(current)) advance();
                  }}
                >
                  Mark reviewed & next
                </button>
                <button onClick={() => setSession(null)}>End session</button>
              </div>
            </>
          ) : (
            <>
              <p>This item was resolved or deleted elsewhere.</p>
              <button onClick={advance}>Continue</button>
            </>
          )}
        </section>
      )}
      {!list.length ? (
        <Empty
          title={tab === "due" ? "You’re all caught up" : "Nothing here yet"}
        >
          Set a review date and checklist in any area or project’s details.
        </Empty>
      ) : (
        list.map((e) => (
          <article className="review-row" key={e.id}>
            <button className="row-main" onClick={() => select(e)}>
              <strong>{e.title}</strong>
              <span>
                {label(e.kind)} ·{" "}
                {e.reviewDate
                  ? new Date(e.reviewDate).toLocaleDateString()
                  : "No review date"}{" "}
                · {e.reviewFrequency ?? "One-off"}
              </span>
            </button>
            <button onClick={() => mark(e)}>Mark reviewed</button>
          </article>
        ))
      )}
    </>
  );
}
if (import.meta.env.PROD) registerPWA();
createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);
