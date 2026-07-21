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
  private func route(
    for request: Request,
    context: some RequestContext,
    expecting kind: String
  ) async throws -> SyncRoute {
    var data = try await requestData(for: request, context: context)
    do {
      return try syncRouter.parse(&data)
    } catch {
      throw HTTPError(.badRequest, message: "Malformed \(kind) request: \(error)")
    }
  }

  func handlePush(
    _ request: Request,
    _ context: some RequestContext
  ) async throws -> Response {
    guard
      case .push(let pushRequest) = try await route(
        for: request,
        context: context,
        expecting: "push"
      )
    else { throw HTTPError(.badRequest, message: "Expected a sync push request.") }

    // The whole batch lands in one ordered transaction (JB-258): accepted
    // mutations get a contiguous, totally-ordered block of sequences. Within
    // that transaction each mutation is independently validated (JB-260): one
    // referencing a tombstoned/unknown entity is rejected with a reason and
    // never touches materialized state, while the rest of the batch still
    // lands — never silently (PRD §8.10). Only a genuine store failure (e.g.
    // lost DB connectivity) falls to the catch below, which rejects the whole
    // batch explicitly rather than leaving the client's push unanswered.
    do {
      let result = try await mutationStore.appendBatch(pushRequest.mutations)
      var cursor = PullCursor.initial
      for mutation in result.accepted { cursor.advance(past: mutation) }
      let rejected = result.rejected.map {
        RejectedMutation(id: $0.id, reason: SyncRejectionReason($0.reason))
      }
      return try jsonResponse(
        PushResponse(accepted: result.accepted.map(\.id), rejected: rejected, cursor: cursor))
    } catch {
      context.logger.error("Rejected push batch", metadata: ["error": "\(error)"])
      let rejected = pushRequest.mutations.map {
        RejectedMutation(id: $0.id, reason: .other("\(error)"))
      }
      return try jsonResponse(PushResponse(accepted: [], rejected: rejected, cursor: .initial))
    }
  }

  func handlePull(
    _ request: Request,
    _ context: some RequestContext
  ) async throws -> Response {
    guard
      case .pull(let pullRequest) = try await route(
        for: request,
        context: context,
        expecting: "pull"
      )
    else { throw HTTPError(.badRequest, message: "Expected a sync pull request.") }

    let mutations = try await mutationStore.mutations(since: pullRequest.cursor)
    var cursor = pullRequest.cursor
    for mutation in mutations { cursor.advance(past: mutation) }
    return try jsonResponse(PullResponse(mutations: mutations, cursor: cursor))
  }
}
