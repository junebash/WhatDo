import Hummingbird
import Logging
import ServerDatabase
import SharedAPI
import SharedMutations
import SharedUtilities
import URLRouting

/// The `/sync/push` and `/sync/pull` handlers, injected with the
/// ``ServerDatabase/MutationStore`` that persists and orders the log.
///
/// Both handlers rebuild the incoming request as a `URLRequestData`
/// (``requestData(for:context:)``) and dispatch it through the shared
/// `SharedAPI.syncRouter` rather than hand-decoding JSON, so the server can
/// never disagree with the client about what a push/pull request looks like.
struct SyncEndpoints<Store: MutationStore>: Sendable {
  let mutationStore: Store

  /// Parse `request` into the ``SharedAPI/SyncRoute`` case Hummingbird's own
  /// path routing already told us to expect. Only fails if the request body
  /// doesn't decode as the expected DTO — the method/path have already been
  /// matched by the `Router` before this handler runs.
  private func route(for request: Request, context: some RequestContext, expecting kind: String)
    async throws -> SyncRoute
  {
    var data = try await requestData(for: request, context: context)
    do { return try syncRouter.parse(&data) } catch {
      throw HTTPError(.badRequest, message: "Malformed \(kind) request: \(error)")
    }
  }

  func handlePush(_ request: Request, _ context: some RequestContext) async throws -> Response {
    guard
      case .push(let pushRequest) = try await route(
        for: request, context: context, expecting: "push")
    else { throw HTTPError(.badRequest, message: "Expected a sync push request.") }

    var accepted: [ID<Mutation>] = []
    var rejected: [RejectedMutation] = []
    for mutation in pushRequest.mutations {
      do {
        let ordered = try await mutationStore.append(mutation)
        accepted.append(ordered.id)
      } catch {
        context.logger.error(
          "Rejected mutation", metadata: ["mutation.id": "\(mutation.id)", "error": "\(error)"])
        rejected.append(RejectedMutation(id: mutation.id, reason: .other("\(error)")))
      }
    }
    return try jsonResponse(PushResponse(accepted: accepted, rejected: rejected))
  }

  func handlePull(_ request: Request, _ context: some RequestContext) async throws -> Response {
    guard
      case .pull(let pullRequest) = try await route(
        for: request, context: context, expecting: "pull")
    else { throw HTTPError(.badRequest, message: "Expected a sync pull request.") }

    let mutations = try await mutationStore.mutations(since: pullRequest.cursor)
    var cursor = pullRequest.cursor
    for mutation in mutations { cursor.advance(past: mutation) }
    return try jsonResponse(PullResponse(mutations: mutations, cursor: cursor))
  }
}
