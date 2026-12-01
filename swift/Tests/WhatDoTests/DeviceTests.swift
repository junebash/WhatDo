import ConcurrencyExtras
import Foundation
import Testing
import WhatDoCore
import WhatDoSync

@testable import WhatDoClient

/// The device against a fake socket and a real SQLite file: what it saves, what it sends, and what it shows.
@Suite(.timeLimit(.minutes(1)))
struct DeviceTests {
  let path = FileManager.default.temporaryDirectory.appending(path: "device-\(UUID().uuidString).sqlite").path

  @Test func changesMadeOfflineSurviveARelaunchAndGoUpOnceConnected() async throws {
    let offline = try Device(disk: try Disk(path: path), open: { throw URLError(.notConnectedToInternet) })
    try await offline.write(.taskCreated(id: "t1", title: "Buy milk", placement: .inbox))
    #expect(await offline.snapshot.book.tasks.map(\.title) == ["Buy milk"])
    await offline.stop()

    let socket = FakeSocket()
    let device = try Device(disk: try Disk(path: path), open: { socket.socket })
    #expect(await device.snapshot.book.tasks.map(\.title) == ["Buy milk"])
    let updates = await device.updates()
    await device.start()
    let sent = try await socket.waitForSent(2)
    #expect(sent[0] == .hello(after: 0))
    guard case .push(let pushed) = sent[1] else { throw Failure("expected a push, got \(sent[1])") }
    #expect(pushed.map(\.id).count == 1)

    // The server stores it (seq 7) and sends what another device wrote since (seq 8).
    let other = Entry(id: "0000-other", at: pushed[0].at + 1, event: .taskRenamed(id: "t1", title: "Buy oat milk"))
    socket.receive(.events([.init(seq: 7, entry: pushed[0]), .init(seq: 8, entry: other)], through: 8))
    let synced = try await first(updates) { $0.sync == .upToDate && $0.book.tasks.first?.title == "Buy oat milk" }
    #expect(synced.book.tasks.count == 1)
    await device.stop()

    // Nothing is pending any more, and the next connection resumes after seq 8.
    let stored = try Disk(path: path).load()
    #expect(stored.pending.isEmpty)
    #expect(stored.cursor == 8)
    #expect(Set(stored.entries.map(\.id)) == [pushed[0].id, other.id])
  }

  @Test func stopsWhenTheServerNoLongerAcceptsTheSignIn() async throws {
    let device = try Device(disk: try Disk(path: path), open: { throw WhatDoError.signedOut })
    let updates = await device.updates()
    await device.start()
    _ = try await first(updates) { $0.sync == .signedOut }
  }

  @Test func refusesAChangeToATaskItDoesNotHave() async throws {
    let device = try Device(disk: try Disk(path: path), open: { throw URLError(.notConnectedToInternet) })
    await #expect(throws: WhatDoError.self) {
      try await device.write(.taskRenamed(id: "missing", title: "Nope"))
    }
    #expect(try Disk(path: path).load().entries.isEmpty)
  }
}

/// A socket whose server side the test plays.
final class FakeSocket: Sendable {
  private let sent = LockIsolated<[Message]>([])
  private let inbound = AsyncStream.makeStream(of: String.self)

  var socket: SyncSocket {
    let sent = sent
    let stream = inbound.stream
    return SyncSocket(
      send: { text in sent.withValue { $0.append(Message(text)!) } },
      receive: {
        for await text in stream { return text }
        throw URLError(.networkConnectionLost)
      },
      close: { [inbound] in inbound.continuation.finish() }
    )
  }

  func receive(_ message: Message) { inbound.continuation.yield(message.text) }

  func waitForSent(_ count: Int) async throws -> [Message] {
    for _ in 0..<500 {
      if sent.value.count >= count { return sent.value }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw Failure("sent only \(sent.value)")
  }
}

func first(_ updates: AsyncStream<Snapshot>, where matches: (Snapshot) -> Bool) async throws -> Snapshot {
  for await snapshot in updates where matches(snapshot) { return snapshot }
  throw Failure("the updates ended")
}

struct Failure: Error, CustomStringConvertible {
  var description: String
  init(_ description: String) { self.description = description }
}
