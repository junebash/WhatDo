---
id: FU-08
title: Silent/loose convert & create at an occupied UUID
priority: low
status: done
source: P5 code review (Fable second pass)
created: 2026-07-02
resolved: 523acc8
resolved-date: 2026-07-05
tags: [validation, convert, edge-case]
---

# FU-08 · Silent/loose convert & create at an occupied UUID

## Problem

- A `convertToProject` whose destination project id is already tombstoned is **accepted and sequenced**, then dropped by every fold — folds agree, but per §8.10 "never silent" the client is told `accepted` while nothing happened. Arguably should be a `.tombstonedReference` reject. (`Sources/SharedMutations/MutationValidation.swift:154`)
- A `createProject` at a UUID where an **action** is already live is accepted (target-status check consults only the projects table), permitting both kinds live at one UUID until a later convert silently overwrites.

Both need a pathological same-UUID cross-kind history.

## Done when

Convert/create validate destination-kind occupancy and reject rather than
silently drop.
