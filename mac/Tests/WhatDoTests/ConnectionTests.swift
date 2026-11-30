import ConcurrencyExtras
import CustomDump
import Foundation
import Testing
import WhatDoCore

@testable import WhatDoClient

struct ServerShapeTests {
  @Test func decodesListTasksAsTheServerSendsIt() throws {
    // structuredContent from list_tasks on a local server: unset fields are left out, the inbox is its own tag.
    let json = #"""
      {"today":"2026-11-28","tasks":[
        {"id":"8ac8","title":"Call the dentist","placement":{"_tag":"Inbox"},"notes":"555-0100","createdAt":1795922274111,"deferrals":0,"skips":0},
        {"id":"b34f","title":"Water plants","placement":{"_tag":"Waiting","date":"2026-12-03"},"context":"home","createdAt":1795922274128,"deferrals":2,"skips":1,"firstPlanned":"2026-11-20"}
      ],"projects":[{"id":"p1","name":"Taxes","closed":false}]}
      """#
    struct TaskList: Decodable {
      var today: LocalDate
      var tasks: [Todo]
      var projects: [Project]
    }
    let list = try JSONDecoder().decode(TaskList.self, from: Data(json.utf8))
    #expect(list.today == LocalDate(year: 2026, month: 11, day: 28))
    expectNoDifference(
      list.tasks,
      [
        Todo(id: "8ac8", title: "Call the dentist", placement: .inbox, notes: "555-0100", createdAt: 1_795_922_274_111),
        Todo(
          id: "b34f", title: "Water plants", placement: .waiting(LocalDate(year: 2026, month: 12, day: 3)),
          context: "home", createdAt: 1_795_922_274_128, deferrals: 2, skips: 1, firstPlanned: LocalDate(year: 2026, month: 11, day: 20)),
      ])
    expectNoDifference(list.projects, [Project(id: "p1", name: "Taxes")])
  }

  @Test func decodesListHabitsAsTheServerSendsIt() throws {
    // From server/mcp.ts: a habit with no rhythm leaves it out, and extra fields (lastDone, status) are ignored,
    // since the core works out the status itself.
    let json = #"""
      {"today":"2026-11-28","habits":[
        {"id":"h1","name":"Run","rhythm":{"min":7,"max":7,"times":3},"lastDone":"2026-11-27","days":["2026-11-27","2026-11-24"],"status":{"_tag":"Ready","dueBy":"2026-11-30"}},
        {"id":"h2","name":"Water plants","days":[],"status":{"_tag":"Whenever"}},
        {"id":"h3","name":"Floss","rhythm":{"min":1},"days":["2026-11-20"],"status":{"_tag":"Late","days":7},"putOff":{"until":"2026-11-21","on":"2026-11-20"}}
      ]}
      """#
    struct HabitList: Decodable {
      var habits: [Habit]
    }
    let day = { LocalDate(year: 2026, month: 11, day: $0) }
    expectNoDifference(
      try JSONDecoder().decode(HabitList.self, from: Data(json.utf8)).habits,
      [
        Habit(id: "h1", name: "Run", rhythm: .init(min: 7, max: 7, times: 3), days: [day(27), day(24)]),
        Habit(id: "h2", name: "Water plants"),
        Habit(
          id: "h3", name: "Floss", rhythm: .init(min: 1), days: [day(20)], putOff: .init(until: day(21), on: day(20))),
      ])
  }

  @Test func encodesPlacementsAsMoveTaskTakesThem() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let waiting = try encoder.encode(Placement.waiting(LocalDate(year: 2026, month: 2, day: 1)))
    #expect(String(decoding: waiting, as: UTF8.self) == #"{"_tag":"Waiting","date":"2026-02-01"}"#)
    #expect(String(decoding: try encoder.encode(Placement.inbox), as: UTF8.self) == #"{"_tag":"Inbox"}"#)
  }
}

/// Against a fake server that behaves like server/oauth.ts: refresh tokens rotate, and redeeming one twice ends the
/// sign-in.
@Suite(.serialized)
struct ConnectionTests {
  @Test func refreshesOnceWhenManyCallsFindTheTokenExpired() async throws {
    let server = FakeServer()
    let saved = LockIsolated<Session?>(nil)
    let connection = server.connection(saved: saved)

    try await withThrowingTaskGroup(of: String.self) { group in
      for i in 0..<5 { group.addTask { try await connection.perform("rename_task", ["id": .string("t\(i)")]) } }
      for try await text in group { #expect(text == "ok") }
    }
    #expect(server.state.value.refreshes == 1)
    #expect(server.state.value.replayed == false)
    #expect(saved.value?.refreshToken == "r2")
  }

  @Test func signsOutWhenTheServerEndsTheGrant() async throws {
    let server = FakeServer()
    server.state.withValue { $0.grantEnded = true }
    let saved = LockIsolated<Session?>(nil)
    saved.setValue(.stale)
    let connection = server.connection(saved: saved)

    await #expect(throws: WhatDoError.signedOut) {
      try await connection.perform("rename_task", [:])
    }
    #expect(saved.value == nil)
  }
}

extension Session {
  /// Its access token works for starting an MCP session but has expired by the first tool call.
  static let stale = Session(
    server: URL(string: "https://whatdo.test")!, tokenEndpoint: URL(string: "https://whatdo.test/token")!,
    revocationEndpoint: nil, clientID: "client", accessToken: "a1", refreshToken: "r1",
    expiresAt: Date().addingTimeInterval(3600))
}

final class FakeServer: Sendable {
  struct State {
    var refreshes = 0
    var replayed = false
    var grantEnded = false
    var validRefresh = "r1"
  }

  let state = LockIsolated(State())

  func connection(saved: LockIsolated<Session?>) -> Connection {
    Stub.server.setValue(self)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    return Connection(
      http: URLSession(configuration: configuration),
      storage: .init(load: { saved.value ?? .stale }, save: { saved.setValue($0) }))
  }

  func respond(to request: URLRequest, body: Data) -> (Int, [String: String], Data) {
    if request.url?.path() == "/token" {
      let form = URLComponents(string: "?\(String(decoding: body, as: UTF8.self))")?.queryItems ?? []
      let token = form.first { $0.name == "refresh_token" }?.value
      return state.withValue { state in
        guard !state.grantEnded, token == state.validRefresh else {
          state.replayed = !state.grantEnded
          return (400, [:], Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        state.refreshes += 1
        state.validRefresh = "r\(state.refreshes + 1)"
        let tokens = #"{"access_token":"a2","refresh_token":"\#(state.validRefresh)","expires_in":3600}"#
        return (200, [:], Data(tokens.utf8))
      }
    }
    let message = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
    let method = message["method"] as! String
    let token = request.value(forHTTPHeaderField: "Authorization")
    let starting = method == "initialize" || method.hasPrefix("notifications/")
    guard token == "Bearer a2" || (starting && token == "Bearer a1") else { return (401, [:], Data()) }
    switch method {
    case "initialize":
      return (200, ["mcp-session-id": "s1", "Content-Type": "application/json"], Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8))
    case "tools/call":
      let id = message["id"] as! Int
      let reply = #"{"jsonrpc":"2.0","id":\#(id),"result":{"content":[{"type":"text","text":"ok"}],"isError":false}}"#
      return (200, ["Content-Type": "application/json"], Data(reply.utf8))
    default:
      return (202, [:], Data())
    }
  }
}

final class Stub: URLProtocol, @unchecked Sendable {
  static let server = LockIsolated<FakeServer?>(nil)

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    // URLSession hands protocols the body as a stream.
    var body = Data()
    if let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        body.append(buffer, count: count)
      }
      stream.close()
    }
    let (status, headers, data) = Self.server.value!.respond(to: request, body: request.httpBody ?? body)
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }
}
