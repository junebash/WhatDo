# WhatDo — Product Requirements Document

> **Status:** Active product requirements, updated for the TypeScript/PWA direction on 2026-09-06.
> Sections describe the intended v0.5 behavior; current implementation and limitations are tracked
> in [`PROJECT-READINESS.md`](../PROJECT-READINESS.md). **Version baseline:** This PRD specifies
> **v0.5 (MVP)** unless a feature is explicitly tagged for a later version.

---

## 1. Executive Summary

**WhatDo** is an installable GTD progressive web app that bolts a deterministic, _explainable_ urgency engine onto a rigorous GTD structure. It targets a single failure mode of conventional GTD tools: the **engage step is deliberately vague** ("pick a next action by context, time, energy, and intuition"), which for an analysis-paralysis-prone mind turns into freeze. WhatDo answers "what do I do right now?" with one defensible, traceable ranking. It pairs GTD's capture/clarify/organize discipline with a Taskwarrior-style urgency engine, a Linear-style status lifecycle, and an offline-first client reconciled through a server-authoritative sync model. MVP (v0.5) is a single-user TypeScript/PWA client with a Linux-capable Swift/Postgres backend; success means replacing the author's daily driver against the ten workflows in §13.

---

## 2. North Star Statement

> **WhatDo exists so that a planner can pour arbitrary structure and nuance into their system, and still have the world collapse to a single obvious next action the moment they sit down to work — without recomputing the path through the chaos in their head every time.**

Maximum expressive power at **planning** time is the cost paid so that at **engage** time the path is clear. The flexibility is deliberate; the clarity is the payoff.

---

## 3. Problem Statement

**Who experiences it.** People who run their lives on GTD and have a low tolerance for open-ended choice — for whom "many equally-valid next actions" is not freedom but paralysis.

**How they currently cope, and why it falls short.**

- **OmniFocus** — excellent capture and organization, but by design has _no opinion at engage_. No computed urgency, no custom fields, weak goal/area modeling. The user is left to rank in their head.
- **Taskwarrior** — a superb urgency engine, but weak GTD structure and no Apple-grade native UI.
- **Things / Reminders / Todoist** — opinionated and pleasant, but not built for this synthesis; their "priority" is a coarse manual flag, not a computed, inheritable, explainable ranking.

No existing tool closes the specific wound: **the vagueness of the engage step.** Each has a piece; none has the synthesis.

**The cost of leaving it unsolved.** Time and energy bled into re-deciding "what now?" at every sit-down. A capture/organize system that's trusted right up until the moment of action, then abandoned for a sticky note — because the system won't tell you the one thing, and your brain won't either. The practical result is an elaborate, well-maintained task system that you stop _using to actually choose work_.

---

## 4. Goals

1. **Answer "what now?" with one defensible action.** The engage view produces a deterministic, urgency-sorted list; the top item is a trustworthy answer, not a suggestion among equals.
2. **Make urgency traceable.** Every ranked action can show its work — the exact terms and inherited coefficients that produced its score. An untrusted engine is worse than none.
3. **Allow arbitrary planning complexity while forbidding nonsense.** The type system makes illegal structures (e.g. an action containing a goal) unrepresentable; the graph is a DAG with cycles rejected at creation and reconcile.
4. **Be correct offline.** Optimistic offline mutations on every client, reconciled against a server-ordered, append-only mutation log, with no data loss under concurrent offline edits.
5. **Capture without friction.** Nothing is lost between thought and inbox; quick-capture is first-class, available everywhere, and built early.
6. **Stay out of the way.** No methodology lectures, no forced prioritization ceremony, no unsolicited nagging. Lay out the tools; let them be picked up as needed. Reminders happen only when the user asks for them.
7. **Success criterion (MVP):** the author can manage their daily tasks out of WhatDo and fully replace OmniFocus, verified against the ten-workflow acceptance checklist in §13. This is the bar v0.5 must clear.

---

## 5. Non-Goals

**Product-level:**

- **Not a methodology teacher.** No "let me show you how to GTD" walkthroughs anywhere — not at review, not at onboarding.
- **Not a prioritization enforcer.** Urgency is computed and _explained_, never imposed as mandatory triage ceremony.
- **Not a nag.** **Notifications are user-triggered reminders only** (§8.9): WhatDo sends a notification _solely_ in response to a trigger the user attached to a specific item — a due / planned / defer date. WhatDo **never** sends unsolicited, engagement-driven, or guilt-based notifications: no "you haven't done much today," no streak-baiting, no "come back and check your list." The ban is on the _system initiating contact_, not on reminders the user asked for. Review is surfaced passively (badge + view), never pushed.
- **Not a multi-user / collaboration tool** (at MVP). Single user is v0.5; real accounts arrive at v1.0.

**Engine-level:**

- **Urgency is never user-editable** and never a stored, sync'd value. Users tune _coefficients_, not scores.
- **No untraceable urgency.** If the engine can't show why something ranked where it did, it doesn't ship.

---

## 6. User Personas

### Primary — "The Power Planner" (the author)

- **Who they are.** A senior software engineer who has run GTD for years, fluent in OmniFocus and conversant in Taskwarrior. Builds and maintains elaborate systems happily; the maintenance isn't the problem.
- **Key traits.** High tolerance for structural complexity at planning time; _low_ tolerance for open-ended choice at action time. Skeptical of opaque automation — will not trust a number they can't trace. Values local-first, plain-text-adjacent, composable tools that work across their devices. Prone to analysis paralysis precisely when options are many and equally valid.
- **Core needs.** A system expressive enough to model how their brain actually organizes work, that nonetheless resolves to a single obvious action on demand — and that shows its reasoning so the answer can be _trusted_ rather than re-litigated.
- **Pain points with alternatives.** OmniFocus won't choose. Taskwarrior chooses well but is ugly and structurally thin. The pleasant opinionated apps don't model the nuance and their "priority" is a blunt manual flag.

### Secondary — eventual market buyer _(deferred to v1.1)_

Intentionally **not characterized** in this PRD. The MVP is built for one user, honed with a fine-toothed comb; productization follows once the workflows are proven. Inventing a hypothetical buyer now would be premature and would risk diluting the MVP toward an unvalidated audience. A real persona will be authored when v1.1 market work begins. This sequencing is a deliberate risk-management choice — the #1 project risk is solo-author disengagement, so the build optimizes for _staying engaged_, not market-readiness.

---

## 7. Rough User Stories

_Intentionally rough — they define the_ what _and_ why_, not the_ how_. Design will decompose these._

**Capture & clarify**

- As the planner, I want to capture a thought into the inbox in one gesture — from a keyboard shortcut, a button on any screen, or a supported share target — so that nothing is lost between thought and system.
- As the planner, I want captured items to start in **Triage** (the inbox state) so that capture never forces premature organizing.
- As the planner, I want clarifying to mean **assigning a parent** (and optionally fields), which graduates the item out of Triage, so that organizing is a single clear step, not a ceremony.
- As the planner, I want to **convert a captured action into a project** when it turns out to be one, without losing its identity or links.

**Organize**

- As the planner, I want to nest areas, projects, and actions so that structure mirrors how I actually think.
- As the planner, I want every clarified action/project to have exactly one container (and a one-off action to live in an area, not float free) so that the structure stays clean and syncs without losing memberships.
- As the planner, I want typed action↔action and node↔node links (`blocks`, `relates-to`) so that I can express dependency and relevance without overloading containment.
- As the planner, I want illegal structures to be impossible to build so that I can be complex without being incoherent.

**Status & lifecycle**

- As the planner, I want each entity to carry a status whose **category** the engine understands (Triage / Backlog / To Do / On Hold / Active / Done / Cancelled / Retired, per type) so that "where is this in its life?" has one answer.
- As the planner, I want to move a project between **On Hold and Active** so that engage only shows work from projects I've consciously committed to right now.
- As the planner, I want to **retire an area** (a job I quit, a pet that died) even though areas never "complete."

**Tune urgency**

- As the planner, I want to assign configurable coefficients to tags, priority, blocking status, and specific nodes (areas _and_ projects) so that urgency reflects _my_ weighting.
- As the planner, I want an action to inherit its ancestors' coefficients so that I don't re-tag everything by hand.
- As the planner, I want to set defer and planned dates so that work I can't or won't start yet stays out of my way — and planned work resurfaces on its day.

**Engage**

- As the planner, I want a filtered, urgency-sorted list answering "what can I do right now?" so that I don't have to rank in my head.
- As the planner, I want to filter engage on context (tags), energy, time-available, and area so that the list fits my actual current situation.
- As the planner, I want deferred / blocked / not-yet-available actions excluded by default so that engage only shows genuinely doable work.
- As the planner, I want to save engage configurations as one-tap presets (including a **Today** preset) so that switching contexts is instant.
- As the planner, I want every ranked action to show _why_ it ranks where it does so that I trust the order enough to act on it.

**Review**

- As the planner, I want each area/project to carry a review checklist and frequency, and to see an unobtrusive badge when something is due for review, so that I keep the system trustworthy without being nagged.

**Reminders**

- As the planner, I want configurable notifications for the dates _I_ set (due / planned / defer), each independently toggleable, so that the system reminds me only when I asked it to.

**Sync**

- As the planner, I want to work fully offline on any device and have changes reconcile correctly so that I never lose work or memberships.

---

## 8. Feature Scope (v0.5 / MVP)

### 8.1 Domain model

Three entity types in MVP (**Goal is deferred to v1.5** — see §11):

- **Area** — area of responsibility / focus (GTD sense). Nests (Personal → Health → Physical). Cross-cutting, ongoing, **not completable** (but _retirable_ — see §8.4). Single parent area.
- **Project** — concrete deliverable, finite end. Single parent (project or area).
- **Action** — the executable unit; what engage ranks. Nests (sub-actions). Single parent (project or area), **mandatory except while in Triage** (see below).

**Containment — Model B (resolved).** Single-parent containment plus typed cross-links.

- An action has **one** parent (project or area). The parent is **non-nullable except while the action is in Triage, or in a terminal state (Done/Cancelled)** — parentless is legal for an unclarified capture and for an item completed or cancelled straight from the inbox (§8.4). There are **no standalone (floating) _live_ actions**: a one-off task you intend to keep working lives in an **Area**.
- A project has **one** parent (project or area).
- An area has **one** parent area.
- Consequences that earned this decision: one inheritance path to root → urgency breakdown is a single chain, trivial to display; containment edits are clean single-field LWW with no silently-dropped memberships under offline sync.

**Relationship links.** Typed cross-links, independent of containment. MVP ships `blocks` and `relates-to`:

- `blocks` — endpoints are **{Project, Action}** in any combination (action→action, project→action, action→project, project→project). **Areas can never block** — this is unrepresentable at the type level, not merely runtime-rejected.
- `relates-to` — endpoints are **{Area, Project, Action}** in any combination.

Links are stored as their own UUID'd rows with polymorphic endpoints — `{id, type, fromID, fromKind, toID, toKind}` — and synced as create/delete mutations (never as arrays — that's the membership-loss trap that disqualified a full m2m containment model).

**Invariant:** the structure is a **DAG** across **both** containment **and** `blocks` edges. Cycles are forbidden and rejected at edge/parent creation _and_ at server reconcile (§8.10). A `blocks` cycle is a permanent deadlock (every node unavailable forever), so it is treated identically to a containment cycle.

### 8.2 Field set (fixed in MVP; custom fields are v1.5)

Per action:

- **Status** — see §8.4. Carries a fixed engine **category**; named statuses within categories are deferred (v1.5).
- **Tags** — each tag carries a configurable urgency coefficient. **Contexts are tags** — the GTD "context" concept is modeled entirely within the tag system; there is no separate Context field.
- **Priority** — configurable coefficient.
- **Energy** — a **user-configurable enum** (default High / Medium / Low), backed by a typed structure permitting rename and reorder. Filterable in engage.
- **Time-available** — stored as **seconds**; UI presents human-friendly bucketing (a design concern). Filterable in engage.
- **Due date** — feeds the due-proximity urgency term; can drive a notification (§8.9).
- **Defer / available date** — gates availability; deferred-future actions are hidden from engage by default (OmniFocus semantics); can drive a notification.
- **Planned date** — soft scheduling layer (OmniFocus "Planned Dates" semantics); does **not** gate availability; **feeds urgency** (§8.3); can drive a notification.

### 8.3 Urgency engine

`urgency = Σ (coefficient × term)`, modeled on Taskwarrior.

- **Terms / coefficient sources (all configurable):**
  - **Due-date proximity.**
  - **Age** — accrues **from the available date** (the defer date if set, else the creation date). Deferred-future actions accrue **zero** age until they become available; they do not arrive pre-aged. The trace reads "available N days ago," never "created N days ago." _(Resolves Q-AGE.)_
  - **Per-tag coefficients.**
  - **Priority coefficient.**
  - **Blocking-status coefficient** — the **blocking** node receives the boost (it is preventing other work); magnitude user-configurable. When the blocker is a **Project** (which never appears in engage), the boost **propagates to the project's available actions**, so the work that actually unblocks rises in engage; the trace names the chain (e.g. _"blocking Project X, which blocks Action Y (+N)"_).
  - **Specific-node coefficients** — a _particular_ node can carry a coefficient that flows down the inheritance chain. Applies to **both Areas and Projects** (not a "has a project" flag). The breakdown surfaces these as e.g. _"inherited from area Health (+3.0)."_
  - **Planned-date term** — three-phase shape (curve and cap to be set in design): **silent** before the planned day (planning's job is to keep work out of the way until its day) → **base boost** on the day → **monotonic, capped growth** for each day it recedes into the past unfulfilled. _(Resolves Q-PD.)_
  - **Inbox (Triage) modifier** — Triage items carry a user-configurable urgency modifier, **defaulted high**, so captured-but-unprocessed items surface prominently rather than silently dying. (Exact default is design-time tuning.)
- **Inheritance:** an action inherits its ancestors' coefficients along its single containment chain. Combine rule starts as **max** (highest wins); user-configurable combine rules (sum / max / override) are deferred.
- **Visibility (mandatory, not polish):** the engage view must be able to **show its work** — the full term breakdown is available **on demand**: each engage row shows the action and its **total urgency only**; the full breakdown (every term and inherited coefficient) lives in a **detail view one tap away**. Non-negotiable for ship. _(Resolves Q-BREAK.)_

### 8.4 Status & lifecycle

Linear-style: a fixed set of **categories** the engine reasons about, with a **separate workflow per entity type**. The named-statuses-within-categories layer (user-editable labels + ordering) is **deferred to v1.5**; in v0.5 **one status = one category**. The data model stores a status as a row with a category foreign-key so the named-status layer is a non-breaking addition later (no migration).

| Type        | Categories                                  | Default on create                                                    |
| ----------- | ------------------------------------------- | -------------------------------------------------------------------- |
| **Action**  | Triage · Backlog · To Do · Done · Cancelled | `Triage` via capture; `To Do` when created directly inside a project |
| **Project** | Active · On Hold · Done · Cancelled         | `On Hold`                                                            |
| **Area**    | Active · On Hold · Retired                  | `Active`                                                             |

Key semantics:

- **Completion is a category**, not a separate flag — `Done` vs `Cancelled` comes for free. Areas never "complete"; their terminal state is `Retired`.
- **Triage = the inbox**, loosely coupled to parentlessness: _parentless ⟹ Triage_, but a Triage item _may_ have a parent (file-into-an-area-now, process-later). Non-Triage items must have a parent — **except terminal (Done/Cancelled) actions**, which may be completed or cancelled directly from Triage without filing (FU-01): a completed action is out of engage, so the single-inheritance invariant, which exists for engage visibility, does not apply to it. The **inbox view = all Triage items**.
- **No "In Progress" for actions.** A well-formed GTD action is one-sitting-sized; a persistent "started but not done" state is a smell, not a state worth modeling.
- **On Hold absorbs "not started yet" and "paused"** for projects — both mean the same thing to the engine (descendants hidden from engage). New projects default `On Hold`; **Activating** is an explicit gesture, so engage only ever shows actions from projects you have consciously committed to right now.
- **Container gating.** On Hold / terminal containers hide their descendants from engage. The engage-visibility predicate (see §8.5) requires every ancestor project to be `Active` and every ancestor area to be `Active`.
- **Terminal requires descendants resolved first.** A container cannot move to a terminal status (Done / Cancelled / Retired) while it has non-terminal descendants; the user must resolve them first. UX offers a one-tap **"Cancel remaining N"** bulk resolve so this is rigorous without being tedious. (This intentionally diverges from cascade-delete in §8.10 — completing is a claim about reality; deleting is not.)
- **Convert at clarify.** Capture is Action-only; "Convert to Project" (and the reverse) is available at clarify, implemented as a **same-UUID kind change** so relationship links and sync history survive the conversion.
- **Status does not feed urgency directly.** Its entire engine effect is the visibility gating above; Triage's prominence comes from the inbox modifier (§8.3), not a status term.

### 8.5 Availability, blocking & the engage predicate

"Available for engage" is a **derived, non-synced value** (a pure function of synced inputs + the clock), invalidated on input-change or time-tick — exactly like urgency (§Cornerstone 1). The sync engine never reconciles availability.

**Engage-visibility predicate for an action:**

```
visible ⟺
    action.category = To Do
  ∧ defer/available date has passed (or none)
  ∧ every ancestor project's own defer date has passed (or none)  [DO-116]
  ∧ action is not blocked
  ∧ every ancestor project = Active
  ∧ every ancestor area    = Active
```

**DO-116 amendment — an ancestor project's defer date gates its descendants too.** §8.2's `Project.deferDate` field doc ("a deferred-future project keeps its actions out of engage until this date") already promised this, but the predicate above and `UrgencyEngine`'s implementation originally checked only the _action's own_ defer date — an Active project deferred to next month still let its actions straight through. Resolved in favor of the field's documented behavior (also OmniFocus's behavior, and plain GTD intent — a project you've deferred hasn't started, so nothing filed under it is "available" either), closing DO-116's spec gap rather than narrowing the doc comment to match the old code. Areas are unaffected: `Area` carries no `deferDate` field (§8.1 — an area has no finish line to schedule against), so only the ancestor-_project_ conjunct above changed. The gate lives at `UrgencyEngine/Availability.isAvailable`'s ancestor walk, so Engage's default view and Planning's Available lens/exclusion captions (§8.6) pick up the change identically — they share the one predicate.

**Blocking gates availability.** When A blocks B, B is **unavailable** — hidden from engage by default, the same treatment as a deferred item — until A completes. The blocker receives the urgency boost (§8.3); the blocked items drop out of engage. This makes `blocks` the single dependency primitive (there are **no sequential/parallel containers** — all containers are parallel; "this one task blocks the rest" is expressed as a single `Action → Project` block). A View may opt to **show** blocked or deferred items (for planning); engage hides them by default.

### 8.6 Views (planning + engage, one model)

A **View** = `(filter predicate, sort spec, grouping, display mode, include-inbox flag)`. Planning and engage differ only by display mode.

- **Planning** — outline/tree display; see hierarchies, containment, links, the full structure. May opt to show deferred/blocked/on-hold items.
- **Engage** — flat, filtered, urgency-sorted list. Filter on anything (tags/context, energy, time-available, area, etc.). Show as many results as asked for (not opinionated about one vs. N). Saveable as **presets** (one-tap buttons at the top). Defaults to the engage-visibility predicate (§8.5).
- **Include-inbox flag (per preset).** Each engage preset chooses whether to include Triage (inbox) items; defaulted **on** for new presets. (A pinned inbox preset is simply a View with filter = Triage — so "dedicated inbox view" and "inbox preset" are the same mechanism. _Resolves Q-INB._)
- **Default Today preset (ships in v0.5):** planned-for-today ∪ due-today ∪ top urgency, honoring the engage-visibility predicate.

### 8.7 Quick-capture / inbox

First-class and available from every top-level PWA screen.

- **Entry points (v0.5):** an in-app keyboard shortcut, an on-screen capture button, and a Web
  Share Target where supported. System-wide shortcuts and native share extensions are not required.
- **Capture creates an Action in Triage**, parentless, zero friction.
- **Minimum field set:** **title only** is required (type, return, done). Optional fields (tags, defer, due, notes) are reachable via an expand/disclosure but never required or focus-stealing. The capture sheet does **not** set a parent — assigning a parent is the clarify step.
- **Offline:** optimistic IndexedDB write, syncing on reconnect. A shared title/text/URL payload is
  shown for confirmation before it becomes one captured action.
- **Clarify = assign a parent**, which graduates the item out of Triage (into Backlog or To Do). "Convert to Project" is available here (§8.4).

### 8.8 Review (minimal in v0.5)

Each Area/Project carries a **flat review checklist** of prompted questions (not mechanical field-checks) and a **per-node review frequency**.

- **Session behavior:** reviewing a node presents its checklist; marking the node reviewed advances its next-review date by the frequency.
- **Surfacing:** a **"needs review" View** (filter: `reviewDate ≤ now`) **plus an unobtrusive badge count**. Review contributes **no urgency** and is never pushed as a notification — it is a tool you pick up, honoring the no-nag stance.
- **Deferred:** CSS-cascade inheritance of checklist items and frequency (children inherit parent items + frequency, with suppress/override/append, and the effective checklist is the resolved chain) is the **v1.x upgrade**; v0.5 ships flat per-node checklists. The data model leaves room for the cascade so it is a non-breaking addition.

### 8.9 Notifications (v0.5)

**User-triggered reminders only** (see §5). WhatDo notifies for dates the user attached to an
item. The current PWA provides best-effort open-app notifications; reliable closed-app delivery is
an unresolved product/deployment decision and must not be implied until implemented.

- **Triggers:** **due**, **planned**, and **defer** dates. Each type is **independently toggleable** in settings (e.g. the user may run with defer notifications off). Per-item overrides are a design-time detail.
- **Scope:** reminder preferences stay local to each browser. If reliable closed-app delivery is
  required, its push/scheduling contract must be specified separately.
- **Out of scope for notifications:** review (badge-only, §8.8) and any system-initiated/engagement notification (forbidden, §5).

### 8.10 Sync (offline-first, server-authoritative) — _server is in from day one_

- Clients perform **optimistic mutations** offline.
- The **server orders transactions** and is the source of truth; clients reconcile against server order on reconnect.
- **Per-field last-writer-wins.** **No CRDTs** (server ordering is the tiebreak).
- **Mutations are the unit of sync**, not records — an append-only log of small replayable ops.
- **Every entity carries a stable, client-generated UUID** assigned at creation, offline.
- **General server-reject path.** A mutation that was locally valid can be globally invalid at reconcile (a cycle in containment or `blocks`; a reference to a tombstoned entity; re-parenting under a deleted subtree). The server applies the log in its total order and, when a mutation would violate an invariant, **marks it rejected** in its response. The originating client **rolls back** the optimistic effect (simplest: re-pull server-authoritative state for the affected entities) and shows a **non-blocking explanation** (e.g. _"Couldn't set parent — another device's change would have created a cycle; your change was undone"_). **Never silent** — silent structural loss violates the no-data-loss goal and the traceability ethos. _(Resolves Q7 and the runtime-cycle case.)_
- **Soft-delete via tombstones.** Deleting a container **cascades**: all descendants are deleted recursively, propagated as **individual per-child tombstone mutations** (not a parent-only tombstone clients must infer from). Cascade is the **only** delete; the UX requires a **strong confirmation naming the affected count**. (Recovery from soft-delete is technically possible to add later but is not a v0.5 feature.)
- **Single hardcoded user** in v0.5. No account system and **no auth**: the server hosts exactly one user, so any client configured with the server URL _is_ that user. This assumes a trusted/private network and is a conscious v0.5 risk; real auth + device identity arrive at v1.0. _(Resolves Q-DEVICE.)_

### 8.11 First vertical slice — definition of "MVP works"

Create an action on one client → it syncs through the server → appears on the other client → with a coefficient I set → showing up urgency-sorted in one engage view. Everything else hangs off proving this end-to-end.

### 8.12 Stack

TypeScript/React/Vite PWA with IndexedDB and a service worker; TypeScript runtime schemas and domain
behavior; retained Linux Swift/Hummingbird sync backend; Postgres 16. No Mac or Xcode dependency.
See [`architecture.md`](architecture.md). The backend remains Swift because replacing a working
Linux service is not required for the platform direction.

---

## 9. Out of Scope (v0.5)

Explicitly **not** in MVP:

- **Goals** as an entity type (→ v1.5).
- **Custom fields** and per-option coefficients (→ v1.5).
- **Named statuses within categories** — user-editable status labels/ordering (→ v1.5; categories-only in v0.5).
- **CSS-cascade review inheritance** (→ v1.x; flat per-node checklists in v0.5).
- **Recurring actions** (→ v1.5).
- **Multi-user / collaboration / real authentication** (single hardcoded user, no auth, in v0.5; auth → v1.0).
- **"Waiting-for" as a first-class state** (→ v1.1; model it as a tag, or — once the named-status layer ships — as a named status under Backlog/On Hold).
- **Native share extensions, a system-wide capture shortcut, and a public capture API** (→ later
  only if browser/device acceptance demonstrates a need).
- **Habits, streaks, Kanban view** (→ v2).
- **Eventual-market persona and productization work** (→ v1.1+).

---

## 10. Considered but Deferred

Understood and intentionally set aside — not rejected.

| Item                                                                  | Target         | Rationale                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| --------------------------------------------------------------------- | -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Goal entity type**                                                  | v1.5           | Contested in discovery (Q1/Q3/Q4). Deferring it sidesteps the goal-vs-project distinction, keeps the first slice lean, and reduces disengagement risk. **Likely direction:** Linear's split — Goal = pure aggregator (owns no actions directly; Goal→Project→Action), progress derived from children. When picked up, decide whether Goals get their own status workflow (likely yes, mirroring Areas/Projects). To be decided with eyes open. |
| **Named statuses within categories**                                  | v1.5           | The Linear-style configurable status labels/ordering. Engine only ever reasons about categories, so this is pure expressiveness with no engine dependency — model is pre-shaped (status = row + category FK) for a non-breaking add. Pairs naturally with custom fields.                                                                                                                                                                       |
| **CSS-cascade review inheritance**                                    | v1.x           | Children inherit parent checklist items + frequency with suppress/override/append; effective checklist = resolved chain. A second inheritance system; ship flat per-node review first.                                                                                                                                                                                                                                                         |
| **Custom fields + per-option coefficients**                           | v1.5           | The named power-user differentiator, but a whole subsystem. The vertical slice proves end-to-end without it; MVP ships a fixed field set.                                                                                                                                                                                                                                                                                                      |
| **Recurring actions**                                                 | v1.5           | Taskwarrior-style cadence; interacts with the due-proximity term. Not needed to prove the core loop.                                                                                                                                                                                                                                                                                                                                           |
| **Real authentication / accounts**                                    | v1.0           | Server runs single-user, no auth, in v0.5. Real auth is a precondition for multi-device-per-user and market work.                                                                                                                                                                                                                                                                                                                              |
| **Native share integration, system-wide capture, public capture API** | Evidence-gated | The PWA's in-app capture and Web Share Target ship first. Add a shell or public endpoint only for a demonstrated workflow gap.                                                                                                                                                                                                                                                                                                                 |
| **Eventual-market persona**                                           | v1.1           | Build right for one user first; productize once workflows are proven.                                                                                                                                                                                                                                                                                                                                                                          |
| **Waiting-for state**                                                 | v1.1           | Core GTD; approximate with a tag in MVP, or a named status under Backlog/On Hold once that layer ships.                                                                                                                                                                                                                                                                                                                                        |
| **User-configurable inheritance combine rule (sum/max/override)**     | Later          | Start with `max` for predictability; expose configurability once the base engine is trusted.                                                                                                                                                                                                                                                                                                                                                   |
| **Habits (streaks/cadence), Kanban view**                             | v2             | Net-new surfaces, not part of the core engage loop.                                                                                                                                                                                                                                                                                                                                                                                            |

---

## 11. Open Questions

The load-bearing product questions are resolved (see history below). What remains is **design-time tuning and UX detail**, not requirements:

| #           | Question                                                                                                        | Owner / what's needed   |
| ----------- | --------------------------------------------------------------------------------------------------------------- | ----------------------- |
| **T-PD**    | Exact planned-date coefficient, decay curve, and cap (shape is locked in §8.3: silent → boost → capped growth). | Design + author tuning. |
| **T-INB**   | Exact default value of the high inbox/Triage urgency modifier.                                                  | Design + author tuning. |
| **T-BLOCK** | Exact magnitude of the blocking-status coefficient.                                                             | Design + author tuning. |
| **T-AGE**   | Exact age accrual curve (start point locked: available date).                                                   | Design + author tuning. |
| **T-CYCLE** | Reconcile-rejection UX particulars: copy, undo affordance, how the losing client's rollback is presented.       | Design.                 |
| **T-TIME**  | Human-friendly bucketing UI for the seconds-backed time-available field.                                        | Design.                 |
| **T-NOTIF** | Per-item notification overrides and lead-time options (the global per-type toggles are locked in §8.9).         | Design.                 |

**Resolved (was §11 in the prior draft):** Q-PD (§8.3), Q-AGE (§8.3), Q5/Q6 link scope & shape (§8.1), Q7 cycle UX → general server-reject path (§8.10), Q-INB inbox surfacing (§8.6), Q-BREAK breakdown surfacing (§8.3), Q-DEVICE pairing (§8.10).

---

## 12. Assumptions

Treated as true for planning; not all fully validated.

1. **Single inheritance chain is sufficient** for the author's real planning patterns — i.e. losing full m2m containment (Model A) does not block any workflow that typed cross-links can't recover. _(Highest-value assumption to pressure-test in early use.)_
2. **High-urgency Triage items mixed into engage presets help rather than annoy.** The per-preset include-inbox toggle and the configurable modifier exist precisely so this can be tuned; whether the default-on behavior is right is a pressure-test item.
3. **`max` inheritance is predictable enough** to trust without per-source combine configuration in MVP.
4. **A fixed field set** (status, tags, priority, energy, time-available, due, defer, planned) covers MVP needs without custom fields.
5. **Categories-only status (no named-status layer) is expressive enough** for the author's daily use in v0.5.
6. **On-Hold-by-default projects with explicit Activate** is the right collapse and won't read as "my tasks disappeared."
7. **Linear-style server-ordered, per-field-LWW sync with no CRDTs** is correct and sufficient for a single user across multiple devices; CRDT-grade concurrency is not needed.
8. **The visible urgency breakdown is the trust mechanism** — get it right and the engine is trusted; an opaque score would be abandoned regardless of correctness.
9. **Solo-author disengagement is the dominant project risk**, and the build sequence (server from day one because it's the fun/engaging part; lean entity set; prove the vertical slice first) is the right mitigation.
10. **Replacing OmniFocus for the author's real daily use — verified against §13 — is a valid and sufficient success bar** for v0.5; no external metrics required at this stage.

---

## 13. Success Criterion & Acceptance Checklist

The MVP success bar is concrete and testable:

1. Each of the **ten most-used OmniFocus workflows** below passes in WhatDo.
2. The author does **not open OmniFocus for 30 consecutive days**.

These ten double as an acceptance checklist and a requirements-completeness check:

| #   | Workflow                                                                      | Covered by                                                |
| --- | ----------------------------------------------------------------------------- | --------------------------------------------------------- |
| 1   | Capture via keyboard shortcut while WhatDo is active                          | §8.7                                                      |
| 2   | Triage / clarify / organize from the inbox                                    | §8.4 (Triage), §8.7 (clarify = assign parent)             |
| 3   | Sweep available tasks and set planned dates ("do this when")                  | §8.6 (planning View), §8.2/§8.3 (planned date)            |
| 4   | Look at a "Today" view and engage                                             | §8.6 (default Today preset)                               |
| 5   | Quick-capture-to-inbox button on phone from any view                          | §8.7 (responsive PWA capture from every top-level screen) |
| 6   | Share from another app → confirmed inbox capture on a supported target device | §8.7 (Web Share Target)                                   |
| 7   | Configurable defer/due/planned notifications (per-type toggles)               | §8.9                                                      |
| 8   | Set up a new perspective/view flexibly                                        | §8.6 (unified View model, saveable presets)               |
| 9   | Review all projects/areas off the review badge                                | §8.8 (minimal review + badge)                             |
| 10  | Move projects between On Hold and Active                                      | §8.4 (project status; explicit Activate)                  |
