---
id: FU-07
title: Convert folds untested on the client + Postgres
priority: medium
status: done
source: P5 code review (Fable second pass)
created: 2026-07-02
resolved: 9d63dc8
resolved-date: 2026-07-05
tags: [testing, convert, folds]
related: [FU-03]
---

# FU-07 · Convert folds untested on the client + Postgres

## Problem

Only `WorldState`'s convert path has tests (`SharedMutationsTests`). The
client's `convertActionToProject`/`convertProjectToAction`
(`Sources/DatabaseClient/DatabaseClient.swift:~284`) and the Postgres twins
(`Sources/ServerDatabase/PostgresMutationStore.swift:~388`) — including their
destination-tombstone-is-terminal guards — ship untested, so a transcription
error in either hand-copied fold would go green. Natural companion to FU-03.

## Done when

The client and Postgres convert folds each have a
push→order→materialize (or apply) test asserting agreement with `WorldState`.
