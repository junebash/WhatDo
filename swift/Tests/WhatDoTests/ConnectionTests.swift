import ConcurrencyExtras
import Foundation
import Testing

@testable import WhatDoClient

/// Against a fake server that behaves like server/oauth.ts: refresh tokens rotate, and redeeming one twice ends the
/// sign-in.
@Suite(.serialized)
struct ConnectionTests {
  @Test func refreshesOnceWhenManyCallsFindTheTokenExpired() async throws {
    let server = FakeServer()
    let saved = LockIsolated<Session?>(nil)
    let connection = server.connection(saved: saved)

    try await withThrowingTaskGroup(of: String.self) { group in
      for _ in 0..<5 { group.addTask { try await connection.freshSession().accessToken } }
      for try await token in group { #expect(token == "a2") }
    }
    #expect(server.state.value.refreshes == 1)
    #expect(server.state.value.replayed == false)
    #expect(saved.value?.refreshToken == "r2")
  }

  @Test func signsOutWhenTheServerEndsTheGrant() async throws {
    let server = FakeServer()
    server.state.withValue { $0.grantEnded = true }
    let saved = LockIsolated<Session?>(nil)
    saved.setValue(.stale)
    let connection = server.connection(saved: saved)

    await #expect(throws: WhatDoError.signedOut) {
      try await connection.freshSession()
    }
    #expect(saved.value == nil)
  }
}

extension Session {
  /// Its access token has expired.
  static let stale = Session(
    server: URL(string: "https://whatdo.test")!, tokenEndpoint: URL(string: "https://whatdo.test/token")!,
    revocationEndpoint: nil, clientID: "client", accessToken: "a1", refreshToken: "r1",
    expiresAt: Date().addingTimeInterval(-60))
}

final class FakeServer: Sendable {
  struct State {
    var refreshes = 0
    var replayed = false
    var grantEnded = false
    var validRefresh = "r1"
  }

  let state = LockIsolated(State())

  func connection(saved: LockIsolated<Session?>) -> Connection {
    Stub.server.setValue(self)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    return Connection(
      http: URLSession(configuration: configuration),
      storage: .init(load: { saved.value ?? .stale }, save: { saved.setValue($0) }))
  }

  func respond(to request: URLRequest, body: Data) -> (Int, [String: String], Data) {
    if request.url?.path() == "/token" {
      let form = URLComponents(string: "?\(String(decoding: body, as: UTF8.self))")?.queryItems ?? []
      let token = form.first { $0.name == "refresh_token" }?.value
      return state.withValue { state in
        guard !state.grantEnded, token == state.validRefresh else {
          state.replayed = !state.grantEnded
          return (400, [:], Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        state.refreshes += 1
        state.validRefresh = "r\(state.refreshes + 1)"
        let tokens = #"{"access_token":"a2","refresh_token":"\#(state.validRefresh)","expires_in":3600}"#
        return (200, [:], Data(tokens.utf8))
      }
    }
    return (404, [:], Data())
  }
}

final class Stub: URLProtocol, @unchecked Sendable {
  static let server = LockIsolated<FakeServer?>(nil)

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    // URLSession hands protocols the body as a stream.
    var body = Data()
    if let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        body.append(buffer, count: count)
      }
      stream.close()
    }
    let (status, headers, data) = Self.server.value!.respond(to: request, body: request.httpBody ?? body)
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }
}
