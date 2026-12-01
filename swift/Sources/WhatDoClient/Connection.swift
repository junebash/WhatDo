import CryptoKit
import Foundation

/// The app's line to a WhatDo server: OAuth for its MCP endpoint (server/oauth.ts), then MCP tool calls over HTTP.
///
/// An actor so that an expired token is refreshed once, however many calls find it expired: refresh tokens rotate,
/// and the server ends the whole connection when a used one comes back.
actor Connection {
  /// Where the session is kept between launches.
  struct Storage: Sendable {
    var load: @Sendable () -> Session?
    var save: @Sendable (Session?) -> Void
  }

  /// A reverse-domain private-use scheme (RFC 8252 §7.1), which the server accepts for native apps.
  static let callbackScheme = "com.junebash.whatdo"
  static let redirectURI = "\(callbackScheme):/oauth"
  static let protocolVersion = "2025-06-18"

  private let http: URLSession
  private let storage: Storage
  private let now: @Sendable () -> Date
  private var session: Session?
  private var refreshing: Task<Session, any Error>?
  private var mcpSessionID: String?
  private var initializing: Task<String, any Error>?
  private var lastRequestID = 0

  init(http: URLSession = .shared, storage: Storage, now: @escaping @Sendable () -> Date = { Date() }) {
    self.http = http
    self.storage = storage
    self.now = now
    session = storage.load()
  }

  // MARK: Signing in

  func signIn(to server: URL, authenticate: @Sendable (URL) async throws -> URL) async throws {
    let metadata = try await fetch(
      Metadata.self, URLRequest(url: server.appending(path: ".well-known/oauth-authorization-server")))
    var register = URLRequest(url: metadata.registrationEndpoint)
    register.httpMethod = "POST"
    register.setValue("application/json", forHTTPHeaderField: "Content-Type")
    register.httpBody = try JSONEncoder().encode(
      ["redirect_uris": [.string(Self.redirectURI)], "client_name": "WhatDo for Mac"] as JSON)
    let client = try await fetch(Registration.self, register)

    let verifier = Self.randomToken()
    let state = Self.randomToken()
    var authorize = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false)!
    authorize.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: client.clientId),
      URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
      URLQueryItem(name: "code_challenge", value: Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "state", value: state),
    ]
    let callback = try await authenticate(authorize.url!)
    let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
    guard value("state") == state, let code = value("code") else {
      throw WhatDoError.rejected(value("error_description") ?? "The server didn't approve signing in.")
    }

    let tokens = try await fetch(
      Tokens.self,
      Self.form(
        metadata.tokenEndpoint,
        [
          "grant_type": "authorization_code", "code": code, "client_id": client.clientId,
          "redirect_uri": Self.redirectURI, "code_verifier": verifier,
        ]))
    mcpSessionID = nil
    adopt(
      Session(
        server: server, tokenEndpoint: metadata.tokenEndpoint, revocationEndpoint: metadata.revocationEndpoint,
        clientID: client.clientId, accessToken: tokens.accessToken, refreshToken: tokens.refreshToken,
        expiresAt: now().addingTimeInterval(tokens.expiresIn)))
  }

  /// Ends the server's grant too, so the Mac drops off the PWA's Connected apps.
  func signOut() async {
    if let session, let revoke = session.revocationEndpoint {
      _ = try? await http.data(for: Self.form(revoke, ["token": session.refreshToken]))
    }
    end()
  }

  // MARK: Calling tools

  /// Calls a tool and decodes its structured result.
  func query<Output: Decodable & Sendable>(
    _ tool: String, _ arguments: [String: JSON] = [:], as _: Output.Type
  ) async throws -> Output {
    let result: ToolResult<Output> = try await callTool(tool, arguments)
    guard let output = result.structuredContent else { throw WhatDoError.server("\(tool) returned nothing.") }
    return output
  }

  /// Calls a tool for its effect, returning its text, such as a new task's id.
  @discardableResult
  func perform(_ tool: String, _ arguments: [String: JSON]) async throws -> String {
    let result: ToolResult<Nothing> = try await callTool(tool, arguments)
    return result.text
  }

  private func callTool<Output>(_ tool: String, _ arguments: [String: JSON]) async throws -> ToolResult<Output> {
    let result: ToolResult<Output> = try await rpc("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
    if result.isError == true { throw Self.refusal(result.text) }
    return result
  }

  private func rpc<Result: Decodable & Sendable>(_ method: String, _ params: JSON) async throws -> Result {
    let sessionID = try await mcpSession()
    let (data, response) = try await post(method, params, sessionID: sessionID)
    // The server forgets MCP sessions when it restarts: start a new one and ask once more.
    guard response.statusCode == 404 else { return try Self.decode(data, response) }
    if mcpSessionID == sessionID { mcpSessionID = nil }
    let (retryData, retryResponse) = try await post(method, params, sessionID: try await mcpSession())
    return try Self.decode(retryData, retryResponse)
  }

  private func mcpSession() async throws -> String {
    if let mcpSessionID { return mcpSessionID }
    if let initializing { return try await initializing.value }
    let task = Task { try await initialize() }
    initializing = task
    defer { initializing = nil }
    let id = try await task.value
    mcpSessionID = id
    return id
  }

  private func initialize() async throws -> String {
    let params: JSON = [
      "protocolVersion": .string(Self.protocolVersion), "capabilities": [:],
      "clientInfo": ["name": "WhatDo for Mac", "version": "0.1.0"],
    ]
    let (data, response) = try await post("initialize", params, sessionID: nil)
    let _: Nothing = try Self.decode(data, response)
    guard let id = response.value(forHTTPHeaderField: "mcp-session-id") else {
      throw WhatDoError.server("The server didn't start an MCP session.")
    }
    _ = try await post("notifications/initialized", nil, sessionID: id)
    return id
  }

  /// Sends a JSON-RPC message to /mcp; without params it's a notification, which gets no reply.
  private func post(_ method: String, _ params: JSON?, sessionID: String?) async throws -> (Data, HTTPURLResponse) {
    var message: [String: JSON] = ["jsonrpc": "2.0", "method": .string(method)]
    if let params {
      lastRequestID += 1
      message["id"] = .int(lastRequestID)
      message["params"] = params
    }
    let body = try JSONEncoder().encode(JSON.object(message))
    return try await authorized { session in
      var request = URLRequest(url: session.server.appending(path: "mcp"))
      request.httpMethod = "POST"
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
      if let sessionID {
        request.setValue(sessionID, forHTTPHeaderField: "mcp-session-id")
        request.setValue(Self.protocolVersion, forHTTPHeaderField: "mcp-protocol-version")
      }
      return request
    }
  }

  // MARK: Tokens

  /// Sends a request with the access token, refreshing it first when it's about to expire, or once when the
  /// server turns it down.
  private func authorized(_ request: (Session) -> URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard var current = session else { throw WhatDoError.signedOut }
    if current.expiresAt < now().addingTimeInterval(60) { current = try await refreshed(from: current) }
    for attempt in 0..<2 {
      var authorizedRequest = request(current)
      authorizedRequest.setValue("Bearer \(current.accessToken)", forHTTPHeaderField: "Authorization")
      let (data, response) = try await http.data(for: authorizedRequest)
      guard let response = response as? HTTPURLResponse else { throw WhatDoError.server("No HTTP response.") }
      if response.statusCode != 401 { return (data, response) }
      if attempt == 0 { current = try await refreshed(from: current) }
    }
    end()
    throw WhatDoError.signedOut
  }

  /// The session after `stale`'s refresh token is redeemed: by this call, by one already under way, or by one that
  /// already finished.
  private func refreshed(from stale: Session) async throws -> Session {
    if let refreshing { return try await refreshing.value }
    guard let session else { throw WhatDoError.signedOut }
    if session.refreshToken != stale.refreshToken { return session }
    let task = Task { try await redeem(stale) }
    refreshing = task
    defer { refreshing = nil }
    return try await task.value
  }

  private func redeem(_ stale: Session) async throws -> Session {
    let request = Self.form(
      stale.tokenEndpoint,
      ["grant_type": "refresh_token", "refresh_token": stale.refreshToken, "client_id": stale.clientID])
    let (data, response) = try await http.data(for: request)
    switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
    case 200..<300:
      let tokens = try Self.oauthDecoder.decode(Tokens.self, from: data)
      var renewed = stale
      renewed.accessToken = tokens.accessToken
      renewed.refreshToken = tokens.refreshToken
      renewed.expiresAt = now().addingTimeInterval(tokens.expiresIn)
      return adopt(renewed)
    case 400, 401:
      // Disconnected in the PWA, unused for 90 days, or replayed: only signing in again helps.
      end()
      throw WhatDoError.signedOut
    case let status:
      throw WhatDoError.server("Refreshing the sign-in failed (\(status)).")
    }
  }

  @discardableResult
  private func adopt(_ new: Session) -> Session {
    session = new
    storage.save(new)
    return new
  }

  private func end() {
    session = nil
    mcpSessionID = nil
    storage.save(nil)
  }

  // MARK: Helpers

  private func fetch<T: Decodable>(_: T.Type, _ request: URLRequest) async throws -> T {
    let (data, response) = try await http.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      throw WhatDoError.server("\(request.url?.path() ?? "The server") answered \(status). Is this a WhatDo server?")
    }
    return try Self.oauthDecoder.decode(T.self, from: data)
  }

  private static let oauthDecoder = {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
  }()

  private static func decode<Result: Decodable>(_ data: Data, _ response: HTTPURLResponse) throws -> Result {
    guard (200..<300).contains(response.statusCode) else {
      throw WhatDoError.server("The server answered \(response.statusCode).")
    }
    var body = data
    // Streamed replies carry the JSON-RPC response as the data of their last event.
    if response.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true,
      let event = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).last(where: {
        $0.hasPrefix("data:")
      })
    {
      body = Data(event.dropFirst(5).utf8)
    }
    let envelope = try JSONDecoder().decode(Envelope<Result>.self, from: body)
    if let error = envelope.error { throw WhatDoError.server(error.message) }
    guard let result = envelope.result else { throw WhatDoError.server("The server sent an empty reply.") }
    return result
  }

  /// A failed tool's text is its error as JSON, such as {"_tag":"Rejected","message":"…"}.
  private static func refusal(_ text: String) -> WhatDoError {
    struct Refusal: Decodable {
      var tag: String
      var message: String?
      enum CodingKeys: String, CodingKey {
        case tag = "_tag"
        case message
      }
    }
    guard let refusal = try? JSONDecoder().decode(Refusal.self, from: Data(text.utf8)) else { return .rejected(text) }
    switch refusal.tag {
    case "TaskNotFound": return .rejected("That task is gone. It may have been deleted on another device.")
    case "StorageError": return .server("The server couldn't save that. Try again.")
    default: return .rejected(refusal.message ?? refusal.tag)
    }
  }

  private static func form(_ url: URL, _ fields: [String: String]) -> URLRequest {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(
      fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.joined(separator: "&").utf8)
    return request
  }

  private static func randomToken() -> String {
    base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
  }

  private static func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
  }
}

/// A signed-in server and the tokens for its /mcp.
struct Session: Codable, Equatable, Sendable {
  var server: URL
  var tokenEndpoint: URL
  var revocationEndpoint: URL?
  var clientID: String
  var accessToken: String
  var refreshToken: String
  var expiresAt: Date
}

private struct Metadata: Decodable {
  var authorizationEndpoint: URL
  var tokenEndpoint: URL
  var registrationEndpoint: URL
  var revocationEndpoint: URL?
}

private struct Registration: Decodable {
  var clientId: String
}

private struct Tokens: Decodable {
  var accessToken: String
  var refreshToken: String
  var expiresIn: TimeInterval
}

private struct Envelope<Result: Decodable>: Decodable {
  struct Failure: Decodable {
    var message: String
  }
  var result: Result?
  var error: Failure?
}

struct ToolResult<Structured: Decodable & Sendable>: Decodable, Sendable {
  struct Content: Decodable, Sendable {
    var text: String?
  }
  var content: [Content]
  var structuredContent: Structured?
  var isError: Bool?

  var text: String { content.compactMap(\.text).joined() }
}

struct Nothing: Decodable, Sendable {}
