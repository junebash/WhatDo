---
id: FU-06
title: Delete-before-create fold divergence (reference tombstones, SQL folds no-op)
priority: medium
status: done
source: P5 code review (Fable second pass)
created: 2026-07-02
resolved: 9d63dc8
resolved-date: 2026-07-05
tags: [fold-agreement, sync, integrity]
---

# FU-06 · Delete-before-create fold divergence

## Problem

`WorldState.applyDelete` inserts into the tombstone set **unconditionally**;
both SQL folds run `UPDATE … SET tombstoned = true` that matches no row and
records nothing. So the log `[delete X, create X]` diverges: the reference
treats X as never-live (tombstone is terminal), while the client and Postgres
folds leave/make X live.

- `Sources/SharedMutations/WorldState.swift:~184`
- `Sources/DatabaseClient/DatabaseClient.swift:~310`
- `Sources/ServerDatabase/PostgresMutationStore.swift:~440`

Unreachable in a server-ordered log (validation rejects delete-against-unknown),
but the client's optimistic path deliberately skips existence checks, so an
enqueued delete for an id whose create hasn't landed takes the divergent branch.
Same "reference must define the folds" class as the fixes in `519a656`/`d37cfc7`.

## Done when

The SQL folds record a terminal tombstone for a delete of a not-yet-created id
(so a later create is ignored), matching `WorldState`; add a fold-agreement test.
