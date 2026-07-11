---
id: FU-11
title: "containerEdit reads the first parent write in a batch; folds apply the last"
priority: low
status: open
source: FU-05 review sweep (adversarially refuted as a regression; confirmed pre-existing)
created: 2026-07-10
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
sweep. Note `resultingActionState` already folds status/parent in array order
(last wins); `containerEdit` should match that convention.

## Done when

`containerEdit` derives the resulting parent the same way the folds do (last
write in the batch), with a test pinning a two-parent-write batch.
