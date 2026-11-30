import HummingbirdWebSocket
import WhatDoSync

/// One device's sync connection (Message describes the protocol). The first message must be `hello`; after it the
/// server sends what the device missed, then every new event, and stores and acks what the device pushes.
enum Sync {
  /// The backlog goes out in pieces, so a device that was away long doesn't get one enormous message.
  static let batch = 500

  static func serve(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter, log: Log) async throws {
    var messages = inbound.messages(maxSize: 16 << 20).makeAsyncIterator()
    guard case .text(let first)? = try await messages.next(), case .hello(let after)? = Message(first) else {
      try await outbound.close(.protocolError, reason: "Expected hello")
      return
    }
    let (backlog, through, live) = try await log.subscribe(after: after)
    var start = 0
    repeat {
      let piece = Array(backlog[start..<min(start + batch, backlog.count)])
      start += batch
      let last = start >= backlog.count ? max(through, piece.last?.seq ?? 0) : piece.last!.seq
      try await outbound.write(.text(Message.events(piece, through: last).text))
    } while start < backlog.count

    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        for await events in live {
          try await outbound.write(.text(Message.events(events, through: events.last!.seq).text))
        }
      }
      // The device closing the connection ends it.
      defer { group.cancelAll() }
      while let message = try await messages.next() {
        guard case .text(let text) = message, let parsed = Message(text) else {
          try await outbound.close(.protocolError, reason: "Not a message of protocol \(Message.protocolVersion)")
          return
        }
        guard case .push(let entries) = parsed else { continue }
        let ids = try await log.append(entries)
        try await outbound.write(.text(Message.ack(ids).text))
      }
    }
  }
}
