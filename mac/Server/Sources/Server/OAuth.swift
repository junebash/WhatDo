import Crypto
import Foundation
import GRDB
import HTTPTypes
import Hummingbird
import WhatDoWire

// A single-user OAuth 2.1 authorization server for /mcp and native devices, ported from server/oauth.ts with the same
// endpoints, token format, signing key and grants table, so clients connected to the Bun server stay connected.
// Approval needs the account's GitHub sign-in: /authorize sits behind oauth2-proxy, which sets X-Forwarded-User.
//
// Each approval is a grant row; client ids, codes and tokens are HMAC-signed claims that name it. Deleting the row
// (Disconnect, /revoke) cuts the client off at once. Refresh tokens rotate: each grant accepts only its latest one,
// and replaying an older one (or a used code) deletes the grant (RFC 9700), since only a copied token gets replayed.

private let minutes: Int64 = 60_000
private let days: Int64 = 24 * 60 * minutes

struct OAuth: Sendable {
  let database: DatabaseQueue
  let user: String
  let now: @Sendable () -> Int64
  /// HMAC-SHA256(secret, "whatdo-oauth:<user>"), as oauth.ts derives it.
  private let key: Data

  init(database: DatabaseQueue, secret: String, user: String, now: @escaping @Sendable () -> Int64) throws {
    self.database = database
    self.user = user
    self.now = now
    key = Data(
      HMAC<SHA256>.authenticationCode(for: Data("whatdo-oauth:\(user)".utf8), using: SymmetricKey(data: Data(secret.utf8))))
    // generation: 0 while the code is unredeemed, then the number of the one refresh token that still works.
    try database.write { db in
      try db.execute(
        sql: """
          CREATE TABLE IF NOT EXISTS whatdo_mcp_grants (
            id TEXT PRIMARY KEY,
            client_name TEXT,
            redirect_host TEXT NOT NULL,
            generation INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            used_at INTEGER NOT NULL
          )
          """)
    }
  }

  // MARK: Tokens

  private func mac(_ body: String) -> String {
    base64URL(Data(HMAC<SHA256>.authenticationCode(for: Data(body.utf8), using: SymmetricKey(data: key))))
  }

  func sign(_ claims: [(String, JSON)]) -> String {
    let body = base64URL(Data(JSON.object(claims).text.utf8))
    return "\(body).\(mac(body))"
  }

  func verify(_ token: String?, _ kind: String) -> JSON? {
    let parts = (token ?? "").split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
    let body = String(parts[0])
    let expected = Data(mac(body).utf8), given = Data(parts[1].utf8)
    // Constant time, so the comparison reveals nothing about the signature.
    guard expected.count == given.count, zip(expected, given).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0,
      let data = fromBase64URL(body), let claims = JSON.parse(String(decoding: data, as: UTF8.self)),
      claims["kind"]?.string == kind
    else { return nil }
    if let exp = claims["exp"]?.int64, exp <= now() { return nil }
    return claims
  }

  /// Whether the request carries an access token for a grant that still exists.
  func authorized(_ request: Request) async throws -> Bool {
    let header = request.headers[.authorization] ?? ""
    guard header.lowercased().hasPrefix("bearer "),
      let grant = verify(String(header.dropFirst(7)), "access")?["grant"]?.string
    else { return false }
    return try await database.read { db in
      try Bool.fetchOne(db, sql: "SELECT 1 FROM whatdo_mcp_grants WHERE id = ?", arguments: [grant]) ?? false
    }
  }

  func unauthorized(_ request: Request) -> Response {
    var response = json(.object([("error", .string("invalid_token"))]), status: .unauthorized)
    response.headers[.wwwAuthenticate] =
      "Bearer resource_metadata=\"\(origin(request))/.well-known/oauth-protected-resource/mcp\""
    return response
  }

  private func signedIn(_ request: Request) -> Bool {
    request.headers[HTTPField.Name("X-Forwarded-User")!] == user
  }

  /// Moves a grant from one generation to the next and issues its tokens. When the grant isn't at that generation, the
  /// code or refresh token was already used, so the grant is deleted.
  private func advance(_ grant: String, _ generation: Int64, _ client: String) async throws -> Response {
    let now = now()
    let moved = try await database.write { db in
      try db.execute(
        sql: "UPDATE whatdo_mcp_grants SET generation = ?, used_at = ? WHERE id = ? AND generation = ?",
        arguments: [generation + 1, now, grant, generation])
      if db.changesCount == 0 {
        try db.execute(sql: "DELETE FROM whatdo_mcp_grants WHERE id = ?", arguments: [grant])
        return false
      }
      return true
    }
    guard moved else { return json(.object([("error", .string("invalid_grant"))]), status: .badRequest) }
    return json(
      .object([
        ("access_token", .string(sign([("kind", "access"), ("grant", .string(grant)), ("exp", .int(now + 60 * minutes))]))),
        ("token_type", "Bearer"),
        ("expires_in", .int(3600)),
        (
          "refresh_token",
          .string(
            sign([
              ("kind", "refresh"), ("grant", .string(grant)), ("generation", .int(generation + 1)),
              ("client", .string(client)), ("exp", .int(now + 90 * days)),
            ]))
        ),
      ]))
  }

  // MARK: Authorization requests

  private struct Authorization {
    var clientID: String
    var name: String?
    var redirectURI: String
    var challenge: String
    var state: String?
  }

  private func authorization(_ params: [String: String]) -> Authorization? {
    let clientID = params["client_id"] ?? ""
    let redirectURI = params["redirect_uri"] ?? ""
    let challenge = params["code_challenge"] ?? ""
    guard let client = verify(clientID, "client"),
      (client["redirectUris"]?.array ?? []).contains(where: { $0.string == redirectURI }),
      params["response_type"] == "code", params["code_challenge_method"] == "S256", !challenge.isEmpty
    else { return nil }
    return Authorization(
      clientID: clientID, name: client["name"]?.string, redirectURI: redirectURI, challenge: challenge,
      state: params["state"])
  }

  private func page(_ params: [String: String], _ auth: Authorization) -> Response {
    let fields = ["response_type", "client_id", "redirect_uri", "code_challenge", "code_challenge_method", "state"]
      .compactMap { name in params[name].map { "<input type=\"hidden\" name=\"\(name)\" value=\"\(escape($0))\">" } }
      .joined()
    let html = """
      <!doctype html>
      <meta name="viewport" content="width=device-width,initial-scale=1"><title>Connect to WhatDo</title>
      <form method="post" style="font:16px system-ui;max-width:22rem;margin:15vh auto;padding:0 1rem;display:grid;gap:.75rem">
      <h1 style="font-size:1.25rem;margin:0">Connect to WhatDo</h1>
      <p style="margin:0"><b>\(escape(auth.name ?? "An app"))</b> at <b>\(escape(redirectTarget(auth.redirectURI)))</b> wants to read and change your tasks.</p>
      \(fields)<button autofocus style="font:inherit;padding:.5rem">Allow</button></form>
      """
    // No framing, so another page can't overlay it and trick a click on Allow.
    return text(
      html, contentType: "text/html",
      headers: [
        HTTPField.Name("Content-Security-Policy")!: "frame-ancestors 'none'", HTTPField.Name("X-Frame-Options")!: "DENY",
      ])
  }

  // MARK: Routes

  func addRoutes<Context: RequestContext>(to router: Router<Context>) {
    let resource: @Sendable (Request, Context) async throws -> Response = { request, _ in
      json(.object([("resource", .string("\(origin(request))/mcp")), ("authorization_servers", .array([.string(origin(request))]))]))
    }
    router.get("/.well-known/oauth-protected-resource", use: resource)
    router.get("/.well-known/oauth-protected-resource/mcp", use: resource)
    router.get("/.well-known/oauth-authorization-server") { request, _ in
      let base = origin(request)
      return json(
        .object([
          ("issuer", .string(base)),
          ("authorization_endpoint", .string("\(base)/authorize")),
          ("token_endpoint", .string("\(base)/token")),
          ("registration_endpoint", .string("\(base)/register")),
          ("revocation_endpoint", .string("\(base)/revoke")),
          ("response_types_supported", ["code"]),
          ("grant_types_supported", ["authorization_code", "refresh_token"]),
          ("code_challenge_methods_supported", ["S256"]),
          ("token_endpoint_auth_methods_supported", ["none"]),
          ("revocation_endpoint_auth_methods_supported", ["none"]),
        ]))
    }
    router.post("/register") { request, _ in
      let invalid = json(.object([("error", "invalid_client_metadata")]), status: .badRequest)
      guard let body = JSON.parse(try await bodyText(request)), let uris = body["redirect_uris"]?.array, !uris.isEmpty
      else { return invalid }
      let strings = uris.compactMap(\.string)
      guard strings.count == uris.count else { return invalid }
      if let name = body["client_name"], name.string == nil { return invalid }
      guard strings.allSatisfy(isRedirectURI) else {
        return json(.object([("error", "invalid_redirect_uri")]), status: .badRequest)
      }
      let name = body["client_name"]?.string
      var client: [(String, JSON)] = [("kind", "client"), ("redirectUris", .array(strings.map { .string($0) }))]
      if let name, !name.isEmpty { client.append(("name", .string(String(name.prefix(100))))) }
      var reply: [(String, JSON)] = [("client_id", .string(sign(client)))]
      if let name { reply.append(("client_name", .string(name))) }
      reply += [
        ("redirect_uris", .array(strings.map { .string($0) })),
        ("grant_types", ["authorization_code", "refresh_token"]),
        ("response_types", ["code"]),
        ("token_endpoint_auth_method", "none"),
      ]
      return json(.object(reply), status: .created)
    }
    router.get("/authorize") { request, _ in
      let params = formFields(request.uri.query ?? "")
      guard let auth = authorization(params) else { return badRequest }
      return signedIn(request) ? page(params, auth) : forbidden
    }
    router.post("/authorize") { request, _ in
      let params = formFields(try await bodyText(request))
      guard let auth = authorization(params) else { return badRequest }
      guard signedIn(request) else { return forbidden }
      let grant = UUID().uuidString.lowercased()
      let now = now()
      try await database.write { db in
        // Drops grants nobody has refreshed in 90 days (their refresh tokens have expired) and codes never redeemed.
        try db.execute(
          sql: "DELETE FROM whatdo_mcp_grants WHERE used_at < ? OR (generation = 0 AND created_at < ?)",
          arguments: [now - 90 * days, now - 5 * minutes])
        try db.execute(
          sql: """
            INSERT INTO whatdo_mcp_grants (id, client_name, redirect_host, generation, created_at, used_at)
            VALUES (?, ?, ?, 0, ?, ?)
            """,
          arguments: [grant, auth.name, redirectTarget(auth.redirectURI), now, now])
      }
      var query: [(String, String)] = [
        (
          "code",
          sign([
            ("kind", "code"), ("grant", .string(grant)), ("client", .string(auth.clientID)),
            ("redirectUri", .string(auth.redirectURI)), ("challenge", .string(auth.challenge)),
            ("exp", .int(now + 5 * minutes)),
          ])
        )
      ]
      if let state = auth.state { query.append(("state", state)) }
      query.append(("iss", origin(request)))
      return Response(status: .found, headers: [.location: withQuery(auth.redirectURI, query)])
    }
    router.post("/token") { request, _ in
      let params = formFields(try await bodyText(request))
      let invalidGrant = json(.object([("error", "invalid_grant")]), status: .badRequest)
      switch params["grant_type"] {
      case "authorization_code":
        guard let code = verify(params["code"], "code"), let grant = code["grant"]?.string,
          let client = code["client"]?.string, client == params["client_id"],
          code["redirectUri"]?.string == params["redirect_uri"],
          base64URL(Data(SHA256.hash(data: Data((params["code_verifier"] ?? "").utf8)))) == code["challenge"]?.string
        else { return invalidGrant }
        return try await advance(grant, 0, client)
      case "refresh_token":
        guard let refresh = verify(params["refresh_token"], "refresh"), let grant = refresh["grant"]?.string,
          let generation = refresh["generation"]?.int64, let client = refresh["client"]?.string,
          params["client_id"] == nil || params["client_id"] == client
        else { return invalidGrant }
        return try await advance(grant, generation, client)
      default:
        return json(.object([("error", "unsupported_grant_type")]), status: .badRequest)
      }
    }
    // RFC 7009: revoking either token ends the whole grant. Always 200, so it reveals nothing about the token.
    router.post("/revoke") { request, _ in
      let token = formFields(try await bodyText(request))["token"]
      if let grant = (verify(token, "refresh") ?? verify(token, "access"))?["grant"]?.string {
        try await database.write { db in
          try db.execute(sql: "DELETE FROM whatdo_mcp_grants WHERE id = ?", arguments: [grant])
        }
      }
      return Response(status: .ok)
    }
    // The app's Connected apps list, for the signed-in account (behind oauth2-proxy).
    router.get("/connected-apps") { request, _ in
      guard signedIn(request) else { return Response(status: .forbidden) }
      let since = now() - 90 * days
      let apps = try await database.read { db in
        try Row.fetchAll(
          db,
          sql: """
            SELECT id, client_name, redirect_host, created_at FROM whatdo_mcp_grants
            WHERE generation > 0 AND used_at >= ? ORDER BY created_at
            """, arguments: [since]
        ).map { row -> JSON in
          let name: String? = row["client_name"]
          return .object([
            ("id", .string(row["id"])), ("name", name.map { .string($0) } ?? .null),
            ("host", .string(row["redirect_host"])), ("connectedAt", .int(row["created_at"])),
          ])
        }
      }
      return json(.array(apps))
    }
    router.delete("/connected-apps/:id") { request, context in
      guard signedIn(request) else { return Response(status: .forbidden) }
      let id = context.parameters.get("id") ?? ""
      try await database.write { db in
        try db.execute(sql: "DELETE FROM whatdo_mcp_grants WHERE id = ?", arguments: [id])
      }
      return Response(status: .noContent)
    }
  }

  private var badRequest: Response { text("Invalid authorization request", status: .badRequest) }
  private var forbidden: Response { text("Sign in to WhatDo as \(user) first", status: .forbidden) }
}

// MARK: Helpers

extension JSON: ExpressibleByStringLiteral, ExpressibleByArrayLiteral {
  public init(stringLiteral value: String) { self = .string(value) }
  public init(arrayLiteral elements: JSON...) { self = .array(elements) }
}

/// The URL this server is reached at. Behind a proxy that doesn't set X-Forwarded-Proto, assumes https.
func origin(_ request: Request) -> String {
  let host = request.head.authority ?? "localhost"
  let name = host.hasPrefix("[") ? String(host.prefix { $0 != "]" }) + "]" : String(host.prefix { $0 != ":" })
  let local = ["localhost", "127.0.0.1", "[::1]"].contains(name)
  let proto = request.headers[HTTPField.Name("X-Forwarded-Proto")!] ?? (local ? "http" : "https")
  return "\(proto)://\(host)"
}

func json(_ value: JSON, status: HTTPResponse.Status = .ok) -> Response {
  text(value.text, status: status, contentType: "application/json", headers: [.cacheControl: "no-store"])
}

func text(
  _ body: String, status: HTTPResponse.Status = .ok, contentType: String = "text/plain; charset=utf-8",
  headers: HTTPFields = [:]
) -> Response {
  var fields = headers
  fields[.contentType] = contentType
  return Response(status: status, headers: fields, body: .init(byteBuffer: ByteBuffer(string: body)))
}

func bodyText(_ request: Request) async throws -> String {
  String(buffer: try await request.body.collect(upTo: 1 << 20))
}

/// `application/x-www-form-urlencoded` fields, the first value of each name.
func formFields(_ encoded: String) -> [String: String] {
  var fields: [String: String] = [:]
  for pair in encoded.split(separator: "&") {
    let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    let decode = { (s: Substring) in s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(s) }
    let name = decode(parts[0])
    if fields[name] == nil { fields[name] = parts.count > 1 ? decode(parts[1]) : "" }
  }
  return fields
}

private let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

/// The URL with these query fields set, replacing any with the same name.
func withQuery(_ url: String, _ fields: [(String, String)]) -> String {
  var components = URLComponents(string: url)!
  let names = Set(fields.map(\.0))
  var items = (components.percentEncodedQueryItems ?? []).filter { !names.contains($0.name) }
  for (name, value) in fields {
    items.append(URLQueryItem(name: name, value: value.addingPercentEncoding(withAllowedCharacters: unreserved)))
  }
  components.percentEncodedQueryItems = items
  return components.string!
}

// Loopback http is allowed for local clients such as Claude Code, and a reverse-domain private-use scheme (RFC 8252
// §7.1) for native apps such as the Mac app (com.junebash.whatdo:/oauth). PKCE keeps an intercepted code useless.
func isRedirectURI(_ uri: String) -> Bool {
  guard let url = URLComponents(string: uri), let scheme = url.scheme?.lowercased() else { return false }
  if scheme == "https" { return url.host?.isEmpty == false }
  if scheme == "http" { return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(url.host ?? "") }
  return scheme.range(of: #"^[a-z][a-z0-9-]*(\.[a-z0-9-]+)+$"#, options: .regularExpression) != nil
}

/// Where a redirect goes, as the consent page and Connected apps show it: its host, or a native app's scheme.
func redirectTarget(_ uri: String) -> String {
  guard let url = URLComponents(string: uri) else { return uri }
  if let host = url.host, !host.isEmpty { return url.port.map { "\(host):\($0)" } ?? host }
  return url.scheme ?? uri
}

func escape(_ s: String) -> String {
  var out = ""
  for c in s {
    switch c {
    case "&": out += "&#38;"
    case "<": out += "&#60;"
    case ">": out += "&#62;"
    case "\"": out += "&#34;"
    default: out.append(c)
    }
  }
  return out
}

func base64URL(_ data: Data) -> String {
  data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    .replacingOccurrences(of: "=", with: "")
}

func fromBase64URL(_ text: String) -> Data? {
  var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
  while s.count % 4 != 0 { s += "=" }
  return Data(base64Encoded: s)
}
