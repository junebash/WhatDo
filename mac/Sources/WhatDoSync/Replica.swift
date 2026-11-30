import WhatDoCore

/// Entries and the book they make, in replay order: `(at, id)`. An entry that sorts after everything applied so far is
/// applied on top; one that sorts earlier (written elsewhere while this copy was away) makes the book replay from the
/// start. So every copy that has the same entries has the same book, and the newest edit wins. Each device's `Store`
/// keeps one, and so does the server.
public struct Replica: Sendable {
  public private(set) var book = TaskBook()
  public private(set) var entries: [Entry] = []
  /// The latest `at` of any entry.
  public private(set) var latest: Int64 = 0
  private var known: Set<String> = []

  public init() {}

  public func contains(_ id: String) -> Bool { known.contains(id) }

  /// Adds the entries it doesn't have yet, and answers those and whether the book changed.
  @discardableResult
  public mutating func insert(_ new: [Entry]) -> (added: [Entry], changed: Bool) {
    var added: [Entry] = []
    var applied = false
    var replay = false
    for entry in new.sorted(by: <) where !known.contains(entry.id) {
      known.insert(entry.id)
      added.append(entry)
      latest = max(latest, entry.at)
      if let last = entries.last, entry < last {
        // The first entry that sorts after it.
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
