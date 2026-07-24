import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import SharedUtilities

/// Encode `value` with the shared `JSONEncoder.whatDo` and wrap it in a
/// `Response` — the boundary encoding every sync response uses so a client
/// decoding with `JSONDecoder.whatDo` always agrees with what the server sent.
func jsonResponse(_ value: some Encodable, status: HTTPResponse.Status = .ok) throws -> Response {
  let data = try JSONEncoder.whatDo.encode(value)
  var headers = HTTPFields()
  headers[.contentType] = "application/json; charset=utf-8"
  headers[.contentLength] = String(data.count)
  return Response(
    status: status,
    headers: headers,
    body: .init(byteBuffer: ByteBuffer(bytes: data))
  )
}
