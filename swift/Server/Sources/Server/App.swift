import Foundation
import GRDB
import Hummingbird
import HTTPTypes
import HummingbirdWebSocket
import WhatDoSync

/// One process and one SQLite file for sync and (with an account) OAuth and MCP.
public struct Configuration: Sendable {
  public var host = "0.0.0.0"
  public var port = 3000
  /// DB_SWIFT. Not DB, which named the retired Bun server's file.
  public var database = "whatdo-swift.db"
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
  router.get("/") { _, _ in
    text("The WhatDo web app has retired. Use WhatDo on Mac or iPhone. Sync and MCP are still available.", status: .gone)
  }
  // Retire installed PWAs on their next worker update without clearing unsynced data or reloading open tabs.
  router.get("/sw.js") { _, _ in
    text("""
      self.addEventListener('install', event => event.waitUntil(self.skipWaiting()));
      self.addEventListener('activate', event => event.waitUntil(self.registration.unregister()));
      """, contentType: "text/javascript", headers: [.cacheControl: "no-store"])
  }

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
