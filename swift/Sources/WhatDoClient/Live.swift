import Dependencies
import Foundation
import WhatDoCore

extension WhatDoClient: DependencyKey {
  public static let liveValue: WhatDoClient = {
    let account = Account(connection: Connection(storage: .keychain))
    return WhatDoClient(
      server: { Connection.Storage.keychain.load()?.server },
      signIn: { server in try await account.signIn(to: server) },
      signOut: { await account.signOut() },
      updates: { await account.updates() },
      addTask: { title, context, placement in
        let id = Todo.ID(rawValue: UUID().uuidString.lowercased())
        try await account.write(.taskCreated(id: id, title: title, placement: placement ?? .inbox, context: context))
        return id
      },
      renameTask: { id, title in try await account.write(.taskRenamed(id: id, title: title)) },
      moveTask: { id, placement in try await account.write(.taskMoved(id: id, to: placement)) },
      setNotes: { id, notes in try await account.write(.taskNotesSet(id: id, notes: notes)) },
      setContext: { id, context in try await account.write(.taskContextSet(id: id, context: context)) },
      logHabit: { id, date, undone in try await account.write(.habitLogged(id: id, date: date, undone: undone)) }
    )
  }()
}

/// The signed-in account and this Mac's device for it, started on first use and forgotten on signing out.
private actor Account {
  let connection: Connection
  private var device: Device?

  init(connection: Connection) {
    self.connection = connection
  }

  func signIn(to server: URL) async throws {
    try await connection.signIn(to: server, authenticate: WebAuthenticator.authenticate)
  }

  func signOut() async {
    await device?.stop()
    device = nil
    await connection.signOut()
    try? FileManager.default.removeItem(at: Self.directory)
  }

  func updates() async -> AsyncStream<Snapshot> {
    do {
      return await (try current()).updates()
    } catch {
      let signedOut = (error as? WhatDoError) == .signedOut
      return AsyncStream {
        if signedOut { $0.yield(Snapshot(sync: .signedOut)) }
        $0.finish()
      }
    }
  }

  func write(_ event: TaskEvent) async throws {
    try await current().write(event)
  }

  private func current() throws -> Device {
    if let device { return device }
    guard let server = Connection.Storage.keychain.load()?.server else { throw WhatDoError.signedOut }
    let connection = connection
    let created = try Device(disk: try Disk(path: try Self.file(for: server).path), open: { try await connection.openSync() })
    device = created
    Task { await created.start() }
    return created
  }

  /// Application Support/Sync, in the app's container. Signing out removes it.
  private static var directory: URL {
    URL.applicationSupportDirectory.appending(path: "Sync")
  }

  /// One file per server, so signing in to another one never mixes their tasks.
  private static func file(for server: URL) throws -> URL {
    let directory = Self.directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let name = [server.host() ?? "server", server.port.map(String.init)].compactMap { $0 }.joined(separator: "-")
    return directory.appending(path: "\(name).sqlite")
  }
}
