import WhatDoWire

/// The sync protocol: JSON messages over one WebSocket (protocol 1, at /api/v1/sync and /api/v1/device-sync).
///
/// A client opens with `hello`, giving the highest sequence it has. The server answers with `events`: everything
/// after it, then each new event as it arrives, from any device. A client sends what it wrote as `push`; the server
/// numbers each new id, broadcasts it, and answers `ack` once it's stored. An id the server already has is acked and
/// not stored again, so pushing again after a reconnect is always safe.
public enum Message: Sendable, Hashable {
  case hello(after: Int64)
  case push([Entry])
  /// `through` is the highest sequence the server has sent so far, which the client resumes from.
  case events([Sequenced], through: Int64)
  case ack([String])

  public static let protocolVersion = 1

  public struct Sequenced: Sendable, Hashable {
    public var seq: Int64
    public var entry: Entry

    public init(seq: Int64, entry: Entry) {
      self.seq = seq
      self.entry = entry
    }
  }

  /// Nil when it isn't a message of this protocol, or any entry in it is malformed.
  public init?(_ text: String) {
    guard let json = JSON.parse(text), let type = json["type"]?.string else { return nil }
    switch type {
    case "hello":
      guard let after = json["after"]?.int64 else { return nil }
      self = .hello(after: after)
    case "push":
      guard let entries = json["events"]?.array else { return nil }
      var decoded: [Entry] = []
      for entry in entries {
        guard let entry = Entry(entry) else { return nil }
        decoded.append(entry)
      }
      self = .push(decoded)
    case "events":
      guard let events = json["events"]?.array, let through = json["through"]?.int64 else { return nil }
      var decoded: [Sequenced] = []
      for event in events {
        guard let seq = event["seq"]?.int64, let entry = Entry(event) else { return nil }
        decoded.append(Sequenced(seq: seq, entry: entry))
      }
      self = .events(decoded, through: through)
    case "ack":
      guard let ids = json["ids"]?.array else { return nil }
      var decoded: [String] = []
      for id in ids {
        guard let id = id.string else { return nil }
        decoded.append(id)
      }
      self = .ack(decoded)
    default:
      return nil
    }
  }

  public var text: String {
    var writer = JSONWriter()
    writer.beginObject()
    writer.key("type")
    switch self {
    case .hello(let after):
      writer.string("hello")
      writer.key("after")
      writer.int(after)
    case .push(let entries):
      writer.string("push")
      writer.key("events")
      writer.beginArray()
      for entry in entries { writer.entry(entry) }
      writer.endArray()
    case .events(let events, let through):
      writer.string("events")
      writer.key("events")
      writer.beginArray()
      for event in events {
        writer.beginObject()
        writer.key("seq")
        writer.int(event.seq)
        writer.key("id")
        writer.string(event.entry.id)
        writer.key("at")
        writer.int(event.entry.at)
        writer.key("event")
        writer.json(event.entry.body)
        writer.endObject()
      }
      writer.endArray()
      writer.key("through")
      writer.int(through)
    case .ack(let ids):
      writer.string("ack")
      writer.key("ids")
      writer.beginArray()
      for id in ids { writer.string(id) }
      writer.endArray()
    }
    writer.endObject()
    return String(decoding: writer.bytes, as: UTF8.self)
  }
}
