---
id: FU-05
title: "P5 tech-debt: structural duplication (FieldChange / convert folds / JSONB)"
priority: medium
status: done
source: P5 code review
created: 2026-07-02
tags: [tech-debt, refactor, folds]
resolved: 78451d0
resolved-date: 2026-07-10
---

# FU-05 · P5 tech-debt: structural duplication

Maintainability, not correctness. Bundle; split if worked separately.

## 1. Flat `FieldChange` enum

`Sources/SharedMutations/FieldChange.swift:38` — one case per (kind, field)
forces ~12 parallel exhaustive switches across the four folds, each with an
"unreachable foreign-kind" no-op arm; adding a 4th entity breaks them all at
once, and the no-op arms silently swallow mispaired writes. Consider nesting
per-kind field enums so each applier is exhaustive over only its own kind.

## 2. Convert semantics hand-copied across six sites

`Sources/SharedMutations/WorldState.swift:304` + the convert arms in
`DatabaseClient` and `PostgresMutationStore` — only the field mapping is shared.
Extract a shared convert-semantics seam like JB-277's `containerParent` closure.

## 3. Six near-identical JSONB parent helpers

`Sources/ServerDatabase/PostgresMutationStore.swift:731` — collapse
`encode/decode{Project,Area,}Parent` to two generics
(`encodeJSONB`/`decodeJSONB`).

## Done when

Duplication drops without changing fold behavior (existing tests green).

## Resolution (2026-07-10)

Shipped as four commits, wire format untouched (flat `FieldChange` stays the
Codable shape; pinned by `FieldChangeWireTests`):

1. `dd82d1d` — six JSONB parent helpers → generic `encodeJSONB`/`decodeJSONB(_:context:)`.
2. `2c02720` — convert semantics extracted to one pure
   `convertOutcome(source:destinationTombstoned:mapping:)` seam consumed by all
   six convert bodies.
3. `40d2771` — non-Codable `FieldChange.routed` projection (nested per-kind
   field enums); `owningKind` derives from it.
4. `78451d0` — all three folds' appliers retyped to per-kind field enums;
   foreign-kind no-op arms deleted; `resultingActionState` made exhaustive.
