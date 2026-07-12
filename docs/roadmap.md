# WhatDo v0.5 Roadmap — P6 through P19

> **Status:** Adopted 2026-07-11. Successor to the never-committed conversational
> roadmap whose anchors (P5/P8/P10/P13) appear in committed code comments and the
> TODO tree — see [Anchor mapping](#anchor-mapping). Produced by adversarial
> planning: three competing sequencing philosophies (usable-app-first,
> retrofit-cost-first, engagement-first) argued to a synthesis, which was then
> red-teamed and revised. Key rulings are recorded in
> [Sequencing rationale](#sequencing-rationale).
>
> **Baseline:** P1–P5 (vertical slice + domain expansion) are done. The sync
> core, single-parent containment, status categories, Action↔Project
> conversion, and a 2-term urgency engine exist and are well tested; everything
> above that core — full engine, engage predicate, Views, product UI, capture,
> review, notifications, tags, links, iOS — does not. See PRD §8 for scope and
> §13 for the acceptance bar (ten OmniFocus-replacement workflows + 30
> consecutive OmniFocus-free days).

---

## Sequencing rationale

The shape, and the adjudications that produced it:

1. **Real capture/triage ships before domain completeness (P6).** Capture and
   clarify depend only on the existing domain — not on the complete engine,
   new fields, or the ledger. Stacking headless phases before first use is the
   PRD's #1 named risk (solo-author disengagement) in schedule form.
2. **The domain/sync tax is paid in two batched passes (P7 scalars, P8
   entities), once.** Every field touches five modules in parity; dribbling
   fields across the roadmap multiplies that cost and forces UI rework. Tags
   and Energy are *entities* (membership must sync as create/delete mutations,
   never arrays — PRD §8.1's membership-loss trap), so they are costed like
   the Link entity, not like scalar fields.
3. **The UrgencyLedger is built once, complete, against the finished engine
   (P9 → P10), before Engage exists.** A partial-and-visible ledger risks
   discrediting the product's trust mechanism during the exact window trust is
   formed (PRD §12 assumption 8); a complete ledger hidden behind many more
   phases delays the payoff for no gain. The debug harness hosts it until
   Engage arrives.
4. **Engage never ships ungated.** The first "what do I do right now" must not
   contain on-hold/deferred/blocked junk — that failure breaks trust
   categorically. The §8.5 predicate (P11) precedes the Engage surface (P12).
5. **Inbox/clarify always precedes Engage.** Captures must never pile into a
   Triage black hole with no UI to file them.
6. **The iOS storage boundary is de-risked in two spikes, matched to what each
   platform can actually prove.** A macOS multi-writer spike in P6 retires
   WAL/lock contention only; the iOS-only failure modes (data-protection
   locking the App-Group store, extension memory ceiling) get their own spike
   as the first task of P15.
7. **The 30-day acceptance clock is honestly late (P19).** Two of the ten §13
   workflows are iOS-only; until phone capture works, the author keeps
   OmniFocus open and the clock resets. Informal dogfooding starts at P6 and
   goes full-loop at P12 — deliberately distinct from the formal clock.

---

## Phases

### P6 — Real shell: capture, triage, clarify, container creation

**Goal:** the author captures, clarifies, and files real tasks into real
containers in the real app — on the store the whole system will keep using.

- [ ] Enroll in the Apple Developer Program + provision the App Group ID.
      External dependency (approval can take days–weeks); gates the App-Group
      store here and both iOS phases (P14/P15). Start day one. **← riskiest**
- [ ] Stand up the App-Group-located SQLite store and build the macOS app
      directly on it (not beside it), so P14 needs no store relocation.
- [ ] macOS multi-writer spike — retires **WAL/lock contention only**;
      explicitly does not cover iOS data-protection or extension memory limits
      (see P15).
- [ ] Three-region window shell (sidebar stub / content / inspector region) per
      the design handoff.
- [ ] ⌘N quick-capture sheet + true global shortcut, writing through the shared
      mutation path the Share Extension will reuse.
- [ ] Inbox/Triage surface: Triage list + "file into…" parent picker; build the
      reusable tree-picker here (Planning reuses it in P13).
- [ ] Minimal container creation (new Area / new Project) — types, mutations,
      and tables already exist; UI affordance only.
- [ ] Inline fields panel (minimal): title, status, parent. (Not the
      "Inspector" — the design handoff reserves that name for the urgency
      ledger.)
- [ ] Project On Hold ⇄ Active toggle.
- [x] Update stale phase references in committed code/docs to the new IDs
      (applied with this roadmap's adoption commit — see
      [Anchor mapping](#anchor-mapping)).

**Deps:** none. **Exit:** capture via global shortcut → lands in Triage →
create a new Area → file into it, never touching the debug harness; multi-writer
spike green. **§13:** #1, #2, #10 (partial).

### P7 — Domain batch A: scalar fields

**Goal:** land the scalar fields in full sync parity, in one five-module pass,
so no later phase reopens this wire format.

- [ ] Defer / due / planned dates (each: SharedModels + SharedMutations +
      DatabaseClient + ServerDatabase + tests; batch the folds). **← riskiest**
      (mechanical but broad — three fields × five modules in parity)
- [ ] time-available (seconds) on Action.
- [ ] `urgencyCoefficient` (specific-node coefficient) on Area/Project.
- [ ] Surface each field in the P6 inline fields panel as it lands (keeps the
      grind visible on real data).
- [ ] Extend the live-server integration slice to round-trip all scalars.

**Deps:** P6. **Exit:** `just verify-slice` green; all scalars round-trip
across two clients. **§13:** none directly.

### P8 — Domain batch B: entity fields — Tags, Energy, Links

**Goal:** land every entity-shaped domain object whose membership/edges must
sync as create/delete mutations (never arrays — the membership-loss trap,
PRD §8.1), paying the entity tax once.

- [ ] Tag entity + assignment edge (assign/unassign as mutations) + per-tag
      coefficient — full five-module sweep, costed like the Link.
- [ ] Energy: user-configurable, reorderable option set (an entity whose
      ordering syncs; PRD §8.2) + Action assignment — costed like the Link.
- [ ] Link entity (`blocks` / `relatesTo`): edge table, wire format, Postgres
      migration + folds; Area-can-never-block enforced at the type level.
- [ ] Combined containment + `blocks` cycle detection (client + server parity)
      — its own session, and a go/no-go checkpoint (see
      [Residual risks](#residual-risks) #2). **← riskiest**
- [ ] Extend the integration slice to round-trip a tag assignment, an
      energy-option reorder, and a blocks-link.

**Deps:** P7. **Exit:** tag assign/unassign, energy reorder, and a blocks-link
all round-trip as mutations across two clients; an Area `blocks` edge doesn't
compile. **§13:** none directly.

### P9 — Urgency engine completion (ship-gate logic)

**Goal:** complete all 8 urgency terms and prove them headless, before any
ledger UI.

- [ ] The 6 missing terms: due-proximity, per-tag, blocking boost (incl.
      project-blocker → available-actions propagation), node-coefficient
      inheritance (max combine), planned-date three-phase, inbox/Triage
      modifier. **← riskiest** (blocking × inheritance is the interaction most
      likely to mis-sum)
- [ ] Per-term fixture tests, plus one combined fixture: blocks-chain +
      deferred item + inherited coefficients.

**Deps:** P8. **Exit:** the combined fixture sums to exactly the PRD-predicted
per-term values, headless. **§13:** none directly.

### P10 — Design tokens + components + UrgencyLedger/Inspector (ship-gate UI)

**Goal:** render the full, hand-checkable UrgencyLedger — once — against the
finished engine, hosted on the current selection until Engage exists.

- [ ] Design-tokens module (colors, type, spacing, SF Symbols mapping) — paid
      once.
- [ ] Shared components: StatusPill, PriorityFlag, EnergyMeter, UrgencyScore.
- [ ] UrgencyLedger (add-vs-reduce ink, heat color on the total only) +
      Inspector pane; every term traced, blocking chains named. **← riskiest**
      (trace fidelity to the design handoff)

**Deps:** P9. **Exit:** selecting any action shows a hand-checkable 8-term
breakdown matching the P9 fixture values. **§13:** none directly (PRD §8.3
ship gate).

### P11 — Visibility predicate + View/preset infrastructure

**Goal:** the pure gating logic and the View model, before any surface renders
them.

- [ ] §8.5 visibility predicate as one pure function (status, defer, blocked
      via P8 links, ancestor-Active); test the
      status × defer × blocked × ancestor matrix. **← riskiest** (must be the
      single source of truth for "blocked," shared with P9's blocking term)
- [ ] View model (filter / sort / grouping / display mode / include-inbox) +
      saveable-preset persistence; default Today preset.

**Deps:** P8–P10. **Exit:** predicate matrix tests pass; a preset persists and
reloads. **§13:** #8 (infrastructure).

### P12 — Engage surface — full-loop dogfood ignition

**Goal:** ship the gated Engage + Today so the app answers "what do I do right
now," wiring in the P10 ledger.

- [ ] Engage surface, Ledger layout only (Focus/Ranked deferred to polish);
      filter row (priority/tags/energy/time — all fields exist; build once);
      inline expand drives the P10 Inspector; Mark done / Plan.
- [ ] View-configuration / preset-editor UX (create/name/edit
      filter + sort + grouping + display + include-inbox). **← riskiest** —
      the design handoff **lacks this surface**; it must be designed before it
      can be built (a design gap, not just a plan gap).
- [ ] Known, accepted window: parent actions remain completable with open
      children until the terminal guard lands in P16.

**Deps:** P11. **Exit:** the author opens to Today each morning and it names
real, correctly-gated work; on-hold/deferred/blocked items are absent.
**§13:** #4, #8.

### P13 — Planning surface

**Goal:** the outline for sweeping available work and setting planned dates.

- [ ] Planning outline reusing the P6 tree-picker; All/Available toggle;
      exclusion-reason pills wired to the P11 predicate; container creation
      (reuse the P6 affordance); set planned dates inline. **← riskiest**
      (exclusion-pill correctness across a deep tree)

**Deps:** P11, P12. **Exit:** sweep available tasks in Planning, set planned
dates, see exclusion reasons on hidden items. **§13:** #3.

### P14 — iOS target standup

**Goal:** a real iOS app on the phone, sharing the domain/sync packages, on the
App-Group store.

- [ ] iOS Tuist target sharing the domain/sync packages; App-Group entitlement
      (ID provisioned back in P6). **← riskiest** (module-boundary breaks when
      the macOS-shaped packages first compile for iOS)
- [ ] Thin iOS app: Inbox + Engage (read + Mark done) + a capture button on
      every top-level screen, writing through the shared mutation path.

**Deps:** P6 (enrollment/store), P7–P8 (field set), P11–P12 (shared view
models). **Exit:** capture from any iOS screen → item syncs to Mac Triage.
**§13:** #5.

### P15 — Share Extension

**Goal:** share-sheet capture from any app, proven to survive the iOS process
boundary.

- [ ] iOS extension spike, first: write-while-locked / low-memory. Prove a
      Share Extension can write to the App-Group SQLite while the device is
      locked (data-protection class) and under the extension memory ceiling
      without dying mid-write. If it fails, the fix IS the deliverable.
      **← riskiest**
- [ ] Share Extension writing a capture mutation into the App-Group
      mutation-log store, wired to the full P8 field set.
- [ ] Live round-trip: share from iPhone Safari → Triage item on Mac after
      sync.

**Deps:** P14. **Exit:** share from a locked iPhone → the item survives and
appears in Mac Triage. **§13:** #6.

### P16 — Data-integrity guards: lifecycle + cascade delete

**Goal:** lock data integrity before real-data cutover, now that the author has
hands to trigger these failure modes. *(Absorbs the old P8 and P13 anchors.)*

- [ ] Terminal-requires-descendants-resolved (client + server parity) — closes
      the P12 accepted window.
- [ ] "Resolve/cancel remaining N" as ONE atomic batched mutation (FU-11
      precedent), never N racing writes; offline-race test.
- [ ] Cascade delete (PRD §8.10): recursive per-child tombstones (parity);
      atomic fold incl. crash-mid-cascade test; confirmation naming the
      affected count; link-endpoint cleanup on deleted nodes. **← riskiest**
- [ ] Harden On Hold ⇄ Active.

**Deps:** P8, P12. **Exit:** deleting a 3-level tree leaves zero orphans across
two clients; terminal guard + atomic bulk-resolve pass under offline race.
**§13:** #10 (fully).

### P17 — §13 closers: notifications + review

**Goal:** close the last two acceptance-workflow gaps.

- [ ] Notifications: local scheduling off due/planned/defer with independent
      per-type toggles (PRD §8.9); reschedule on edit and on launch;
      manual-fire test. **← riskiest** (scheduling correctness across edits)
- [ ] Review: review checklist/frequency/next-review fields on Area/Project
      (small full-stack wire); Review surface; sidebar badge (PRD §8.8).

**Deps:** P7, P12. **Exit:** all ten §13 workflows demonstrably pass in
isolation. **§13:** #7, #9.

### P18 — OmniFocus data migration (decide first)

**Goal:** get the author's real backlog into WhatDo — or decide not to.

- [ ] First: decide importer vs. manual re-entry. **Recommendation: manual
      re-plan.** WhatDo has no sequential containers, so an importer must
      *synthesize* blocks-links from OmniFocus sequential-project ordering — a
      lossy heuristic the author would audit item-by-item anyway; a fresh GTD
      re-plan doubles as the first real trust-building pass through the
      engine, and it collapses this phase to near zero. Choose the importer
      only if the backlog is too large to re-enter.
- [ ] If importer: parse the OF export, map fields (projects/areas/tags/dates/
      flags), synthesize blocks-links from sequential ordering, dedupe, and
      dry-run diff before writing. Own project; budget 3+ sessions.
      **← riskiest** (sequential→blocks synthesis)
- [ ] If manual: fold into P19's cutover.

**Deps:** P8, P16. **Exit:** the author's real active projects exist in WhatDo.
**§13:** none directly.

### P19 — CI, cutover, coefficient tuning & the 30-day clock

**Goal:** protect the acceptance window, go live, run the bar.

- [ ] GitHub Actions: `just test` + `just verify-slice` against ephemeral
      Postgres; gate on the parity tests. Do this first — regressions during
      the 30-day window kill morale.
- [ ] Walk all ten §13 workflows end-to-end on real data; fix gaps.
- [ ] Tune T-PD / T-INB / T-BLOCK / T-AGE (PRD §11) against real dogfooded
      data.
- [ ] Start the 30-day OmniFocus-free counter. **← riskiest** (disengagement,
      not code)

**Deps:** P6–P18. **Exit:** all ten workflows pass AND 30 consecutive
OmniFocus-free days elapse → declare v0.5.

---

## Milestones

| Milestone | When | Honest definition |
|---|---|---|
| **First real dogfooding** | end of **P6** (partial) | Capture + triage + clarify + container creation, desktop only, on the real store. "What do I do right now" is not answered until P12; capture-anywhere not until P14/P15. Don't claim daily-driver status before P12. |
| **Full-loop dogfooding** | end of **P12** | Capture → triage → gated Engage with the complete ledger. Informal "personal daily driver" — bank the motivation here; explicitly distinct from the formal clock. |
| **30-day clock starts** | start of **P19** | Requires all ten §13 workflows passing in daily use: iOS #5/#6 (P14/P15), notifications #7 + review #9 (P17), integrity locked (P16), real data present (P18). Absent any, the author reopens OmniFocus and resets the clock. |
| **v0.5 done** | **P19 exit** | All ten pass AND 30 consecutive OmniFocus-free days. Calendar-wise: clock-start + 30 days. |

## §13 workflow coverage

| # | Workflow | Phase |
|---|---|---|
| 1 | Capture via global keyboard shortcut | P6 |
| 2 | Triage / clarify / organize from the inbox | P6 |
| 3 | Sweep available tasks, set planned dates | P13 (dates land P7) |
| 4 | "Today" view and engage | P12 |
| 5 | Quick-capture button on phone from any view | P14 |
| 6 | Share sheet → inbox (iOS) | P15 |
| 7 | Configurable defer/due/planned notifications | P17 |
| 8 | Set up a new perspective/view flexibly | P11 (infra) + P12 (editor UX) |
| 9 | Review off the badge | P17 |
| 10 | Move projects between On Hold and Active | P6 (toggle) → P16 (hardened) |

## Anchor mapping

The prior roadmap was never committed, but its phase IDs live in committed code
comments and the historical TODO tree (now retired — see below). Old → new:

| Old anchor | Content | New phase |
|---|---|---|
| P5 | Domain expansion | Done (precedes this roadmap) |
| P8 | Status lifecycle / terminal-requires-descendants-resolved | **P16** |
| P10 | Clarify/file-it + container-creation UI | **P6** |
| P13 | Sync hardening / cascade delete | **P16** |

Live references were retargeted when this roadmap was adopted
(`Sources/SharedMutations/MutationValidation.swift`,
`Tests/ServerDatabaseTests/ServerDatabaseTests.swift`).

The local `TODO/` tracker was retired on 2026-07-11 in favor of Linear (team
**WhatDo**, project *WhatDo — v0.5 MVP*); its archived task files (`FU-NN` /
`FX-NN`, still cited in code comments) live in git history — recover them with
`git log --all -- TODO/`. Those historical files retain old phase IDs —
resolve them through the table above.

## Residual risks

1. **The headless stretch P7–P10 (scalars → entities → engine → ledger) sits
   between first use (P6) and full-loop dogfood (P12), and the formal clock is
   at P19.** This is the PRD's #1 risk in schedule form. *Watch-signal:*
   days-since-last-real-capture climbing during P7–P10. *Valves:* fields
   surface live in the P6 inline panel as they land; treat P12 as an explicit
   informal milestone to bank motivation.
2. **P8's combined containment+blocks cycle detector is a genuinely new graph
   problem** that can blow its budget and slip every payoff phase after it.
   *Watch-signal:* the detector passing ~2 sessions without a green parity
   test. *Valve (contingency only):* ship `relatesTo` first and defer `blocks`
   + the blocking term to a fast-follow — but then P12's Engage must be
   explicitly labeled "blocking-unaware" so leaked blocked items read as a
   known limitation, not a bug.
3. **Apple Developer Program enrollment (P6) is an external gate on the
   storage foundation** — App-Group entitlements need a provisioned App Group
   ID, which needs an approved paid membership (days–weeks). *Watch-signal:*
   enrollment unapproved by the time the shell is otherwise ready.
   *Mitigation:* start enrollment on day one of P6, before writing shell code.

## Known design gap

The design handoff specifies preset *pills* but no **view-configuration /
preset-editor** surface, which §13 workflow #8 requires. This must be designed
before P12 builds it.
