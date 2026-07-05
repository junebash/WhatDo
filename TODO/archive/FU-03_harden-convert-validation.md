---
id: FU-03
title: Harden Action↔Project convert validation (cycle + orphaned children)
priority: urgent
status: done
source: P5 code review
created: 2026-07-02
resolved: 523acc8
resolved-date: 2026-07-05
tags: [validation, convert, integrity]
---

# FU-03 · Harden Action↔Project convert validation

Two related gaps in the same-UUID convert op (JB-278).

## Gap 1 — convert bypasses the cycle check

`containerEdit(_:)` returns `nil` for `.convertToProject`/`.convertToAction`, so
`cycleReason` never runs for a convert even though `convertToProject`
re-materializes a container that inherits the source's parent edge.

- `Sources/SharedMutations/MutationValidation.swift:338`
- Sequence: `createProject A`; `createProject B parent=A`; `convertToAction A`; `setFields A parent=.project(B)`; `convertToProject A` → A.parent=B while B.parent=A, a stored cycle accepted.

## Gap 2 — convert orphans children

`applyConvertToAction` (+ SQL twins) removes the project node but never
rejects/reparents when it's a parent endpoint, silently orphaning children into
dangling edges.

- `Sources/SharedMutations/WorldState.swift:315`
- Sequence: `createProject P`; `createProject C parent=P`; `convertToAction P` → C.parent still `.project(P)`, no longer live.

## Notes

Not MVP-reachable yet (convert isn't wired into the UI); P10 will expose it.

## Done when

Convert ops are cycle-checked and can't orphan children (rejected or handled
per the §8.10 cascade model), with tests for both sequences.
