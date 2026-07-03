---
id: FX-02
title: Surface local write rejects instead of silently dropping them
priority: high
status: done
source: P5 code review
created: 2026-07-02
resolved: 35cc069
resolved-date: 2026-07-02
tags: [ux, list-feature, sync]
---

# FX-02 · Surface local write rejects, never silently

`write()` stored a refused write's reason in `lastErrorMessage`, but `ListView`
rendered only `syncSummary`, so a locally-rejected write (e.g. completing a
parentless Triage capture) looked like the tap did nothing — violating PRD
§8.10 ("a reject is surfaced, never silent").

Fixed by rendering `lastErrorMessage` in its own dismissible banner and clearing
it on the next successful write; added `completeTriageSurfacesError`.

The remaining product decision — whether a captured item should be completable
at all — is tracked in FU-01.
