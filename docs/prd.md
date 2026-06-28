# WhatDo — Product Requirements Document

> **Status:** PRD (post-discovery). Drives the design phase. Locked cornerstones are carried verbatim from discovery; load-bearing discovery questions resolved inline; remaining open items in §11. **Version baseline:** This PRD specifies **v0.5 (MVP)** unless a feature is explicitly tagged for a later version.

---

## 1. Executive Summary

**WhatDo** is a cross-platform (macOS + iOS) GTD application that bolts a deterministic, _explainable_ urgency engine onto a rigorous GTD structure. It targets a single failure mode of conventional GTD tools: the **engage step is deliberately vague** ("pick a next action by context, time, energy, and intuition"), which for an analysis-paralysis-prone mind turns into freeze. WhatDo answers "what do I do right now?" with one defensible, traceable ranking. It pairs GTD's capture/clarify/organize discipline on the front end with a Taskwarrior-style urgency engine on the back end, and is built offline-first with a server-authoritative sync model from the first commit. MVP (v0.5) is a single-user, end-to-end-Swift build whose success is replacing the author's daily driver outright.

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
3. **Allow arbitrary planning complexity while forbidding nonsense.** The type system makes illegal structures (e.g. an action containing a goal) unrepresentable; the graph is a DAG with cycles rejected at creation.
4. **Be correct offline.** Optimistic offline mutations on every client, reconciled against a server-ordered, append-only mutation log, with no data loss under concurrent offline edits.
5. **Capture without friction.** Nothing is lost between thought and inbox; quick-capture is first-class and built early.
6. **Stay out of the way.** No methodology lectures, no forced prioritization ceremony, no review nagging. Lay out the tools; let them be picked up as needed.
7. **Success criterion (MVP):** _The author can manage their daily tasks out of WhatDo, fully replace OmniFocus, and not feel pulled to try anything else._ This is the bar v0.5 must clear.

---

## 5. Non-Goals

**Product-level:**

- **Not a methodology teacher.** No "let me show you how to GTD" walkthroughs anywhere — not at review, not at onboarding.
- **Not a prioritization enforcer.** Urgency is computed and _explained_, never imposed as mandatory triage ceremony.
- **Not a nag.** Optional review reminders at most; nothing that bugs you. No notifications in MVP.
- **Not a multi-user / collaboration tool** (at MVP). Single user is v0.5; real accounts arrive at v1.0.

**Engine-level:**

- **Urgency is never user-editable** and never a stored, sync'd value. Users tune _coefficients_, not scores.
- **No untraceable urgency.** If the engine can't show why something ranked where it did, it doesn't ship.

---

## 6. User Personas

### Primary — "The Power Planner" (the author)

- **Who they are.** A senior software engineer who has run GTD for years, fluent in OmniFocus and conversant in Taskwarrior. Builds and maintains elaborate systems happily; the maintenance isn't the problem.
- **Key traits.** High tolerance for structural complexity at planning time; _low_ tolerance for open-ended choice at action time. Skeptical of opaque automation — will not trust a number they can't trace. Values local-first, plain-text-adjacent, composable, Apple-native tools. Prone to analysis paralysis precisely when options are many and equally valid.
- **Core needs.** A system expressive enough to model how their brain actually organizes work, that nonetheless resolves to a single obvious action on demand — and that shows its reasoning so the answer can be _trusted_ rather than re-litigated.
- **Pain points with alternatives.** OmniFocus won't choose. Taskwarrior chooses well but is ugly and structurally thin. The pleasant opinionated apps don't model the nuance and their "priority" is a blunt manual flag.

### Secondary — eventual market buyer _(deferred to v1.1)_

Intentionally **not characterized** in this PRD. The MVP is built for one user, honed with a fine-toothed comb; productization follows once the workflows are proven. Inventing a hypothetical buyer now would be premature and would risk diluting the MVP toward an unvalidated audience. A real persona will be authored when v1.1 market work begins. This sequencing is a deliberate risk-management choice — the #1 project risk is solo-author disengagement, so the build optimizes for _staying engaged_, not market-readiness.

---

## 7. Rough User Stories

_Intentionally rough — they define the_ what _and_ why*, not the* how*. Design will decompose these.*

**Capture & clarify**

- As the planner, I want to capture a thought into an inbox in one gesture so that nothing is lost between thought and system.
- As the planner, I want captured items to start with **no parent** (the inbox is the parentless state) so that capture never forces premature organizing.
- As the planner, I want clarifying to mean **assigning a parent** (and optionally fields) so that organizing is a single clear step, not a ceremony.

**Organize**

- As the planner, I want to nest areas, projects, and actions so that structure mirrors how I actually think.
- As the planner, I want each action/project/area to have exactly one container so that the structure stays clean and syncs without losing memberships.
- As the planner, I want typed action↔action links (`blocks`, `relates-to`) so that I can express dependency and relevance without overloading containment.
- As the planner, I want illegal structures to be impossible to build so that I can be complex without being incoherent.

**Tune urgency**

- As the planner, I want to assign configurable coefficients to tags, priority, blocking status, and specific projects so that urgency reflects _my_ weighting.
- As the planner, I want an action to inherit its ancestors' coefficients so that I don't re-tag everything by hand.
- As the planner, I want to set defer and planned dates so that work I can't or won't start yet stays out of my way.

**Engage**

- As the planner, I want a filtered, urgency-sorted list answering "what can I do right now?" so that I don't have to rank in my head.
- As the planner, I want to filter engage on context, energy, time-available, and area so that the list fits my actual current situation.
- As the planner, I want deferred / not-yet-available actions excluded by default so that engage only shows genuinely doable work.
- As the planner, I want to save engage configurations as one-tap presets so that switching contexts is instant.
- As the planner, I want every ranked action to show _why_ it ranks where it does so that I trust the order enough to act on it.

**Sync**

- As the planner, I want to work fully offline on any device and have changes reconcile correctly so that I never lose work or memberships.

---

## 8. Feature Scope (v0.5 / MVP)

### 8.1 Domain model

Three entity types in MVP (**Goal is deferred to v1.5** — see §10):

- **Area** — area of responsibility / focus (GTD sense). Nests (Personal → Health → Physical). Cross-cutting, ongoing, not completable. Single parent area.
- **Project** — concrete deliverable, finite end. Single parent (project or area).
- **Action** — the executable unit; what engage ranks. Nests (sub-actions). **Nullable** single parent (project or area).

**Containment — Model B (resolved).** Single-parent containment plus typed cross-links.

- An action has **one or zero** parents (project or area); the parentless state **is** the inbox.
- A project has **one** parent (project or area).
- An area has **one** parent area.
- Consequences that earned this decision: one inheritance path to root → urgency breakdown is a single chain, trivial to display; containment edits are clean single-field LWW with no silently-dropped memberships under offline sync.

**Relationship links.** Typed action↔action links, independent of containment. MVP ships `blocks` and `relates-to`. Stored as their own UUID'd rows, synced as create/delete mutations (never as arrays — that's the membership-loss trap that disqualified a full m2m containment model).

**Invariant:** the structure is a **DAG**. Cycles are forbidden and rejected at edge/parent creation.

### 8.2 Field set (fixed in MVP; custom fields are v1.5)

Per action:

- **Tags** — each tag carries a configurable urgency coefficient.
- **Priority** — configurable coefficient.
- **Context** — filterable in engage.
- **Energy** — filterable in engage.
- **Time-available** — filterable in engage.
- **Due date** — feeds the due-proximity urgency term.
- **Defer / available date** — gates availability; deferred-future actions are hidden from engage by default (OmniFocus semantics).
- **Planned date** — soft scheduling layer (OmniFocus "Planned Dates" semantics); does **not** gate availability. Whether it feeds urgency is open (§11, Q-PD).

### 8.3 Urgency engine

`urgency = Σ (coefficient × term)`, modeled on Taskwarrior.

- **Terms / coefficient sources (all configurable):** due-date proximity, age, per-tag coefficients, priority coefficient, blocking-status coefficient, specific-project coefficients (a _particular_ project can carry a coefficient — not a "has a project" flag).
- **Inheritance:** an action inherits its ancestors' coefficients along its single containment chain. Combine rule starts as **max** (highest wins); user-configurable combine rules (sum / max / override) are deferred.
- **Visibility (mandatory, not polish):** the engage view must **show its work** — e.g. _"urgent because: due in 2 days (+8.0), inherited from area X (+3.0), tag @phone (+1.5)."_ Non-negotiable for ship.

### 8.4 Views (planning + engage, one model)

A **View** = `(filter predicate, sort spec, grouping, display mode)`. Planning and engage differ only by display mode.

- **Planning** — outline/tree display; see hierarchies, containment, links, the full structure.
- **Engage** — flat, filtered, urgency-sorted list. Filter on anything (context, energy, time-available, area, etc.). Show as many results as asked for (not opinionated about one vs. N). Saveable as **presets** (one-tap buttons at the top). Defaults to excluding unavailable (deferred) actions.

### 8.5 Quick-capture / inbox

First-class and built early. One-gesture capture into a parentless (inbox) state. Clarify = assigning a parent (and optionally fields). MVP availability on both macOS and iOS.

### 8.6 Sync (offline-first, server-authoritative) — _server is in from day one_

- Clients perform **optimistic mutations** offline.
- The **server orders transactions** and is the source of truth; clients reconcile against server order on reconnect.
- **Per-field last-writer-wins.** **No CRDTs** (server ordering is the tiebreak).
- **Mutations are the unit of sync**, not records — an append-only log of small replayable ops.
- **Every entity carries a stable, client-generated UUID** assigned at creation, offline.
- **Soft-delete via tombstones**; relationship links sync as create/delete mutations on their own rows.
- **Single hardcoded user** in v0.5 (no account system; real auth at v1.0).

### 8.7 First vertical slice — definition of "MVP works"

Create an action on one client → it syncs through the server → appears on the other client → with a coefficient I set → showing up urgency-sorted in one engage view. Everything else hangs off proving this end-to-end.

### 8.8 Stack

End-to-end Swift, all platforms. Shared domain logic as a Swift package across clients. Server in from commit one — both because it keeps the author engaged and because the data model must be **sync-shaped from commit one** to avoid an architectural corner.

---

## 9. Out of Scope (v0.5)

Explicitly **not** in MVP:

- **Goals** as an entity type (→ v1.5).
- **Custom fields** and per-option coefficients (→ v1.5).
- **Recurring actions** (→ v1.5).
- **Multi-user / collaboration / real authentication** (single hardcoded user only; auth → v1.0).
- **"Waiting-for" as a first-class state** (→ v1.1; fake it with a context/tag for now if needed).
- **Notifications / reminders of any kind.**
- **Habits, streaks, Kanban view** (→ v2).
- **Android, web, Linux, Windows clients** (→ Later).
- **Eventual-market persona and productization work** (→ v1.1+).

---

## 10. Considered but Deferred

Understood and intentionally set aside — not rejected.

|Item|Target|Rationale|
|---|---|---|
|**Goal entity type**|v1.5|Contested in discovery (Q1/Q3/Q4). Deferring it sidesteps the goal-vs-project distinction, keeps the first slice lean, and reduces disengagement risk. **Likely direction at v1.5:** Linear's split — Goal = pure aggregator (owns no actions directly; Goal→Project→Action), progress derived from children. This contradicts the in-discovery instinct that a goal owns ≥1 direct action; to be decided with eyes open when the work is picked up.|
|**Custom fields + per-option coefficients**|v1.5|The named power-user differentiator, but a whole subsystem (field types, options, per-option coefficient config, UI). The vertical slice proves end-to-end without it; MVP ships a fixed field set instead.|
|**Recurring actions**|v1.5|Taskwarrior-style cadence; interacts with the due-proximity term. Not needed to prove the core loop.|
|**Real authentication / accounts**|v1.0|Server runs single-user in v0.5; identity is a hardcoded user + device pairing. Real auth is a precondition for multi-device-per-user and market work.|
|**Eventual-market persona**|v1.1|Build right for one user first; productize once workflows are proven.|
|**Waiting-for state**|v1.1|Core GTD and deserves special treatment, but can be approximated with a context/tag in MVP.|
|**User-configurable inheritance combine rule (sum/max/override)**|Later|Start with `max` for predictability; expose configurability once the base engine is trusted.|
|**Habits (streaks/cadence), Kanban view**|v2|Net-new surfaces, not part of the core engage loop.|
|**Android / web / Linux / Windows**|Later|macOS + iOS first; Swift-everywhere keeps the door open.|

---

## 11. Open Questions

|#|Question|Owner / what's needed|
|---|---|---|
|**Q-PD**|Does **planned date** feed urgency (e.g. a "planned for today" boost), or is it purely a display/sort layer that never touches the score?|Author decision during design; affects the urgency term list.|
|**Q-AGE**|Does **age** accrue while an action is **deferred** (not yet available), or does the age clock start at the available date? Taskwarrior accrues from entry; OmniFocus-style availability suggests otherwise.|Author decision; affects engine semantics + tests.|
|**Q5**|Do **areas/projects** get `related-to` links, or are typed relationship links **action-only**? Leaning action-only ("related areas" felt weaker than "related/blocking tasks" in discovery).|Author decision; bounds the link table scope.|
|**Q6**|**Relationship link table** shape — confirm exact schema and that MVP ships exactly `blocks` + `relates-to` (no others).|Design + author; affects sync granularity for relations.|
|**Q7**|When does **cycle rejection** fire and what's the UX when a user attempts a cycle-creating edit (silent reject, error, explanation)?|Design.|
|**Q-INB**|Inbox UX: is the inbox a dedicated view over the null-parent set, or also a pinned engage preset? Does an inbox item carry urgency before it has a parent?|Design.|
|**Q-BREAK**|Breakdown UI: how is the "show its work" trace surfaced — always-visible, on-tap, on-hover? Density vs. always-on.|Design.|
|**Q-DEVICE**|v0.5 device pairing: how do two clients agree they're the same single user without an account system (shared key, manual pairing code, etc.)?|Author/architecture.|

---

## 12. Assumptions

Treated as true for planning; not all fully validated.

1. **Single inheritance chain is sufficient** for the author's real planning patterns — i.e. losing full m2m containment (Model A) does not block any workflow that typed cross-links can't recover. _(Highest-value assumption to pressure-test in early use.)_
2. **`max` inheritance is predictable enough** to trust without per-source combine configuration in MVP.
3. **A fixed field set** (tags, priority, context, energy, time-available, due, defer, planned) covers MVP needs without custom fields.
4. **Linear-style server-ordered, per-field-LWW sync with no CRDTs** is correct and sufficient for a single user across multiple devices; CRDT-grade concurrency is not needed.
5. **The visible urgency breakdown is the trust mechanism** — get it right and the engine is trusted; an opaque score would be abandoned regardless of correctness.
6. **Solo-author disengagement is the dominant project risk**, and the build sequence (server from day one because it's the fun/engaging part; lean entity set; prove the vertical slice first) is the right mitigation.
7. **Replacing OmniFocus for the author's real daily use is a valid and sufficient success bar** for v0.5 — no external metrics required at this stage.