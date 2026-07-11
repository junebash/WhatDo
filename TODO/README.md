# TODO

Local task tracker — the single source of truth for deferred work. One file per
task, YAML front-matter for the metadata, prose below it for the detail. No
external tracker.

## Convention

- **One task per file**, named `<id>_<slug>.md` (id first, e.g. `FU-06_delete-before-create-divergence.md`).
- **Open tasks** live in `TODO/`; **completed tasks** move to `TODO/archive/` (set `status: done`, add `resolved`).
- **Front-matter is the source of truth** — the index below is a convenience snapshot and may lag; query the files directly.

### Front-matter schema

```yaml
---
id: FU-06                       # stable; FU-NN for follow-ups, FX-NN for shipped fixes
title: Short imperative summary
priority: urgent | high | medium | low
status: open | in-progress | done
source: where it came from
created: YYYY-MM-DD
tags: [free, form, labels]
# optional:
resolved: <commit-sha>          # on done items
resolved-date: YYYY-MM-DD
related: [FU-03]
---
```

### Querying

```sh
# open urgents, by file
grep -rl 'priority: urgent' TODO --include='*.md' | grep -v /archive/

# everything still open
grep -rL 'status: done' TODO/*.md

# one task's metadata
sed -n '/^---$/,/^---$/p' TODO/FU-02_*.md
```

## Open (snapshot)

| ID | Priority | Title |
|----|----------|-------|
| _(none)_ | | |

## Done → `archive/`

| ID | Commit | Title |
|----|--------|-------|
| FX-01 | 519a656 | Drop kind-mismatched field writes in the reference fold |
| FX-02 | 35cc069 | Surface local write rejects, never silently |
| FX-03 | d37cfc7 | Guard the client coefficient fold arm by kind |
| FU-02 | 9d63dc8 | Reject re-parenting under a tombstoned/absent parent |
| FU-03 | 9d63dc8 | Harden Action↔Project convert validation (cycle + orphan) |
| FU-04 | 9d63dc8 | SyncRejectionReason: degrade unknown wire reasons to `.other` |
| FU-06 | 9d63dc8 | Delete-before-create terminal tombstone in the SQL folds |
| FU-07 | 9d63dc8 | Convert-fold parity tests (client + Postgres) |
| FU-08 | 9d63dc8 | Reject convert/create at an occupied UUID |
| FU-09 | 9d63dc8 | Correct the fieldKey disjoint-id rationale |
| FU-10 | 9d63dc8 | Consistency nits (nil-sequence sentinel; `ID<Area>`) |
| FU-01 | 2b9f8c5 | Complete/cancel a bare Triage capture directly (terminal parent-exemption) |
| FU-05 | 78451d0 | P5 tech-debt: structural duplication (FieldChange / convert folds / JSONB) |
| FU-11 | a290550 | Reject duplicate-field setFields batches; containerEdit first-vs-last dissolved |

## Deferred to later roadmap phases (not tracked here)

See `docs/roadmap.md` for the adopted v0.5 roadmap (P6–P19).

- Container **cascade-delete** via per-child tombstones (PRD §8.10) — roadmap phase P16 (data-integrity guards).
- **Terminal-requires-descendants-resolved** validation + one-tap bulk resolve (PRD §8.4) — roadmap phase P16 (data-integrity guards).

Note: `TODO/archive/` files reference the superseded pre-adoption phase IDs (P8/P10/P13) — resolve them via the anchor-mapping table in `docs/roadmap.md`.
