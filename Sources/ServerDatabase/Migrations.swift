import Foundation
import Logging
import PostgresNIO

/// One ordered schema migration: a version number, a human name, and the SQL
/// statements to run, in order, inside a single transaction.
///
/// Migrations are **append-only**: never edit or reorder one that has shipped —
/// add a new higher-versioned migration instead. Each statement is written to be
/// idempotent (`CREATE … IF NOT EXISTS`) so a partially-applied or re-run
/// migration is harmless.
public struct Migration: Sendable {
  public let version: Int
  public let name: String
  /// Individual SQL statements. PostgresNIO's query protocol runs one statement
  /// per call, so multi-statement migrations are modeled as an array rather than
  /// a single semicolon-separated string.
  public let statements: [String]

  public init(version: Int, name: String, statements: [String]) {
    self.version = version
    self.name = name
    self.statements = statements
  }
}

/// The ordered set of migrations that define the server schema.
public enum Migrations {
  public static let all: [Migration] = [
    Migration(
      version: 1,
      name: "create_mutation_log_and_actions",
      statements: [
        """
        CREATE TABLE IF NOT EXISTS mutation_log (
          sequence           BIGSERIAL PRIMARY KEY,
          mutation_id        UUID NOT NULL UNIQUE,
          entity_id          UUID NOT NULL,
          entity_kind        TEXT NOT NULL,
          author_id          UUID NOT NULL,
          client_timestamp   TIMESTAMPTZ NOT NULL,
          payload            JSONB NOT NULL,
          server_received_at TIMESTAMPTZ NOT NULL DEFAULT now()
        )
        """,
        """
        CREATE INDEX IF NOT EXISTS mutation_log_entity_idx
          ON mutation_log (entity_kind, entity_id)
        """,
        """
        CREATE TABLE IF NOT EXISTS actions (
          id           UUID PRIMARY KEY,
          title        TEXT NOT NULL,
          status       TEXT NOT NULL,
          priority     TEXT NOT NULL,
          parent       JSONB,
          due_date     TIMESTAMPTZ,
          defer_date   TIMESTAMPTZ,
          planned_date TIMESTAMPTZ,
          created_at   TIMESTAMPTZ NOT NULL,
          tombstoned   BOOLEAN NOT NULL DEFAULT false
        )
        """,
      ]
    ),
    Migration(
      version: 2,
      name: "create_projects_and_areas",
      statements: [
        """
        CREATE TABLE IF NOT EXISTS projects (
          id           UUID PRIMARY KEY,
          title        TEXT NOT NULL,
          status       TEXT NOT NULL,
          parent       JSONB,
          due_date     TIMESTAMPTZ,
          defer_date   TIMESTAMPTZ,
          planned_date TIMESTAMPTZ,
          created_at   TIMESTAMPTZ NOT NULL,
          tombstoned   BOOLEAN NOT NULL DEFAULT false
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS areas (
          id         UUID PRIMARY KEY,
          title      TEXT NOT NULL,
          status     TEXT NOT NULL,
          parent     JSONB,
          created_at TIMESTAMPTZ NOT NULL,
          tombstoned BOOLEAN NOT NULL DEFAULT false
        )
        """,
      ]
    ),
    Migration(
      version: 3,
      name: "add_time_available_to_actions",
      statements: [
        """
        ALTER TABLE actions ADD COLUMN IF NOT EXISTS time_available BIGINT
        """
      ]
    ),
    Migration(
      version: 4,
      name: "add_urgency_coefficient_to_projects_and_areas",
      statements: [
        """
        ALTER TABLE projects ADD COLUMN IF NOT EXISTS urgency_coefficient DOUBLE PRECISION
        """,
        """
        ALTER TABLE areas ADD COLUMN IF NOT EXISTS urgency_coefficient DOUBLE PRECISION
        """,
      ]
    ),
    Migration(
      version: 5,
      name: "create_tags_and_tag_memberships",
      statements: [
        """
        CREATE TABLE IF NOT EXISTS tags (
          id          UUID PRIMARY KEY,
          name        TEXT NOT NULL,
          coefficient DOUBLE PRECISION NOT NULL,
          created_at  TIMESTAMPTZ NOT NULL,
          tombstoned  BOOLEAN NOT NULL DEFAULT false
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS tag_memberships (
          id         UUID PRIMARY KEY,
          action_id  UUID NOT NULL,
          tag_id     UUID NOT NULL,
          created_at TIMESTAMPTZ NOT NULL,
          tombstoned BOOLEAN NOT NULL DEFAULT false
        )
        """,
        """
        CREATE INDEX IF NOT EXISTS tag_memberships_action_idx
          ON tag_memberships (action_id) WHERE tombstoned = false
        """,
        """
        CREATE INDEX IF NOT EXISTS tag_memberships_tag_idx
          ON tag_memberships (tag_id) WHERE tombstoned = false
        """,
      ]
    ),
    Migration(
      version: 6,
      name: "create_energy_options_and_add_energy_to_actions",
      statements: [
        """
        CREATE TABLE IF NOT EXISTS energy_options (
          id         UUID PRIMARY KEY,
          name       TEXT NOT NULL,
          sort_index BIGINT NOT NULL,
          created_at TIMESTAMPTZ NOT NULL,
          tombstoned BOOLEAN NOT NULL DEFAULT false
        )
        """,
        """
        ALTER TABLE actions ADD COLUMN IF NOT EXISTS energy UUID
        """,
      ]
    ),
    Migration(
      version: 7,
      name: "create_blocks_and_relates_to_links",
      statements: [
        """
        CREATE TABLE IF NOT EXISTS blocks_links (
          id           UUID PRIMARY KEY,
          from_endpoint JSONB NOT NULL,
          to_endpoint   JSONB NOT NULL,
          created_at   TIMESTAMPTZ NOT NULL,
          tombstoned   BOOLEAN NOT NULL DEFAULT false
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS relates_to_links (
          id           UUID PRIMARY KEY,
          from_endpoint JSONB NOT NULL,
          to_endpoint   JSONB NOT NULL,
          created_at   TIMESTAMPTZ NOT NULL,
          tombstoned   BOOLEAN NOT NULL DEFAULT false
        )
        """,
      ]
    ),
    Migration(
      version: 8,
      name: "create_presets",
      statements: [
        """
        CREATE TABLE IF NOT EXISTS presets (
          id         UUID PRIMARY KEY,
          name       TEXT NOT NULL,
          view       JSONB NOT NULL,
          sort_index BIGINT NOT NULL,
          is_seeded  BOOLEAN NOT NULL DEFAULT false,
          tombstoned BOOLEAN NOT NULL DEFAULT false
        )
        """
      ]
    ),
    Migration(
      version: 9,
      name: "add_review_fields_to_projects_and_areas",
      statements: [
        """
        ALTER TABLE projects
          ADD COLUMN IF NOT EXISTS review_checklist JSONB NOT NULL DEFAULT '[]'::jsonb
        """,
        """
        ALTER TABLE projects ADD COLUMN IF NOT EXISTS review_frequency TEXT
        """,
        """
        ALTER TABLE projects ADD COLUMN IF NOT EXISTS review_date TIMESTAMPTZ
        """,
        """
        ALTER TABLE areas
          ADD COLUMN IF NOT EXISTS review_checklist JSONB NOT NULL DEFAULT '[]'::jsonb
        """,
        """
        ALTER TABLE areas ADD COLUMN IF NOT EXISTS review_frequency TEXT
        """,
        """
        ALTER TABLE areas ADD COLUMN IF NOT EXISTS review_date TIMESTAMPTZ
        """,
      ]
    ),
    Migration(
      version: 10,
      name: "add_notes_to_actions_projects_and_areas",
      statements: [
        "ALTER TABLE actions ADD COLUMN IF NOT EXISTS notes TEXT",
        "ALTER TABLE projects ADD COLUMN IF NOT EXISTS notes TEXT",
        "ALTER TABLE areas ADD COLUMN IF NOT EXISTS notes TEXT",
      ]
    ),
  ]
}

/// Applies pending ``Migration``s to a Postgres database, tracking what has run
/// in a `schema_migrations` table so re-running is a no-op (`just db-migrate`).
public enum MigrationRunner {
  /// Open a client from `configuration` and apply all pending migrations.
  public static func migrate(
    configuration: PostgresClient.Configuration,
    logger: Logger,
    migrations: [Migration] = Migrations.all
  ) async throws {
    try await PostgresDatabase.withClient(configuration: configuration, logger: logger) { client in
      try await migrate(client: client, logger: logger, migrations: migrations)
    }
  }

  /// Apply all pending migrations using an already-running client.
  public static func migrate(
    client: PostgresClient,
    logger: Logger,
    migrations: [Migration] = Migrations.all
  ) async throws {
    try await client.query(
      """
      CREATE TABLE IF NOT EXISTS schema_migrations (
        version    BIGINT PRIMARY KEY,
        name       TEXT NOT NULL,
        applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
      )
      """,
      logger: logger
    )

    let appliedRows = try await client.query(
      "SELECT version FROM schema_migrations",
      logger: logger
    )
    var applied: Set<Int> = []
    for try await row in appliedRows { applied.insert(Int(try row.decode(Int64.self))) }

    for migration in migrations.sorted(by: { $0.version < $1.version })
    where !applied.contains(migration.version) {
      try await client.withTransaction(logger: logger) { connection in
        for statement in migration.statements {
          try await connection.query(PostgresQuery(unsafeSQL: statement), logger: logger)
        }
        try await connection.query(
          """
          INSERT INTO schema_migrations (version, name)
          VALUES (\(Int64(migration.version)), \(migration.name))
          """,
          logger: logger
        )
      }
      logger.info("Applied migration \(migration.version) — \(migration.name)")
    }
  }
}
