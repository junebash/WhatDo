---
id: FU-01
title: Completing a captured Triage action dead-ends
priority: urgent
status: done
source: P5 code review
created: 2026-07-02
resolved: 2b9f8c5
resolved-date: 2026-07-05
tags: [ux, validation, mvp, list-feature]
---

# FU-01 · Completing a captured Triage action dead-ends

## Problem

A bare capture lands in Triage, parentless (§8.4). §8.1/§8.4 require a
non-Triage action to have a parent, so `MutationValidation.containmentReason`
correctly rejects `Triage → Done` with `.missingParent`. But the engage list
shows a **Complete** button on every row and the MVP has **no clarify /
parent-assignment UI**, so a captured item can never be completed.

- `Sources/ListFeature/ListFeature.swift:135` — `complete(_:)` on a parentless Triage row always rejects.
- `Sources/SharedMutations/MutationValidation.swift:244` — the rule is PRD-correct; the gap is UX/scope.

The silent half is already fixed (`35cc069`): the reject now surfaces in a
banner. This item is the remaining **product decision**.

## Options

1. Add a minimal clarify step (assign parent → graduate out of Triage), per §8.7 (overlaps P10).
2. Allow completing/cancelling a Triage item directly (exempt terminal statuses from the parent rule, like Triage) — needs a PRD amendment.
3. Disable/hide Complete on Triage rows until clarified (stopgap).

## Resolution — Option 2 (chosen)

A bare capture is completable/cancellable directly from the inbox, OmniFocus-style.
The parent-required invariant exists for engage visibility (§8.5, single
inheritance chain); a terminal (Done/Cancelled) action has left engage, so the
invariant no longer applies to it — the exemption is coherent, not a hack.

- `ActionStatusCategory.isTerminal` added (`done`/`cancelled`).
- `MutationValidation.containmentReason` exempts a terminal resulting status from
  both the parent-required and the live-parent checks (one choke point → holds at
  optimistic write **and** server reconcile). A parentless *live* non-Triage
  promotion (e.g. Triage → To Do) is still rejected.
- **PRD amended** (§8.1 containment invariant + §8.4 Triage semantics) to record
  the terminal exemption.

Clarify (Option 1 — assign a parent to file into a project/area) stays on its
**P10** schedule for the file-it flow; it also presupposes container-creation UI
the MVP list doesn't have yet.

## Done when

The behavior is chosen + implemented, with a test completing a captured item
end-to-end (not a pre-parented seed). ✅ Done — end-to-end capture→complete in
`ListFeatureTests.completeTriageCaptureSucceeds` (no pre-parented seed), plus
server-reconcile (`ServerDatabaseTests.appendBatchAcceptsCompletingTriageCapture`)
and validation-unit (`SharedMutationsTests.containmentExemptsTerminalFromParentRule`)
coverage.
