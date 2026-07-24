import Foundation
import Logging
import PostgresNIO

/// Connection wiring for the server's Postgres instance: turns a
/// `postgres://…` URL into a `PostgresClient.Configuration` and runs a client
/// for the duration of a piece of work.
public enum PostgresDatabase {
  /// The default local connection string, matching `docker-compose.yml` and the
  /// `Justfile`. Used when `DATABASE_URL` is unset.
  public static let defaultURL = "postgres://whatdo:whatdo@localhost:5432/whatdo"

  /// Build a client configuration from the `DATABASE_URL` environment variable,
  /// falling back to ``defaultURL`` for local development.
  public static func configurationFromEnvironment(
    _ environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> PostgresClient.Configuration {
    try configuration(from: environment["DATABASE_URL"] ?? defaultURL)
  }

  /// Parse a `postgres://user:password@host:port/database` URL into a client
  /// configuration. TLS is disabled — the slice targets a local Docker Postgres.
  public static func configuration(from urlString: String) throws -> PostgresClient.Configuration {
    guard let components = URLComponents(string: urlString), let host = components.host,
      !host.isEmpty
    else { throw PostgresDatabaseError.invalidURL(urlString) }

    let database = components.path.hasPrefix("/") ? String(components.path.dropFirst()) : ""
    return PostgresClient.Configuration(
      host: host,
      port: components.port ?? 5432,
      username: components.user ?? "whatdo",
      password: components.password,
      database: database.isEmpty ? nil : database,
      tls: .disable
    )
  }

  /// Run a `PostgresClient` for the duration of `body`.
  ///
  /// A `PostgresClient` only services queries while its `run()` method is
  /// executing (PostgresNIO), so this spins that up in a child task, hands the
  /// live client to `body`, then cancels the run task to shut the pool down —
  /// whether `body` returns or throws.
  public static func withClient<T: Sendable>(
    configuration: PostgresClient.Configuration,
    logger: Logger,
    _ body: @Sendable (PostgresClient) async throws -> T
  ) async throws -> T {
    let client = PostgresClient(configuration: configuration)
    return try await withThrowingTaskGroup(of: Void.self, returning: T.self) { group in
      group.addTask { await client.run() }
      do {
        let result = try await body(client)
        group.cancelAll()
        return result
      } catch {
        group.cancelAll()
        throw error
      }
    }
  }
}

/// Failures constructing a Postgres configuration.
public enum PostgresDatabaseError: Error, Sendable, Equatable {
  /// The connection string could not be parsed into host/database components.
  case invalidURL(String)
}
