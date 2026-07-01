// SharedMutations
//
// The append-only mutation log — the unit of sync (PRD §8.10, Cornerstone 2).
// Both the client and the server speak these types: the client mints
// `Mutation`s offline against client-generated UUIDs, the server assigns each a
// total-order `sequence`, and either side can `materialize` an ordered log back
// into a `WorldState` in pure, platform-free code.
//
// The pieces:
//   • Mutation      — the envelope: what changed, to which entity, by whom, when.
//   • Operation     — the op kinds: create-action, set-field, delete (tombstone).
//   • FieldChange   — a single per-field write (field key → new value) for LWW.
//   • PullCursor    — how far through the server-ordered log a client has read.
//   • WorldState    — the materialized projection an ordered log replays into.
//
// # Conflict resolution: per-field last-writer-wins
//
// There are no CRDTs (PRD §8.10). Conflicts are resolved **per field** by a
// single, total ordering of the writes that touched that field:
//
//   1. **Server order first.** A mutation the server has ordered (non-nil
//      `sequence`) is authoritative; higher `sequence` wins. Because sequences
//      are unique, ordered writes never actually tie.
//   2. **Field timestamp second.** Writes the server has *not* ordered yet
//      (`sequence == nil`, i.e. optimistic local writes) sort *after* every
//      ordered write (they are the freshest the client knows of) and among
//      themselves break ties by client `timestamp`.
//   3. **Mutation id last.** A final id comparison keeps replay deterministic
//      when even the timestamps collide.
//
// A field's "timestamp" is the client `timestamp` of the mutation that wrote it;
// a mutation stamps every field it carries with that one instant.
