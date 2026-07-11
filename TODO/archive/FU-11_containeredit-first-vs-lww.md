---
id: FU-11
title: "containerEdit reads the first parent write in a batch; folds apply the last"
priority: low
status: done
source: FU-05 review sweep (adversarially refuted as a regression; confirmed pre-existing)
created: 2026-07-10
resolved: a290550
resolved-date: 2026-07-11
tags: [validation, folds, latent]
---

# FU-11 · containerEdit first-write vs fold last-writer-wins

`MutationValidation.containerEdit` (setFields arm, ~`MutationValidation.swift:510`)
returns the **first** `.projectParent`/`.areaParent` write in a `setFields`
batch, but `WorldState.apply` (and both SQL folds) apply changes in order, so
the **last** parent write in the batch wins. A hand-built batch carrying two
conflicting parent writes can therefore be cycle-checked against a parent that
is not the one that ends up applied (false rejection, or a missed cycle in the
reverse arrangement).

Not reachable from the current mutation-construction paths (they emit at most
one parent write per batch), and pre-dates FU-05 — surfaced by its review
sweep.

## Resolution (a290550)

Resolved by a different (stronger) design than the original "Done when"
below: instead of teaching `containerEdit` last-writer-wins, the
well-formedness pass (`malformedReason`, made public) now rejects **any**
`setFields` batch that writes the same `fieldKey` twice — kind-agnostic, so
the rule covers actions, projects, areas, and the coefficient config
uniformly. Every batch that survives validation writes each field at most
once, making first-vs-last moot; `containerEdit`'s first-match read is
correct by invariant. The client's optimistic write runs the same pass first,
matching the server's `reject()` order, so the invariant holds at every
`containerEdit` call site.

Design informed by research into Linear's reverse-engineered sync engine:
Linear makes the duplicate unrepresentable client-side (a transaction's
`changeSnapshot` is a map keyed by property name) and never needed a
server-side rule; WhatDo's wire format is an array and its server is an
explicit trust boundary, so the equivalent guarantee lands as a validation
reject instead.

## Done when (original)

`containerEdit` derives the resulting parent the same way the folds do (last
write in the batch), with a test pinning a two-parent-write batch.

Superseded by the resolution above; the pinning tests live in
`SharedMutationsTests.duplicateFieldWriteInBatchIsMalformed` and
`DatabaseClientTests.enqueueRejectsDuplicateFieldWrite`.
