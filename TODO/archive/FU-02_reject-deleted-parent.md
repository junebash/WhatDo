---
id: FU-02
title: Reject re-parenting under a deleted/tombstoned parent
priority: urgent
status: done
source: P5 code review
created: 2026-07-02
resolved: 523acc8
resolved-date: 2026-07-05
tags: [validation, sync, integrity]
---

# FU-02 · Reject re-parenting under a deleted/tombstoned parent

## Problem

`containmentReason` only checks a non-Triage action's parent is **non-nil**,
never that it's a **live** container. PRD §8.10 explicitly requires rejecting "a
reference to a tombstoned entity; re-parenting under a deleted subtree."

- `Sources/SharedMutations/MutationValidation.swift:244`

## Failure scenario

Device 1: `createProject P`; `createAction X parent=.project(P)`. Device 2:
`delete P`. At the server P's delete orders first; X's create then validates
against current state — `resultingParent != nil` so `.missingParent` passes →
X accepted under a tombstoned project (dangling non-Triage action). The same
gap lets a `setFields` status change pass after the parent is deleted/converted.

## Notes

Needs a parent-existence lookup threaded into `MutationValidation` (mirroring
how JB-277 threaded `containerParent`), supplied by all four folds, enforced at
write **and** reconcile. Related structural work sits in P13 — decide whether
it lands here or there.

Scope landed here: the action **resulting-parent** path. A
`parentStatus: (ContainerNode) -> EntityStatus` lookup now threads through
`reject`/`containmentReason` (default permissive `.live`), supplied by
`InMemoryMutationStore`, `PostgresMutationStore` (via the new pure
`MutationValidation.referencedActionParent`, so only the one referenced node is
prefetched), and the `DatabaseClient` optimistic write (stash-and-rethrow around
the sync pass, like `cycleReason`). Reuses `.tombstonedReference`.

Both halves of "tombstoned/absent" are enforced:

- **Tombstoned parent** — always refused, at write and reconcile.
- **Absent parent** (`.unknown`, never created) — refused under a new
  server-only `rejectAbsentParent` flag (set by both server stores), so a
  dangling non-Triage action can never be sequenced. The client leaves it
  `false` and stays permissive toward a parent that simply hasn't synced to this
  device yet — the authoritative absent check is the server's call at reconcile.

Deferred to P13 (consciously out of scope here): **container-under-deleted-container**
reparents — `createProject`/`createArea` and `setFields projectParent`/`areaParent`
onto a tombstoned parent. Those flow through `cycleReason`/`containerEdit`, not
`containmentReason`, so extending existence there is a broader parallel change.

## Done when

A create/setFields whose resulting parent references a tombstoned/absent
container is rejected (new reason or reuse of `.tombstonedReference`) at both
write and reconcile, with tests. ✅ Done — unit (`SharedMutationsTests`),
in-memory + Postgres reconcile (`ServerDatabaseTests`), and client write +
not-yet-synced tolerance (`DatabaseClientTests`).
