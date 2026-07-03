---
id: FU-02
title: Reject re-parenting under a deleted/tombstoned parent
priority: urgent
status: open
source: P5 code review
created: 2026-07-02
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

## Done when

A create/setFields whose resulting parent references a tombstoned/absent
container is rejected (new reason or reuse of `.tombstonedReference`) at both
write and reconcile, with tests.
