---
id: FU-01
title: Completing a captured Triage action dead-ends
priority: urgent
status: open
source: P5 code review
created: 2026-07-02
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

## Done when

The behavior is chosen + implemented, with a test completing a captured item
end-to-end (not a pre-parented seed).
