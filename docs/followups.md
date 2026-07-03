# Follow-ups

A local backlog of deferred work, kept in-repo so it survives regardless of
Linear tier limits. Seeded from the **P5 code review** (range `ed4dff6..HEAD`,
3-angle-plus finders + an independent Fable second pass), 2026-07-02.

Each item has a stable local id (`FU-NN`). When an item also lives in Linear,
its `JB-xxx` is noted; when a milestone already scopes it, that's noted instead
of minting a new item. Line numbers are indicative (pre-fix) and may drift.

Priority: 🔴 urgent · 🟠 high · 🟡 medium · ⚪ low.

## Index

| ID | Title | Pri | Linear | Status |
|----|-------|-----|--------|--------|
| FU-01 | Completing a captured Triage action dead-ends (no clarify step) | 🔴 | JB-329 | Open |
| FU-02 | Reject re-parenting under a deleted/tombstoned parent | 🔴 | JB-330 | Open |
| FU-03 | Harden Action↔Project convert validation (cycle + orphaned children) | 🔴 | JB-331 | Open |
| FU-04 | `SyncRejectionReason`: degrade unknown wire reasons to `.other` | 🟠 | JB-332 | Open |
| FU-05 | P5 tech-debt: structural duplication (FieldChange / convert folds / JSONB) | 🟡 | — (blocked: free limit) | Open |
| FU-06 | Delete-before-create divergence (reference tombstones, SQL folds no-op) | 🟡 | — (blocked) | Open |
| FU-07 | Convert folds untested on the client + Postgres | 🟡 | — (blocked) | Open |
| FU-08 | Silent/loose convert & create at an occupied UUID | ⚪ | — (blocked) | Open |
| FU-09 | `fieldKey` disjoint-id rationale invalidated by same-UUID convert (latent) | ⚪ | — (blocked) | Open |
| FU-10 | Minor consistency nits (`?? Int.min` vs `?? 0`; unqualified `ID<Area>`) | ⚪ | — (blocked) | Open |

**Already scoped in a later milestone (no new item needed):**

- Container **cascade-delete** via per-child tombstones (PRD §8.10) → **P13 · Sync hardening**.
- **Terminal-requires-descendants-resolved** validation + one-tap bulk resolve (PRD §8.4) → **P8 · Availability, status & engage predicate**.

---

## FU-01 · Completing a captured Triage action dead-ends 🔴 (JB-329)

A bare capture lands in Triage, parentless (§8.4). §8.1/§8.4 require a
non-Triage action to have a parent, so `MutationValidation.containmentReason`
correctly rejects `Triage → Done` with `.missingParent`. But the engage list
shows a **Complete** button on every row and the MVP has **no clarify /
parent-assignment UI**, so a captured item can never be completed.

- `Sources/ListFeature/ListFeature.swift:135` — `complete(_:)` on a parentless Triage row always rejects.
- `Sources/SharedMutations/MutationValidation.swift:244` — rule is PRD-correct; the gap is UX/scope.

The silent half is already fixed (`35cc069`): the reject now surfaces in a
banner. This item is the remaining **product decision**:

1. Add a minimal clarify step (assign parent → graduate out of Triage), per §8.7 (overlaps P10).
2. Allow completing/cancelling a Triage item directly (exempt terminal statuses from the parent rule, like Triage) — needs a PRD amendment.
3. Disable/hide Complete on Triage rows until clarified (stopgap).

**Done when** the behavior is chosen + implemented, with a test completing a captured item end-to-end (not a pre-parented seed).

## FU-02 · Reject re-parenting under a deleted/tombstoned parent 🔴 (JB-330)

`containmentReason` only checks a non-Triage action's parent is **non-nil**,
never that it's a **live** container. PRD §8.10 explicitly requires rejecting "a
reference to a tombstoned entity; re-parenting under a deleted subtree."

- `Sources/SharedMutations/MutationValidation.swift:244`

**Scenario:** Device 1 `createProject P`, `createAction X parent=.project(P)`.
Device 2 `delete P`. At the server P's delete orders first; X's create then
validates against current state — `resultingParent != nil` so `.missingParent`
passes → X accepted under a tombstoned project (dangling non-Triage action).

**Notes:** needs a parent-existence lookup threaded into `MutationValidation`
(mirroring how JB-277 threaded `containerParent`), supplied by all four folds,
enforced at write **and** reconcile. Related structural work sits in P13 —
decide whether it lands here or there.

## FU-03 · Harden Action↔Project convert validation 🔴 (JB-331)

Two gaps in the same-UUID convert op (JB-278).

**Gap 1 — convert bypasses the cycle check.** `containerEdit(_:)` returns `nil`
for `.convertToProject`/`.convertToAction`, so `cycleReason` never runs for a
convert even though `convertToProject` re-materializes a container that
inherits the source's parent edge.
- `Sources/SharedMutations/MutationValidation.swift:338`
- Sequence: `createProject A`; `createProject B parent=A`; `convertToAction A`; `setFields A parent=.project(B)`; `convertToProject A` → A.parent=B while B.parent=A, a stored cycle accepted.

**Gap 2 — convert orphans children.** `applyConvertToAction` (+ SQL twins)
removes the project node but never rejects/reparents when it's a parent
endpoint, silently orphaning children into dangling edges.
- `Sources/SharedMutations/WorldState.swift:315`
- Sequence: `createProject P`; `createProject C parent=P`; `convertToAction P` → C.parent still `.project(P)`, no longer live.

Not MVP-reachable yet (convert isn't wired into the UI); P10 will expose it.
**Done when** convert ops are cycle-checked and can't orphan children, with tests for both sequences.

## FU-04 · `SyncRejectionReason`: degrade unknown reasons to `.other` 🟠 (JB-332)

The enum's doc promises unknown future reasons "round-trip through `other(_:)`",
but it uses **synthesized** `Codable`, which throws `DecodingError` on an
unknown case key instead of falling back. P5 added `.missingParent`, exercising
the gap.

- `Sources/SharedAPI/SyncError.swift:43`

**Scenario:** a pre-P5 client pulls a response whose reason is `.missingParent`
from a newer server → the whole response fails to decode rather than degrading
to `.other`. Bites on any client/server version skew.

**Done when** a custom `Codable` maps unknown reasons to `.other(<detail>)`,
with a test decoding a synthetic unknown case; existing `rejectionReasonRoundTrip` still green.

## FU-05 · P5 tech-debt: structural duplication 🟡 (blocked in Linear)

Maintainability, not correctness. Bundle; split if worked separately.

1. **Flat `FieldChange` enum** (`Sources/SharedMutations/FieldChange.swift:38`) — one case per (kind, field) forces ~12 parallel exhaustive switches across the four folds, each with an "unreachable foreign-kind" no-op arm; adding a 4th entity breaks them all at once, and the no-op arms silently swallow mispaired writes. Consider nesting per-kind field enums so each applier is exhaustive over only its own kind.
2. **Convert semantics hand-copied across six sites** (`Sources/SharedMutations/WorldState.swift:304` + the convert arms in `DatabaseClient` and `PostgresMutationStore`) — only the field mapping is shared; extract a shared convert-semantics seam like JB-277's `containerParent` closure.
3. **Six near-identical JSONB parent helpers** (`Sources/ServerDatabase/PostgresMutationStore.swift:731`) — collapse to two generics (`encodeJSONB`/`decodeJSONB`).

**Done when** duplication drops without changing fold behavior (existing tests green).

## FU-06 · Delete-before-create divergence 🟡 (Fable pass; blocked in Linear)

`WorldState.applyDelete` inserts into the tombstone set **unconditionally**;
both SQL folds run `UPDATE … SET tombstoned = true` that matches no row and
records nothing. So the log `[delete X, create X]` diverges: the reference
treats X as never-live (tombstone is terminal), while the client and Postgres
folds leave/​make X live.

- `Sources/SharedMutations/WorldState.swift:~184`
- `Sources/DatabaseClient/DatabaseClient.swift:~310`
- `Sources/ServerDatabase/PostgresMutationStore.swift:~440`

Unreachable in a server-ordered log (validation rejects delete-against-unknown),
but the client's optimistic path deliberately skips existence checks, so an
enqueued delete for an id whose create hasn't landed takes the divergent branch.
Same "reference must define the folds" class as the fixes in `519a656`/`d37cfc7`.

**Done when** the SQL folds record a terminal tombstone for a delete of a
not-yet-created id (so a later create is ignored), matching `WorldState`; add a fold-agreement test.

## FU-07 · Convert folds untested on client + Postgres 🟡 (Fable pass; blocked)

Only `WorldState`'s convert path has tests (`SharedMutationsTests`). The
client's `convertActionToProject`/`convertProjectToAction`
(`Sources/DatabaseClient/DatabaseClient.swift:~284`) and the Postgres twins
(`Sources/ServerDatabase/PostgresMutationStore.swift:~388`) — including their
destination-tombstone-is-terminal guards — ship untested, so a transcription
error in either hand-copied fold would go green. Natural companion to FU-03/JB-331.

**Done when** the client and Postgres convert folds each have a
push→order→materialize (or apply) test asserting agreement with `WorldState`.

## FU-08 · Silent/loose convert & create at an occupied UUID ⚪ (Fable pass; blocked)

- A `convertToProject` whose destination project id is already tombstoned is **accepted and sequenced**, then dropped by every fold — folds agree, but per §8.10 "never silent" the client is told `accepted` while nothing happened. Arguably should be a `.tombstonedReference` reject. (`Sources/SharedMutations/MutationValidation.swift:154`)
- A `createProject` at a UUID where an **action** is already live is accepted (target-status check consults only the projects table), permitting both kinds live at one UUID until a later convert silently overwrites.

Both need a pathological same-UUID cross-kind history. **Done when** convert/create validate destination-kind occupancy and reject rather than silently drop.

## FU-09 · `fieldKey` disjoint-id rationale invalidated by convert ⚪ (Fable pass; blocked)

`Sources/SharedMutations/FieldChange.swift:33-37` justifies cross-kind
`fieldKey` collisions ("title" for `.title`/`.projectTitle`/`.areaTitle`) with
"different kinds have disjoint ids" — same-UUID convert makes one id span kinds
over time. `fieldKey` is currently **unused** by any fold (tests only), so no
behavior bug today; but if per-`fieldKey` LWW is ever implemented as documented,
action-era and project-era "title" writes on one UUID would collide.

**Done when** the doc is corrected, or (if/when `fieldKey` LWW lands) keys are namespaced per kind.

## FU-10 · Minor consistency nits ⚪ (Fable pass; blocked)

- `InMemoryMutationStore.mutations(since:)` uses `?? Int.min` where Postgres uses `?? 0`; differ only for a non-default `startingSequence ≤ 0`. (`Sources/ServerDatabase/InMemoryMutationStore.swift:127`)
- `Area.swift` uses unqualified `ID<Area>` while `907b7ed` had to module-qualify Action/Project inits to dodge the `Identifiable.ID` shadow; compiles today, just inconsistent. (`Sources/SharedModels/Area.swift:45`)

---

## Resolved during the P5 review

Recorded for context; details are in git.

- `519a656` — `WorldState.apply` now drops kind-mismatched field writes, matching the SQL folds' `guard kind == …`.
- `35cc069` — `ListFeature` surfaces local write rejects in a dismissible banner (PRD §8.10 "never silent") instead of a silent no-op; regression test added.
- `d37cfc7` — client SQL fold's `.coefficient` arm now guards by kind too (closing a divergence `519a656` had exposed); `WorldState` mixed-kind `setFields` regression test added.
