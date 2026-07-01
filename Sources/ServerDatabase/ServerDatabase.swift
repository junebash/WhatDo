// ServerDatabase
//
// The server's persistence layer for the append-only mutation log (PRD §8.10).
//
// Everything the server stores sits behind the ``MutationStore`` protocol so the
// concrete Postgres engine (``PostgresMutationStore``) stays swappable and the
// logic stays testable against an ``InMemoryMutationStore``. The store owns two
// tables:
//
//   * `mutation_log` — the authoritative, append-only log. Each row is one
//     ``SharedMutations/Mutation``; the monotonic `BIGSERIAL` `sequence` column
//     is the server's total order and the tiebreak for last-writer-wins.
//   * `actions` — a materialized projection of the current per-field state of
//     every live action, folded from the log as mutations are appended.
//
// Schema is created and evolved by the ordered, idempotent migrations in
// ``Migrations`` via the ``MigrationRunner`` (`just db-migrate`).
