import Foundation
import WhatDoCore
import WhatDoSync

/// What this Mac has, each time it changes: the book its entries make, and how it's keeping up with the server.
public struct Snapshot: Hashable, Sendable {
  public enum Sync: Hashable, Sendable {
    /// Can't reach the server; changes are kept here and go up once it's back.
    case offline
    /// Connected, catching up with what other devices did.
    case syncing
    case upToDate
    /// The server no longer accepts this Mac's sign-in.
    case signedOut
  }

  public var book: TaskBook
  public var sync: Sync

  public init(book: TaskBook = TaskBook(), sync: Sync = .offline) {
    self.book = book
    self.sync = sync
  }
}

/// The sync socket, as the device uses it.
struct SyncSocket: Sendable {
  var send: @Sendable (String) -> Void
  /// The next text message; throws once the socket closes.
  var receive: @Sendable () async throws -> String
  var close: @Sendable () -> Void
}

extension SyncSocket {
  init(_ task: URLSessionWebSocketTask) {
    // The completion-handler send keeps messages in the order they're sent.
    send = { text in task.send(.string(text)) { _ in } }
    receive = {
      while true {
        if case .string(let text) = try await task.receive() { return text }
      }
    }
    close = { task.cancel(with: .normalClosure, reason: nil) }
  }
}

/// This Mac as one of the account's devices: WhatDoSync's store, its entries on a `Disk`, and the sync socket. It
/// feeds the store one input at a time and runs the commands each one returns, in order, as the web app's host does
/// (src/store/SwiftStore.ts). Changes made here apply and save at once, then go up whenever the server is reachable.
actor Device {
  private var store = Store()
  private let disk: Disk
  private let open: @Sendable () async throws -> SyncSocket
  private let now: @Sendable () -> Date
  private let retryAfter: Duration
  private var socket: SyncSocket?
  private var sync = Snapshot.Sync.offline
  private var watchers: [UUID: AsyncStream<Snapshot>.Continuation] = [:]
  private var running: Task<Void, Never>?

  init(
    disk: Disk, open: @escaping @Sendable () async throws -> SyncSocket,
    now: @escaping @Sendable () -> Date = { Date() }, retryAfter: Duration = .seconds(5)
  ) throws {
    self.disk = disk
    self.open = open
    self.now = now
    self.retryAfter = retryAfter
    let stored = try disk.load()
    _ = store.handle(.loaded(entries: stored.entries, pending: stored.pending, cursor: stored.cursor))
  }

  var snapshot: Snapshot { Snapshot(book: store.book, sync: sync) }

  /// The snapshot now, then each change.
  func updates() -> AsyncStream<Snapshot> {
    let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    watchers[id] = continuation
    continuation.yield(snapshot)
    continuation.onTermination = { _ in Task { await self.unwatch(id) } }
    return stream
  }

  /// Keeps connected to the server until `stop`, or until it no longer accepts the sign-in.
  func start() {
    guard running == nil else { return }
    running = Task { await connect() }
  }

  func stop() {
    running?.cancel()
    running = nil
    socket?.close()
    for watcher in watchers.values { watcher.finish() }
    watchers = [:]
  }

  /// Records a change made on this Mac. Like the server's tools, a change to a task this Mac doesn't have is refused.
  func write(_ event: TaskEvent) throws {
    for id in event.tasksNamed where !store.book.tasks.contains(where: { $0.id == id }) {
      throw WhatDoError.rejected("That task is gone. It may have been deleted on another device.")
    }
    let millis = Int64(now().timeIntervalSince1970 * 1000)
    try feed(.write(event, id: uuidV7(millis), now: millis))
  }

  private func connect() async {
    while !Task.isCancelled {
      do {
        let socket = try await open()
        guard !Task.isCancelled else { return socket.close() }
        self.socket = socket
        set(.syncing)
        try feed(.connected)
        while true {
          guard let message = Message(try await socket.receive()) else { continue }
          try feed(.received(message))
          if store.state == .syncing(caughtUp: true) { set(.upToDate) }
        }
      } catch WhatDoError.signedOut {
        set(.signedOut)
        return
      } catch {
        socket?.close()
        socket = nil
        _ = store.handle(.disconnected)
        set(.offline)
      }
      // An unreachable server never blocks anything: changes wait on disk until it's back.
      try? await Task.sleep(for: retryAfter)
    }
  }

  private func feed(_ input: Store.Input) throws {
    var changed = false
    for command in store.handle(input) {
      switch command {
      case .send(let message): socket?.send(message.text)
      case .bookChanged: changed = true
      default: try disk.run(command)
      }
    }
    if changed { publish() }
  }

  private func set(_ new: Snapshot.Sync) {
    guard sync != new else { return }
    sync = new
    publish()
  }

  private func publish() {
    for watcher in watchers.values { watcher.yield(snapshot) }
  }

  private func unwatch(_ id: UUID) { watchers[id] = nil }
}

extension TaskEvent {
  /// The tasks an event changes, which must exist for it to be recorded.
  fileprivate var tasksNamed: [Todo.ID] {
    switch self {
    case .taskRenamed(let id, _), .taskMoved(let id, _, _), .taskContextSet(let id, _), .taskProjectSet(let id, _),
      .taskNotesSet(let id, _), .taskSkipped(let id), .taskSkipUndone(let id), .taskRestarted(let id):
      [id]
    case .reordered(let id, let anchor, _):
      [id, anchor].compactMap { if case .task(let id) = $0 { id } else { nil } }
    default: []
    }
  }
}

/// A time-ordered id (UUIDv7), as the web app and the server give the entries they record.
func uuidV7(_ millis: Int64) -> String {
  var bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
  for i in 0..<6 { bytes[i] = UInt8(truncatingIfNeeded: millis >> (8 * (5 - i))) }
  bytes[6] = 0x70 | (bytes[6] & 0x0F)
  bytes[8] = 0x80 | (bytes[8] & 0x3F)
  let hex = bytes.map { String(format: "%02x", $0) }.joined()
  var parts: [Substring] = []
  var rest = Substring(hex)
  for length in [8, 4, 4, 4, 12] {
    parts.append(rest.prefix(length))
    rest = rest.dropFirst(length)
  }
  return parts.joined(separator: "-")
}
