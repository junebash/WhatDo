import Foundation
import GRDB
import Server
import Testing
import WhatDoCore
import WhatDoSync

struct LogTests {
  @Test func numbersNewEventsAndKeepsThemAcrossRestarts() async throws {
    let path = FileManager.default.temporaryDirectory.appending(path: "log-\(UUID()).db").path()
    let created = Entry(id: "a", at: 100, event: .taskCreated(id: "t", title: "A", placement: .inbox))
    let renamed = Entry(id: "b", at: 50, event: .taskRenamed(id: "t", title: "B"))
    do {
      let log = try Log(database: DatabaseQueue(path: path))
      let (_, through, live) = try await log.subscribe(after: 0)
      #expect(through == 0)
      #expect(try await log.append([created, created, renamed]) == ["a", "a", "b"])
      // Already stored: acked, not stored again or broadcast.
      #expect(try await log.append([created]) == ["a"])
      var iterator = live.makeAsyncIterator()
      let sent = await iterator.next()
      #expect(sent?.map(\.seq) == [1, 2])
      // The rename is stamped before the creation, so it replays first and finds nothing.
      #expect(await log.book.tasks.map(\.title) == ["A"])
    }
    let reopened = try Log(database: DatabaseQueue(path: path))
    let (backlog, through, _) = try await reopened.subscribe(after: 1)
    #expect(backlog.map(\.entry.id) == ["b"])
    #expect(through == 2)
    #expect(await reopened.count == 2)
  }
}
