---
id: FX-01
title: Drop kind-mismatched field writes in the reference fold
priority: medium
status: done
source: P5 code review
created: 2026-07-02
resolved: 519a656
resolved-date: 2026-07-02
tags: [fold-agreement, sync]
---

# FX-01 · Drop kind-mismatched field writes in the reference fold

`WorldState.apply` routed a `setFields` change purely on the change's case,
ignoring the mutation's `entityKind`, while both SQL folds guard
`guard kind == …`. A hand-built mutation whose kind and field disagreed left
the reference materializer diverged from the folds it defines.

Fixed by routing `setFields` through the same `owningKind` check the validation
layer uses (promoting `FieldChange.owningKind` to module-internal).

Follow-up exposed by this fix: FU-06 (delete-before-create divergence) and the
client coefficient-arm gap it created (fixed in FX-03).
