import WhatDoCore
import WhatDoWire

/// One event as it's stored and synced: `{"id":…,"at":…,"event":{"_tag":…,"payload":…}}`. The id is written once, by
/// the device that recorded the event, and is how every copy of it is recognized.
public struct Entry: Sendable, Hashable, Comparable {
  public var id: String
  /// Milliseconds since 1970, which becomes the `createdAt` of what the event creates. Entries replay in `(at, id)`
  /// order, so the newest edit wins on every device.
  public var at: Int64
  /// The event as JSON text, kept as written so an event this build doesn't know is passed on unchanged.
  public var body: String
  /// Nil for an event this build doesn't know, which is kept but not applied.
  public var event: TaskEvent?

  public init(id: String, at: Int64, event: TaskEvent) {
    var writer = JSONWriter()
    writer.event(event)
    self.init(id: id, at: at, body: String(decoding: writer.bytes, as: UTF8.self), event: event)
  }

  init(id: String, at: Int64, body: String, event: TaskEvent?) {
    self.id = id
    self.at = at
    self.body = body
    self.event = event
  }

  /// An entry as it was stored, its event as JSON text. Nil when it's malformed, as for `init?(_ json:)`.
  public init?(id: String, at: Int64, body: String) {
    guard let json = JSON.parse(body) else { return nil }
    self.init(.object([("id", .string(id)), ("at", .int(at)), ("event", json)]))
  }

  /// Reads an entry, or nil when it's malformed: no id or time, or a known event that doesn't decode.
  public init?(_ json: JSON) {
    guard let id = json["id"]?.string, !id.isEmpty, let at = json["at"]?.int64, let body = json["event"],
      let tag = body["_tag"]?.string
    else { return nil }
    let event = decodeEvent(body)
    if event == nil && isKnownEventTag(tag) { return nil }
    self.init(id: id, at: at, body: body.text, event: event)
  }

  public static func < (lhs: Entry, rhs: Entry) -> Bool {
    lhs.at != rhs.at ? lhs.at < rhs.at : lhs.id < rhs.id
  }

  public var recorded: Recorded? { event.map { Recorded($0, at: at) } }
}

extension JSONWriter {
  public mutating func entry(_ entry: Entry) {
    beginObject()
    key("id")
    string(entry.id)
    key("at")
    int(entry.at)
    key("event")
    json(entry.body)
    endObject()
  }
}
