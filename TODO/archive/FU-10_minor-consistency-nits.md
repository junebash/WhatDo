---
id: FU-10
title: "Minor consistency nits (?? Int.min vs ?? 0; unqualified ID<Area>)"
priority: low
status: done
source: P5 code review (Fable second pass)
created: 2026-07-02
resolved: 523acc8
resolved-date: 2026-07-05
tags: [consistency, minor]
---

# FU-10 · Minor consistency nits

## Items

- `InMemoryMutationStore.mutations(since:)` uses `?? Int.min` where Postgres uses `?? 0`; differ only for a non-default `startingSequence ≤ 0`. (`Sources/ServerDatabase/InMemoryMutationStore.swift:127`)
- `Area.swift` uses unqualified `ID<Area>` while `907b7ed` had to module-qualify Action/Project inits to dodge the `Identifiable.ID` shadow; compiles today, just inconsistent. (`Sources/SharedModels/Area.swift:45`)

## Done when

Both are aligned (pick one nil-sequence sentinel; module-qualify `ID<Area>` or
leave a note explaining why it's safe here).
