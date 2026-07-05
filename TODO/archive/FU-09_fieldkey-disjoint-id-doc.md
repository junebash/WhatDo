---
id: FU-09
title: fieldKey disjoint-id rationale invalidated by same-UUID convert (latent)
priority: low
status: done
source: P5 code review (Fable second pass)
created: 2026-07-02
resolved: 523acc8
resolved-date: 2026-07-05
tags: [docs, latent, lww]
---

# FU-09 · fieldKey disjoint-id rationale invalidated by convert

## Problem

`Sources/SharedMutations/FieldChange.swift:33-37` justifies cross-kind
`fieldKey` collisions ("title" for `.title`/`.projectTitle`/`.areaTitle`) with
"different kinds have disjoint ids" — same-UUID convert makes one id span kinds
over time. `fieldKey` is currently **unused** by any fold (tests only), so no
behavior bug today; but if per-`fieldKey` LWW is ever implemented as documented,
action-era and project-era "title" writes on one UUID would collide.

## Done when

The doc is corrected, or (if/when `fieldKey` LWW lands) keys are namespaced per
kind.
