import Foundation
import Hummingbird

/// The `GET /health` liveness probe response body.
struct HealthStatus: Encodable, Sendable {
  var status = "ok"
  var time = Date()
}

/// `GET /health` — a plain liveness probe with no dependency on the database,
/// so it answers even if Postgres is unreachable (useful to distinguish "the
/// process is up" from "the process can serve sync traffic").
func handleHealth(_ request: Request, _ context: some RequestContext) async throws -> Response {
  try jsonResponse(HealthStatus())
}
