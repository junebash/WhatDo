---
id: FX-03
title: Guard the client coefficient fold arm by kind, matching WorldState
priority: medium
status: done
source: P5 code review (Fable second pass)
created: 2026-07-02
resolved: d37cfc7
resolved-date: 2026-07-02
tags: [fold-agreement, sync, database-client]
---

# FX-03 · Guard the client coefficient fold arm by kind

FX-01 made `WorldState.apply` drop any field write whose owning kind disagreed
with the envelope — including a `.coefficient` write (owning kind
`.coefficientConfig`). But the client SQL fold's `.coefficient` arm upserted
unconditionally, so a kind-mismatched coefficient write (which the client's
optimistic enqueue never runs the malformed pass against) would materialize on
the client while every other fold dropped or rejected it — a fresh divergence
that closing the reference side alone had exposed.

Fixed by guarding the client's coefficient arm by kind like every other field
arm; added a `WorldState` mixed-kind `setFields` regression test (the case
FX-01 fixed but shipped untested).
