// server executable entry point.
//
// A thin CLI in front of the server modules. The `migrate` subcommand applies
// the ServerDatabase schema migrations against the Postgres pointed to by
// `DATABASE_URL` (see the `Justfile`'s `db-migrate` recipe). Running the HTTP
// server (via ServerCore) lands in a later JB-* issue.

import Foundation
import Logging
import ServerDatabase

let logger = Logger(label: "whatdo.server")
let arguments = CommandLine.arguments

switch arguments.dropFirst().first {
case "migrate":
  do {
    let configuration = try PostgresDatabase.configurationFromEnvironment()
    try await MigrationRunner.migrate(configuration: configuration, logger: logger)
    logger.info("Migrations complete.")
  } catch {
    logger.error("Migration failed: \(error)")
    exit(1)
  }

default: print("WhatDo server — usage: server migrate")
}
