import Foundation
import GRDB
import Hummingbird
import HTTPTypes
import HummingbirdWebSocket
import WhatDoSync

/// The whole backend, one process and one SQLite file: the built PWA, sync, and (with an account) OAuth and MCP.
public struct Configuration: Sendable {
  public var host = "0.0.0.0"
  public var port = 3000
  /// Its own file, never the Bun server's, so switching back leaves that one as it was.
  public var database = "whatdo-swift.db"
  /// The built PWA.
  public var dist = "dist"
  /// The GitHub login oauth2-proxy signs in. Without one, sync is open to anyone who can reach it, and there's no
  /// OAuth or MCP: only for a server on a private network.
  public var accountUser: String?
  public var timeZone = TimeZone.current

  public init() {}

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Self {
    var config = Self()
    if let host = env["HOST"] { config.host = host }
    if let port = env["PORT"].flatMap(Int.init) { config.port = port }
    if let database = env["DB_SWIFT"] { config.database = database }
    if let dist = env["DIST"] { config.dist = dist }
    config.accountUser = env["WHATDO_ACCOUNT_USER"].flatMap { $0.isEmpty ? nil : $0 }
    if let zone = env["TZ"].flatMap(TimeZone.init(identifier:)) { config.timeZone = zone }
    return config
  }
}

public typealias AppContext = BasicWebSocketRequestContext

/// The account's signing secret: the old sync key when it was imported (`whatdo-server import`), so OAuth tokens
/// issued by the Bun server stay valid, or a new random one. Created once; a later start never replaces it.
func accountSecret(_ database: DatabaseQueue, user: String) throws -> String {
  try database.write { db in
    try db.execute(sql: "CREATE TABLE IF NOT EXISTS whatdo_account (user TEXT PRIMARY KEY, sync_key TEXT NOT NULL)")
    let created = base64URL(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
    try db.execute(
      sql: "INSERT INTO whatdo_account (user, sync_key) VALUES (?, ?) ON CONFLICT (user) DO NOTHING",
      arguments: [user, created])
    return try String.fetchOne(db, sql: "SELECT sync_key FROM whatdo_account WHERE user = ?", arguments: [user])!
  }
}

public func buildRouter(
  _ config: Configuration, database: DatabaseQueue,
  now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
) throws -> (router: Router<AppContext>, log: Log) {
  let log = try Log(database: database)
  let router = Router(context: AppContext.self)
  // Pages revalidate on every load: a browser keeping index.html by heuristic would load a bundle the deploy removed.
  router.add(middleware: FileMiddleware(config.dist, cacheControl: .init([(.textHtml, [.noCache])]), searchForIndexHtml: true))

  router.get("/api/v1/hello") { _, _ in json(.object([("protocol", .int(Int64(Message.protocolVersion)))])) }

  let serve: WebSocketDataHandler<WebSocketRouterContext<AppContext>> = { inbound, outbound, _ in
    try await Sync.serve(inbound, outbound, log: log)
  }
  if let user = config.accountUser {
    let oauth = try OAuth(database: database, secret: try accountSecret(database, user: user), user: user, now: now)
    oauth.addRoutes(to: router)
    // The browser, through oauth2-proxy's session. The proxy strips any X-Forwarded-User the client sends.
    router.ws("/api/v1/sync", shouldUpgrade: { request, _ in
      guard request.headers[HTTPField.Name("X-Forwarded-User")!] == user else { throw HTTPError(.unauthorized) }
      return .upgrade([:])
    }, onUpgrade: serve)
    // Native devices, with this server's OAuth. oauth2-proxy lets it through without a session (skip_auth_routes),
    // so it ignores X-Forwarded-User, which a client could send here.
    router.ws("/api/v1/device-sync", shouldUpgrade: { request, _ in
      guard try await oauth.authorized(request) else { throw HTTPError(.unauthorized) }
      return .upgrade([:])
    }, onUpgrade: serve)
    Mcp(log: log, timeZone: config.timeZone, now: now).addRoutes(to: router, oauth: oauth)
  } else {
    router.ws("/api/v1/sync", onUpgrade: serve)
  }

  // The PWA's routes are its own: anything else that isn't a file gets the app. FileMiddleware serves a file only
  // when the route answers 404, so a path that names one does.
  let index = URL(fileURLWithPath: config.dist).appending(path: "index.html")
  let dist = URL(fileURLWithPath: config.dist).standardizedFileURL.path
  router.get("**") { request, _ in
    let path = request.uri.path.removingPercentEncoding ?? request.uri.path
    var isDirectory: ObjCBool = false
    if !path.contains(".."), FileManager.default.fileExists(atPath: dist + path, isDirectory: &isDirectory),
      !isDirectory.boolValue
    {
      throw HTTPError(.notFound)
    }
    guard let html = try? String(contentsOf: index, encoding: .utf8) else { return Response(status: .notFound) }
    return text(html, contentType: "text/html; charset=utf-8")
  }
  return (router, log)
}

public func buildApplication(_ config: Configuration) throws -> some ApplicationProtocol {
  let database = try DatabaseQueue(path: config.database)
  let (router, _) = try buildRouter(config, database: database)
  return Application(
    router: router,
    server: .http1WebSocketUpgrade(webSocketRouter: router, configuration: .init(maxFrameSize: 16 << 20)),
    configuration: .init(address: .hostname(config.host, port: config.port), serverName: "WhatDo")
  )
}
