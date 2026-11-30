import WhatDoCore
import WhatDoWire

/// A device's copy of the account's events and the book they make, as an explicit state machine with no I/O. The host
/// (the web app's IndexedDB and WebSocket, the Mac's SQLite and URLSession) feeds it inputs and runs the commands each
/// one returns, in order. The server isn't a device: it owns the log (mac/Server).
///
/// Entries replay in `(at, id)` order. One that sorts after everything applied so far is applied on top; one that sorts
/// earlier (it was written elsewhere while this device was away) makes the book replay from the start, so every
/// device that has the same entries has the same book, and the newest edit wins.
public struct Store: Sendable {
  public enum State: Sendable, Hashable {
    /// Waiting for what the host has stored. Writes wait too, and are made once it has loaded, so each sorts after
    /// what was stored before it.
    case loading
    case offline
    /// `caughtUp` once the server has sent everything it had when the connection opened.
    case syncing(caughtUp: Bool)
  }

  public enum Input: Sendable {
    /// What the host stored: entries in any order, the ids not yet acked by the server, and the server's sequence.
    case loaded(entries: [Entry], pending: [String], cursor: Int64)
    /// A change made on this device. The host gives it a fresh id (a UUIDv7) and the clock's time.
    case write(TaskEvent, id: String, now: Int64)
    /// The socket opened.
    case connected
    case received(Message)
    case disconnected
  }

  public enum Command: Sendable, Hashable {
    /// Store these entries. `pending` when this device wrote them and the server hasn't acked them yet.
    case save([Entry], pending: Bool)
    /// The server has these: they're no longer pending.
    case acked([String])
    case saveCursor(Int64)
    case send(Message)
    /// `book` changed.
    case bookChanged
  }

  public private(set) var state = State.loading
  public private(set) var book = TaskBook()
  /// In replay order.
  public private(set) var entries: [Entry] = []
  /// Written here and not yet acked by the server.
  public private(set) var pending: Set<String> = []
  /// The highest sequence the server has sent.
  public private(set) var cursor: Int64 = 0
  private var known: Set<String> = []
  private var latest: Int64 = 0
  private var waitingWrites: [(event: TaskEvent, id: String, now: Int64)] = []

  public init() {}

  public mutating func handle(_ input: Input) -> [Command] {
    switch input {
    case let .loaded(stored, storedPending, storedCursor):
      guard state == .loading else { return [] }
      let changed = insert(stored).changed
      for id in storedPending where known.contains(id) { pending.insert(id) }
      cursor = max(cursor, storedCursor)
      state = .offline
      var commands: [Command] = changed ? [.bookChanged] : []
      for write in waitingWrites { commands += handle(.write(write.event, id: write.id, now: write.now)) }
      waitingWrites = []
      return commands

    case let .write(event, id, now):
      if state == .loading {
        waitingWrites.append((event, id, now))
        return []
      }
      // Later than everything this device has seen, so a change made here replays after what it was made on.
      let entry = Entry(id: id, at: max(now, latest + 1), event: event)
      let changed = insert([entry]).changed
      pending.insert(entry.id)
      var commands: [Command] = [.save([entry], pending: true)]
      if changed { commands.append(.bookChanged) }
      if case .syncing = state { commands.append(.send(.push([entry]))) }
      return commands

    case .connected:
      guard state != .loading else { return [] }
      state = .syncing(caughtUp: false)
      var commands: [Command] = [.send(.hello(after: cursor))]
      let unsent = entries.filter { pending.contains($0.id) }
      if !unsent.isEmpty { commands.append(.send(.push(unsent))) }
      return commands

    case .disconnected:
      if state != .loading { state = .offline }
      return []

    case .received(.events(let events, let through)):
      guard case .syncing = state else { return [] }
      var incoming: [Entry] = []
      var acked: [String] = []
      var highest = through
      for event in events {
        incoming.append(event.entry)
        highest = max(highest, event.seq)
        if pending.remove(event.entry.id) != nil { acked.append(event.entry.id) }
      }
      let (added, changed) = insert(incoming)
      state = .syncing(caughtUp: true)
      var commands: [Command] = []
      if !added.isEmpty { commands.append(.save(added, pending: false)) }
      if !acked.isEmpty { commands.append(.acked(acked)) }
      if highest > cursor {
        cursor = highest
        commands.append(.saveCursor(highest))
      }
      if changed { commands.append(.bookChanged) }
      return commands

    case .received(.ack(let ids)):
      let acked = ids.filter { pending.remove($0) != nil }
      return acked.isEmpty ? [] : [.acked(acked)]

    case .received(.hello), .received(.push):
      return []
    }
  }

  /// Adds the entries this device doesn't have yet, in replay order, and answers them and whether the book changed.
  private mutating func insert(_ new: [Entry]) -> (added: [Entry], changed: Bool) {
    var added: [Entry] = []
    var applied = false
    var replay = false
    for entry in new.sorted(by: <) where !known.contains(entry.id) {
      known.insert(entry.id)
      added.append(entry)
      latest = max(latest, entry.at)
      if let last = entries.last, entry < last {
        // Finds the first entry that sorts after it.
        var low = 0
        var high = entries.count
        while low < high {
          let mid = (low + high) / 2
          if entries[mid] < entry { low = mid + 1 } else { high = mid }
        }
        entries.insert(entry, at: low)
        if entry.event != nil { replay = true }
      } else {
        entries.append(entry)
        if !replay, let recorded = entry.recorded {
          book.apply(recorded)
          applied = true
        }
      }
    }
    if replay { book = TaskBook(replaying: entries.compactMap { $0.recorded }) }
    return (added, applied || replay)
  }
}
