import Foundation
import Hummingbird
import URLRouting

/// Convert an incoming Hummingbird ``HummingbirdCore/Request`` into the
/// `URLRequestData` the shared `SharedAPI.syncRouter` parses.
///
/// This is the server-side mirror of the client's `URLRequestData(request:)`
/// (built from a Foundation `URLRequest`): both end up feeding the identical
/// `syncRouter` value, so a route it prints on the client is guaranteed to be
/// one it can parse on the server. Only the pieces `syncRouter` actually reads
/// (method, path, body) are populated — the sync routes carry no query
/// parameters and don't inspect headers.
///
/// Collects the whole body into memory (bounded by `context.maxUploadSize`),
/// which is appropriate for a push/pull payload but not a general-purpose
/// streaming conversion.
func requestData(
  for request: Request,
  context: some RequestContext
) async throws -> URLRequestData {
  var data = URLRequestData()
  data.method = request.method.rawValue
  data.path = request.uri.path.split(separator: "/")[...]
  let body = try await request.body.collect(upTo: context.maxUploadSize)
  data.body = body.readableBytes > 0 ? Data(buffer: body) : nil
  return data
}
