import CasePaths
import Foundation
import SharedUtilities
import URLRouting

/// The set of sync endpoints, as one value both sides speak.
///
/// The client embeds a case to *print* a `URLRequestData` (an outgoing request);
/// the server *parses* an incoming request back into a case to dispatch it. There
/// are no hand-written URL strings on either side — the same ``syncRouter`` value
/// drives both directions (PRD §8.12).
@CasePathable public enum SyncRoute: Sendable, Equatable {
  /// `POST /sync/push` — upload a batch of local mutations.
  case push(PushRequest)

  /// `POST /sync/pull` — request the ordered log after a cursor.
  case pull(PullRequest)
}

/// The single source of truth for the client↔server sync boundary.
///
/// A `swift-url-routing` `ParserPrinter` that maps between ``SyncRoute`` and a
/// URL request. Both request and response bodies are JSON encoded/decoded with
/// the shared ``Foundation/JSONEncoder/whatDo`` configuration so dates round-trip
/// identically on both sides (see `SharedUtilities`' `JSON`).
///
/// Responses are *not* part of the router (they are not addressed by URL); a
/// caller pairs a route with its response DTO out of band —
/// ``SyncRoute/push(_:)`` with ``PushResponse`` and ``SyncRoute/pull(_:)`` with
/// ``PullResponse``.
public struct SyncRouter: ParserPrinter, Sendable {
  public init() {}

  public var body: some URLRouting.Router<SyncRoute> {
    OneOf {
      Route(.case(\SyncRoute.Cases.push)) {
        Method.post
        Path {
          "sync"
          "push"
        }
        Body(.json(PushRequest.self, decoder: .whatDo, encoder: .whatDo))
      }

      Route(.case(\SyncRoute.Cases.pull)) {
        Method.post
        Path {
          "sync"
          "pull"
        }
        Body(.json(PullRequest.self, decoder: .whatDo, encoder: .whatDo))
      }
    }
  }
}

/// The shared router instance. Import `SharedAPI` and use this on both sides
/// rather than constructing requests by hand.
public let syncRouter = SyncRouter()
