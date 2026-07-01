// server executable entry point.
//
// A thin CLI in front of the server modules. With no subcommand it boots the
// ServerCore Hummingbird application against Postgres (see the `Justfile`'s
// `run-server` recipe, which expects `just db-up` first). The `migrate`
// subcommand applies the ServerDatabase schema migrations against the
// Postgres pointed to by `DATABASE_URL` (`just db-migrate`).

import Foundation
import Hummingbird
import Logging
import ServerCore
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

case .none:
  do {
    let host = ProcessInfo.processInfo.environment["SERVER_HOST"] ?? "127.0.0.1"
    let port = ProcessInfo.processInfo.environment["SERVER_PORT"].flatMap(Int.init) ?? 8080
    let configuration = try PostgresDatabase.configurationFromEnvironment()
    try await PostgresDatabase.withClient(configuration: configuration, logger: logger) { client in
      let mutationStore = PostgresMutationStore(client: client, logger: logger)
      let application = buildApplication(
        mutationStore: mutationStore, logger: logger,
        configuration: ApplicationConfiguration(
          address: .hostname(host, port: port), serverName: "whatdo-server"))
      try await application.runService()
    }
  } catch {
    logger.error("Server failed: \(error)")
    exit(1)
  }

default: print("WhatDo server — usage: server [migrate]")
}
