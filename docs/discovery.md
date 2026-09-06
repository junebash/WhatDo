# Discovery Document — WhatDo

> **Status:** Historical discovery record. Product decisions were resolved in
> [`prd.md`](prd.md), and the later native-client platform assumption was superseded by the
> TypeScript/PWA architecture in [`architecture.md`](architecture.md). Statements below describe
> the original exploration, not current implementation or backlog.

---

## 1. North Star

> Maximum expressive power at **planning** time, so that at **engage** time the world collapses to a single, obvious next action. The flexibility is the cost paid so the path can be clear.

The Dune framing, kept on purpose: there are countless tangled ways things could go; the product's job is to surface the _one clear path_ through the chaos so it doesn't have to be recomputed in your head every time.

**One-sentence thesis:** GTD's capture/clarify/organize discipline on the front end, Taskwarrior's urgency engine on the back end, as an anti-analysis-paralysis tool.

---

## 2. Problem Statement

GTD is strong at capture and organization and **deliberately vague at "engage"** — it tells you to pick the next action by context + time + energy + intuition, with no ranking. For a brain prone to analysis paralysis, that open-endedness is a trap: too many equally-valid options → freeze.

Existing tools each miss a piece:

- **OmniFocus** — excellent capture/organize, no opinion at engage (by design), no computed urgency, no custom fields, weak goal/area modeling.
- **Taskwarrior** — superb urgency engine, weak GTD structure and no native Apple-grade UI.
- **Things / Reminders / Todoist** — opinionated and pleasant, but not built for this synthesis.

The wound being closed: **the engage step's vagueness.** Bolt a deterministic, _explainable_ urgency ranking onto a rigorous GTD structure so "what do I do right now" has one defensible answer.

---

## 3. Audience

- **Primary customer: me.** MVP serves my workflows exactly, honed with a fine-toothed comb.
- **Secondary: sellable later.** Build it right for one user first; productize once the workflows are proven. This ordering is a deliberate risk-management choice — the #1 project risk is solo-author disengagement, so the build sequence optimizes for _staying engaged_, not for market-readiness.

---

## 4. Domain Model

### Entity types (Stance A: strongly-typed)

Sanity is enforced by **types**, not by runtime validation. Complexity is allowed; nonsense is not ("logical spaghetti"). An action can never be a parent to a goal — that's unrepresentable, not merely discouraged.

Candidate entities: **Area**, **Goal**, **Project**, **Action**.

- **Area** — area of responsibility / focus (GTD sense). Nests (e.g. Personal → Health → Physical/Mental). Cross-cutting, ongoing, not "completable."
- **Goal** — aspirational outcome (e.g. "lose weight"). _See open question Q1 — goal-vs-project distinction is unresolved._
- **Project** — has a concrete deliverable and a finite end.
- **Action** — the executable unit; what the engage view ranks. Nests (sub-actions).

### Containment — **OPEN, top priority (Q2)**

Two candidate models, both argued for during discovery:

**Model A — Full m2m / object graph.** Projects in multiple areas and multiple goals; actions in multiple projects or none; everything nests with multiple parents. Maximally flexible.

**Model B — Single-parent containment + typed cross-links.**

- An action has **one** parent (project or area).
- A project has **one** parent (project or area).
- An area has **one** parent area.
- Separately, a narrow **typed relationship link table** for action↔action relations (`blocks`, `relates-to`, etc.).

Tradeoffs to weigh during refinement:

- Model B gives **one inheritance path to root** → urgency breakdown is a single chain (trivial to display). Model A requires "max coefficient across all paths" → multi-path breakdown UI.
- Model B makes containment edits **clean single-field LWW** (no silently-dropped set memberships under offline sync). Model A's relationship-as-array storage can **lose memberships** on concurrent offline edits under per-field LWW.
- Model A matches the original "it's an object graph, set it up however my brain works" instinct; Model B is dramatically saner to sync and reason about.

**Invariant either way: the structure is a DAG.** Cycles are forbidden and rejected at edge/parent creation (otherwise the urgency walk and cache invalidation never terminate).

### Relationship links

Independent of containment: typed action↔action links (`blocks`, `relates-to`). This is a deliberate, bounded "edge" — a specific link table, not a general first-class edge system. _Whether areas/projects also get "related to" links is open (Q5)._

---

## 5. Urgency Engine

Modeled on Taskwarrior: `urgency = Σ (coefficient × term)`.

**Terms / coefficient sources (all configurable):**

- Due-date proximity
- Age
- Tags — each tag carries a configurable coefficient
- Priority — configurable coefficient
- Blocking status — configurable coefficient
- Specific projects — a _particular_ project can carry a coefficient (not "has a project" as a flag)
- Custom fields — and **individual field options** can each carry their own coefficient

This per-field / per-option configurability is the intended **power-user differentiator**.

**Inheritance:** an action inherits its ancestors' coefficients. Where multiple sources apply, **take the highest** (max). Possibly user-configurable later; start with max. _(Under Model B this is a single chain; under Model A it's max-across-paths — see Q2.)_

**Visibility — mandatory, not polish:** the engage view must **show its work** — e.g. "urgent because: due in 2 days (+8.0), inherited from goal X (+3.0), tag @phone (+1.5)." An urgency engine you can't trace is one you won't trust, and an untrusted engine is worse than none.

---

## 6. Architectural Cornerstones (LOCKED)

Write these verbatim into the PRD; they constrain everything downstream.

1. **Urgency is a materialized, derived value** — never user-editable, never persisted to sync, recomputed on **(input-change ∨ time-tick)**. It depends on current time (due proximity, age), so it's a TTL-or-event-invalidated computed value (a per-action materialized view), invalidated by upstream coefficient/date changes and by the daily roll-over.

   - Consequence: **coefficients and dates sync; computed urgency never enters the sync log.** Two devices offline for different durations computing different urgency for the same untouched action is _not_ a conflict — it's just clocks differing on a pure view-layer function. The sync engine never reconciles urgency.

2. **Sync is offline-first and server-authoritative**, Linear-style:

   - Clients perform **optimistic mutations** offline.
   - The **server orders transactions** (source of truth); clients reconcile against server order on reconnect.
   - **Per-field last-writer-wins.** **No CRDTs** (Linear doesn't use them either; server ordering is the tiebreak, so device clocks needn't be perfectly synced for correctness).
   - **Mutations are the unit of sync**, not records — an append-only log of small replayable ops.
   - **Every entity carries a stable, client-generated UUID** assigned at creation, offline. No server-assigned autoincrement IDs.

3. **Type system enforces structural sanity.** Illegal graphs (e.g. action-contains-goal) are unrepresentable. The structure is a **DAG**; cycles rejected at creation.

4. **One "View" model serves both planning and engage.** A View = `(filter predicate, sort spec, grouping, display mode)`. Planning and engage differ only by display mode (outline/tree vs. flat ranked list). This single concept satisfies both "more customizable than OmniFocus perspectives" and "engage preset buttons."

---

## 7. Planning vs. Engage

Two distinct activities, same underlying View model.

- **Planning** — see hierarchies, relationships, the full graph. Outline/tree displays. Where complexity lives.
- **Engage** — "what should I do right now?" A configurable, filtered, **urgency-sorted list** (Taskwarrior-style: show as many as you asked for, ranked). Filter on _anything_ — context, energy, time available, area, etc. Saveable as **presets** (one-tap buttons at the top). Not opinionated about _one_ vs _N_; configurable. Stays out of the way once set up.

The engine never forces a methodology lecture; it lays out tools and lets you arrange them (OmniFocus's restraint, kept).

---

## 8. Scope

| Phase     | In                                                                                                                                                                                                                                                                                                                   |
| --------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **MVP**   | macOS + iOS + server. Core entities with nesting (containment model per Q2). Full Taskwarrior-style urgency engine w/ coefficient inheritance + **visible breakdown**. Saved-query Views (planning + engage). **Quick-capture / inbox as a first-class, early-built feature.** Offline-first sync (the slice below). |
| **v1.5**  | Recurring actions (Taskwarrior-style cadence; interacts with due-proximity term).                                                                                                                                                                                                                                    |
| **v2**    | Habits (first-class, w/ streaks/cadence), Kanban view.                                                                                                                                                                                                                                                               |
| **Later** | Android, web, Linux, Windows clients.                                                                                                                                                                                                                                                                                |

**First vertical slice (definition of "MVP works"):** create an action on one client → it syncs through the server → appears on the other client → with a coefficient I set → showing up urgency-sorted in one engage view. Everything else hangs off proving this end-to-end.

**Explicitly cut from MVP:** habits, kanban, recurrence, collaboration, multi-user.

**Stack:** end-to-end Swift, all platforms. Shared domain logic as a Swift package across clients. The server is in from day one — both because it's the fun part that keeps the author engaged, and because threading sync through from the first commit prevents an architectural corner (the data model must be **sync-shaped from commit one**).

---

## 9. Open Questions (prioritized)

| #      | Question                                                                                                                                              | Why it matters                                                                              | Notes                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| ------ | ----------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Q1** | **Goal vs. Project — are they distinct types or one type wearing two hats?**                                                                          | Load-bearing for the urgency walk and for whether "goal" earns its existence.               | Research Linear's initiative-vs-project distinction. Linear: a **project** has a concrete deliverable + finite end; an **initiative** is a pure _grouping_ of projects with no work items of its own, progress _derived_ from children. Following that → goals own no actions directly (Goal→Project→Action strictly), goal = aggregator. Contradicts the in-discovery instinct that a goal should have ≥1 direct action child. **Decide with eyes open.** |
| **Q2** | **Containment: full m2m object graph (Model A) vs. single-parent + typed links (Model B)?**                                                           | Determines inheritance-path complexity, breakdown UI, and offline set-merge data-loss risk. | See §4. Strong simplicity argument for B; flexibility argument for A. The single most consequential unresolved decision.                                                                                                                                                                                                                                                                                                                                   |
| **Q3** | Goal's place in the containment scheme — does a goal sit _inside_ an area (e.g. "lose weight" under Health), or strictly orthogonal to the area tree? | Changes legal paths in the urgency walk.                                                    | Tied to Q1. In-discussion instinct: a goal has ≥1 area parent.                                                                                                                                                                                                                                                                                                                                                                                             |
| **Q4** | Can an action ladder **directly** to a goal, or must goal-linkage always route through a project?                                                     | Changes legal urgency paths.                                                                | Tied to Q1/Q3.                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| **Q5** | Do areas/projects get "related-to" links, or are typed relationship links **action-only** (blocks/relates)?                                           | Scope of the relationship link table.                                                       | "Related areas" felt weaker than "related/blocking tasks" in discovery.                                                                                                                                                                                                                                                                                                                                                                                    |
| **Q6** | Relationship storage: typed link table at the DB level — confirm shape and which relation types ship in MVP (`blocks`, `relates-to`, others?).        | Sync granularity for relations.                                                             | Leaning: blocks + relates-to.                                                                                                                                                                                                                                                                                                                                                                                                                              |
| **Q7** | Inheritance combine rule — start with **max**; expose user-configurable (sum/max/override) later?                                                     | Predictability of urgency.                                                                  | Start simple (max), revisit.                                                                                                                                                                                                                                                                                                                                                                                                                               |
| **Q8** | Naming / product identity.                                                                                                                            | —                                                                                           | No name yet.                                                                                                                                                                                                                                                                                                                                                                                                                                               |

---

## 10. Anti-Goals / Guardrails

- **No methodology hand-holding.** No "let me show you how to GTD" walkthroughs at review or anywhere. Lay out the tools; let them be picked up as needed.
- **No forced prioritization workflow.** Urgency is computed and _explained_, not imposed as mandatory triage ceremony.
- **No review nagging.** Optional review reminders at most; nothing that bugs you.
- **No untraceable urgency.** If the engine can't show why something ranked where it did, it doesn't ship.

---

## 11. How Might We (generative discovery questions)

Reframings of the doc's core _tensions_ as open, solution-agnostic questions to ideate against. Deliberately excludes the locked cornerstones (§6) and the A-vs-B decisions (§9) — those need a **decision**, not divergent ideation; HMW-ing them would just defer a needed call.

_(Placement note: thematically these sit best right after §2 Problem Statement; left here to avoid renumbering — move during hand-pass if you like.)_

- **HMW** let planning hold arbitrary complexity while engage collapses to a single obvious next action? _(central paradox)_
- **HMW** make a _computed_ urgency ranking trustworthy enough to act on without re-checking it in our head?
- **HMW** surface _why_ an action ranks where it does, at a glance, so the ranking stays traceable?
- **HMW** dissolve the freeze at GTD's engage step when many options are equally valid? _(narrow version of the central paradox — the moment of choosing; fold into the above if it drifts broader)_
- **HMW** allow intense structural complexity while making nonsensical structure impossible to build?
- **HMW** let someone collapse the world to "doable right now — here, with this much time and energy" in one tap?
- **HMW** be opinionated about the next action without lecturing about methodology?
- **HMW** make capture frictionless enough that nothing is lost between thought and inbox?
