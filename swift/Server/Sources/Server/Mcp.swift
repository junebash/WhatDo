import Foundation
import HTTPTypes
import Hummingbird
import Synchronization
import WhatDoCore
import WhatDoSync
import WhatDoWire

/// The remote MCP endpoint at /mcp (streamable HTTP, JSON replies), behind OAuth. Ported from server/mcp.ts: the same
/// tools with the same answers, read from the server's own book and written straight into the log, so it's no longer a
/// device of its own.
struct Mcp: Sendable {
  let log: Log
  let timeZone: TimeZone
  let now: @Sendable () -> Int64
  private let sessions = Sessions()

  static let protocols = ["2025-11-25", "2025-06-18", "2025-03-26"]
  private static let tools = JSON.parse(toolsJSON)!

  init(log: Log, timeZone: TimeZone, now: @escaping @Sendable () -> Int64) {
    self.log = log
    self.timeZone = timeZone
    self.now = now
  }

  /// Sessions this process started. A restart forgets them, and clients start a new one on the 404.
  final class Sessions: Sendable {
    private let ids = Mutex<Set<String>>([])
    func start() -> String {
      let id = UUID().uuidString.lowercased()
      ids.withLock { _ = $0.insert(id) }
      return id
    }
    func has(_ id: String) -> Bool { ids.withLock { $0.contains(id) } }
  }

  func addRoutes<Context: RequestContext>(to router: Router<Context>, oauth: OAuth) {
    router.post("/mcp") { request, _ in
      guard try await oauth.authorized(request) else { return oauth.unauthorized(request) }
      return try await handle(request)
    }
    router.get("/mcp") { _, _ in Response(status: .methodNotAllowed) }
    router.delete("/mcp") { _, _ in Response(status: .methodNotAllowed) }
  }

  func handle(_ request: Request) async throws -> Response {
    guard let message = JSON.parse(try await bodyText(request)), let method = message["method"]?.string else {
      return json(.object([("jsonrpc", "2.0"), ("id", .null), ("error", rpcError(-32600, "Invalid request"))]), status: .badRequest)
    }
    let id = message["id"]
    let params = message["params"] ?? .object([])
    let session = request.headers[HTTPField.Name("Mcp-Session-Id")!]

    if method == "initialize" {
      let asked = params["protocolVersion"]?.string ?? ""
      let version = Self.protocols.contains(asked) ? asked : Self.protocols[0]
      var response = reply(
        id,
        .object([
          ("protocolVersion", .string(version)),
          ("capabilities", .object([("logging", .object([])), ("tools", .object([("listChanged", .bool(true))])), ("completions", .object([]))])),
          ("serverInfo", .object([("name", "whatdo"), ("version", "0.0.0")])),
        ]))
      response.headers[HTTPField.Name("Mcp-Session-Id")!] = sessions.start()
      response.headers[HTTPField.Name("Mcp-Protocol-Version")!] = version
      return response
    }
    if let session, !sessions.has(session) { return Response(status: .notFound) }
    // A notification gets no reply.
    guard let id else { return Response(status: .accepted) }

    switch method {
    case "ping": return reply(id, .object([]))
    case "tools/list": return reply(id, .object([("tools", Self.tools)]))
    case "tools/call":
      let name = params["name"]?.string ?? ""
      guard (Self.tools.array ?? []).contains(where: { $0["name"]?.string == name }) else {
        return failure(id, -32602, "Tool '\(name)' not found")
      }
      do {
        let result = try await call(name, params["arguments"] ?? .object([]))
        var content: [(String, JSON)] = []
        switch result {
        case .none: content = [("content", .array([]))]
        case .string(let text)?: content = [("content", .array([textContent(text)]))]
        case let value?:
          content = [("content", .array([textContent(value.text)])), ("structuredContent", value)]
        }
        return reply(id, .object(content + [("isError", .bool(false))]))
      } catch let error as ToolError {
        switch error {
        case .invalid(let reason): return failure(id, -32602, "Invalid parameters for tool '\(name)': \(reason)")
        case .failed(let body):
          return reply(id, .object([("content", .array([textContent(body.text)])), ("isError", .bool(true))]))
        }
      }
    default:
      return failure(id, -32601, "Method not found: \(method)")
    }
  }

  // MARK: Tools

  enum ToolError: Error {
    /// The arguments don't fit the tool's schema: a JSON-RPC error.
    case invalid(String)
    /// The tool refused, as `{"_tag":…}`: a result with `isError`.
    case failed(JSON)

    static func rejected(_ message: String) -> Self { .failed(.object([("_tag", "Rejected"), ("message", .string(message))])) }
    static func notFound(_ id: String) -> Self { .failed(.object([("_tag", "TaskNotFound"), ("id", .string(id))])) }
    static func invalidTitle(_ message: String) -> Self {
      .failed(.object([("_tag", "InvalidTitle"), ("message", .string(message))]))
    }
    static func invalidNotes(_ message: String) -> Self {
      .failed(.object([("_tag", "InvalidNotes"), ("message", .string(message))]))
    }
  }

  var today: LocalDate {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(now()) / 1000))
    return LocalDate(year: parts.year!, month: parts.month!, day: parts.day!)
  }

  private func write(_ event: TaskEvent) async throws { try await log.write(event, now: now()) }

  /// The events for these tasks need them to exist, as the old store checked.
  private func requireTasks(_ ids: String...) async throws {
    let book = await log.book
    for id in ids where !book.tasks.contains(where: { $0.id.rawValue == id }) { throw ToolError.notFound(id) }
  }

  /// Tasks may only join projects that exist and are open: a misremembered id would leave a task pointing at nothing.
  private func openProject(_ id: String) async throws -> Project.ID {
    guard let project = await log.book.projects.first(where: { $0.id.rawValue == id }), !project.closed else {
      throw ToolError.rejected("No open project has id \(id). list_tasks shows the open projects.")
    }
    return project.id
  }

  private func context(_ raw: String) throws -> String {
    guard let normalized = WhatDoCore.Context.normalize(raw) else {
      throw ToolError.rejected("\"\(raw)\" is not a context: use a short word such as \"errands\".")
    }
    return normalized
  }

  func call(_ name: String, _ args: JSON) async throws -> JSON? {
    let a = Arguments(args)
    switch name {
    case "list_tasks":
      let includeClosed = try a.bool("includeClosed") ?? false
      let placements = try a.strings("placements", allowed: ["Inbox", "Scheduled", "Backlog", "Waiting", "Done", "Canceled"])
      let from = try a.date("from"), to = try a.date("to")
      let project = try a.string("project")
      let wanted = try a.string("context").map(context)
      let search = try a.string("search")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let book = await log.book
      let tasks = book.tasks.filter { task in
        let placement = task.placement
        let day = placement.scheduledDay ?? placement.waitingDay ?? placement.doneDay
        return (placements.map { $0.contains(tag(placement)) } ?? (includeClosed || placement.isOpen))
          && ((from == nil && to == nil) || (day.map { d in (from.map { d >= $0 } ?? true) && (to.map { d <= $0 } ?? true) } ?? false))
          && (wanted == nil || task.context == wanted)
          && (project == nil || task.project?.rawValue == project)
          && (search?.isEmpty ?? true || task.title.lowercased().contains(search!)
            || task.notes?.lowercased().contains(search!) == true)
      }
      var writer = JSONWriter()
      writer.beginObject()
      writer.key("today")
      writer.date(today)
      writer.key("tasks")
      writer.beginArray()
      for task in tasks { writer.task(task) }
      writer.endArray()
      writer.key("projects")
      writer.beginArray()
      for p in book.projects where includeClosed || !p.closed { writer.project(p) }
      writer.endArray()
      writer.endObject()
      return JSON.parse(String(decoding: writer.bytes, as: UTF8.self))

    case "add_task":
      let title = try a.required(a.string("title"), "title")
      let placement = try a.placement("placement")
      let ctx = try a.string("context").map(context)
      let notes = try a.string("notes")
      var project: Project.ID?
      if let id = try a.string("project") { project = try await openProject(id) }
      let id = UUID().uuidString.lowercased()
      try await write(
        .taskCreated(
          id: .init(rawValue: id), title: try parseTitle(title), placement: placement ?? (project == nil ? .inbox : .backlog),
          context: ctx, project: project, notes: try parseNotes(notes)))
      return .string(id)

    case "rename_task":
      let id = try a.required(a.string("id"), "id"), title = try a.required(a.string("title"), "title")
      let parsed = try parseTitle(title)
      try await requireTasks(id)
      try await write(.taskRenamed(id: .init(rawValue: id), title: parsed))
      return nil

    case "move_task":
      let id = try a.required(a.string("id"), "id"), to = try a.required(a.placement("to"), "to")
      try await requireTasks(id)
      try await write(.taskMoved(id: .init(rawValue: id), to: to))
      return nil

    case "reorder_task":
      let id = try a.required(a.string("id"), "id"), anchor = try a.required(a.string("anchor"), "anchor")
      let side = try a.required(a.strings1("side", allowed: ["before", "after"]), "side")
      guard id != anchor else {
        throw ToolError.rejected("A task can't be put next to itself: pick another task as the anchor.")
      }
      try await requireTasks(id, anchor)
      try await write(.reordered(.task(.init(rawValue: id)), anchor: .task(.init(rawValue: anchor)), side: side == "after" ? .after : .before))
      return nil

    case "set_task_context":
      let id = try a.required(a.string("id"), "id")
      let raw = try a.nullable("context")
      let ctx = try raw.map(context)
      try await requireTasks(id)
      try await write(.taskContextSet(id: .init(rawValue: id), context: ctx))
      return nil

    case "set_task_project":
      let id = try a.required(a.string("id"), "id")
      let raw = try a.nullable("project")
      var project: Project.ID?
      if let raw { project = try await openProject(raw) }
      try await requireTasks(id)
      try await write(.taskProjectSet(id: .init(rawValue: id), project: project))
      return nil

    case "set_task_notes":
      let id = try a.required(a.string("id"), "id")
      let notes = try parseNotes(try a.nullable("notes"))
      try await requireTasks(id)
      try await write(.taskNotesSet(id: .init(rawValue: id), notes: notes))
      return nil

    case "create_project":
      let name = try parseTitle(try a.required(a.string("name"), "name"))
      let id = UUID().uuidString.lowercased()
      try await write(.projectCreated(id: .init(rawValue: id), name: name))
      return .string(id)

    case "close_project":
      let id = try a.required(a.string("id"), "id")
      guard await log.book.projects.contains(where: { $0.id.rawValue == id }) else {
        throw ToolError.rejected("No project has id \(id).")
      }
      try await write(.projectClosed(id: .init(rawValue: id)))
      return nil

    case "list_routines":
      let search = try a.string("search")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let includeArchived = try a.bool("includeArchived") ?? false
      let today = today
      let routines = await log.book.routines.filter {
        (includeArchived || !$0.archived) && (search?.isEmpty ?? true || $0.name.lowercased().contains(search!))
      }
      var writer = JSONWriter()
      writer.beginObject()
      writer.key("today")
      writer.date(today)
      writer.key("routines")
      writer.beginArray()
      for routine in routines {
        writer.beginObject()
        writer.key("id")
        writer.string(routine.id.rawValue)
        writer.key("name")
        writer.string(routine.name)
        if let rhythm = routine.rhythm {
          writer.key("rhythm")
          writer.rhythm(rhythm)
        }
        if let last = routine.days.first(where: { $0 <= today }) {
          writer.key("lastDone")
          writer.date(last)
        }
        writer.key("days")
        writer.beginArray()
        for day in routine.days { writer.date(day) }
        writer.endArray()
        writer.key("status")
        writer.status(routine.status(today: today))
        if let putOff = routine.putOff {
          writer.key("putOff")
          writer.putOff(putOff)
        }
        writer.plans(routine)
        if routine.archived {
          writer.key("archived")
          writer.bool(true)
        }
        writer.endObject()
      }
      writer.endArray()
      writer.endObject()
      return JSON.parse(String(decoding: writer.bytes, as: UTF8.self))

    case "log_routine":
      let named = try a.required(a.string("routine"), "routine")
      let date = try a.date("date"), undone = try a.bool("undone") ?? false, create = try a.bool("create") ?? false
      let today = today
      let day = date ?? today
      guard day <= today else { throw ToolError.rejected("\(day) is after today (\(today)): log a day that has come.") }
      let routines = await log.book.routines.filter { !$0.archived }
      let key = named.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if let found = routines.first(where: { $0.id.rawValue == named }) ?? routines.first(where: { $0.name.lowercased() == key }) {
        try await write(.routineLogged(id: found.id, date: day, undone: undone))
        return .string(found.id.rawValue)
      }
      guard create, !undone else {
        let names = routines.isEmpty ? "none yet" : routines.map { "\"\($0.name)\"" }.joined(separator: ", ")
        throw ToolError.rejected(
          "No routine is called \"\(named)\". Routines: \(names). Pass create: true to start tracking it as a new one.")
      }
      let id = Routine.ID(rawValue: UUID().uuidString.lowercased())
      try await write(.routineCreated(id: id, name: try parseTitle(named)))
      try await write(.routineLogged(id: id, date: day))
      return .string(id.rawValue)

    case "make_next_action":
      let id = try a.required(a.string("id"), "id")
      let book = await log.book
      guard let task = book.tasks.first(where: { $0.id.rawValue == id }) else { throw ToolError.notFound(id) }
      guard task.placement.isOpen else {
        throw ToolError.rejected("Only an open task can be a next action. Reopen it with move_task first.")
      }
      guard let steps = book.openProjects.first(where: { $0.project.id == task.project })?.steps else {
        throw ToolError.rejected("The task isn't in an open project. Use set_task_project first.")
      }
      if let first = steps.first, first.id != task.id {
        try await write(.reordered(.task(task.id), anchor: .task(first.id), side: .before))
      }
      return nil

    default:
      throw ToolError.invalid("unknown tool")
    }
  }
}

// MARK: Validation, as src/core/Task.ts's Title and Notes

private func parseTitle(_ raw: String) throws -> String {
  let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  if title.isEmpty { throw Mcp.ToolError.invalidTitle("Expected a value with a length of at least 1") }
  if title.utf16.count > 500 { throw Mcp.ToolError.invalidTitle("Expected a value with a length of at most 500") }
  return title
}

/// Blank notes are no notes.
private func parseNotes(_ raw: String?) throws -> String? {
  guard let notes = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty else { return nil }
  if notes.utf16.count > 5000 { throw Mcp.ToolError.invalidNotes("Expected a value with a length of at most 5000") }
  return notes
}

private func tag(_ placement: Placement) -> String {
  switch placement {
  case .inbox: "Inbox"
  case .scheduled: "Scheduled"
  case .backlog: "Backlog"
  case .waiting: "Waiting"
  case .done: "Done"
  case .canceled: "Canceled"
  }
}

/// A tool's arguments, read against its schema. A missing key and `null` both mean \"not given\" for optional ones.
private struct Arguments {
  let json: JSON
  init(_ json: JSON) { self.json = json }

  private func value(_ key: String) -> JSON? {
    if case .null? = json[key] { return nil }
    return json[key]
  }

  func required<T>(_ value: T?, _ key: String) throws -> T {
    guard let value else { throw Mcp.ToolError.invalid("Missing key\n  at [\"\(key)\"]") }
    return value
  }

  func string(_ key: String) throws -> String? {
    guard let v = value(key) else { return nil }
    guard let s = v.string else { throw Mcp.ToolError.invalid("Expected string\n  at [\"\(key)\"]") }
    return s
  }

  /// A key that must be given, as a string or `null`.
  func nullable(_ key: String) throws -> String? {
    guard let v = json[key] else { throw Mcp.ToolError.invalid("Missing key\n  at [\"\(key)\"]") }
    if case .null = v { return nil }
    guard let s = v.string else { throw Mcp.ToolError.invalid("Expected string | null\n  at [\"\(key)\"]") }
    return s
  }

  func bool(_ key: String) throws -> Bool? {
    guard let v = value(key) else { return nil }
    guard let b = v.bool else { throw Mcp.ToolError.invalid("Expected boolean\n  at [\"\(key)\"]") }
    return b
  }

  func date(_ key: String) throws -> LocalDate? {
    guard let s = try string(key) else { return nil }
    guard let d = LocalDate(s) else { throw Mcp.ToolError.invalid("Expected a YYYY-MM-DD date\n  at [\"\(key)\"]") }
    return d
  }

  func strings1(_ key: String, allowed: [String]) throws -> String? {
    guard let s = try string(key) else { return nil }
    guard allowed.contains(s) else {
      throw Mcp.ToolError.invalid("Expected \(allowed.map { "\"\($0)\"" }.joined(separator: " | "))\n  at [\"\(key)\"]")
    }
    return s
  }

  func strings(_ key: String, allowed: [String]) throws -> [String]? {
    guard let v = value(key) else { return nil }
    guard let items = v.array, items.allSatisfy({ $0.string.map(allowed.contains) == true }) else {
      throw Mcp.ToolError.invalid("Expected an array of \(allowed.joined(separator: " | "))\n  at [\"\(key)\"]")
    }
    return items.compactMap(\.string)
  }

  func placement(_ key: String) throws -> Placement? {
    guard let v = value(key) else { return nil }
    guard let p = decodePlacement(v) else {
      throw Mcp.ToolError.invalid("Expected a placement\n  at [\"\(key)\"]")
    }
    return p
  }
}

private func textContent(_ text: String) -> JSON { .object([("type", "text"), ("text", .string(text))]) }

private func rpcError(_ code: Int64, _ message: String) -> JSON {
  .object([("code", .int(code)), ("message", .string(message))])
}

private func reply(_ id: JSON?, _ result: JSON) -> Response {
  rpc(.object([("jsonrpc", "2.0"), ("id", id ?? .null), ("result", result)]))
}

private func failure(_ id: JSON?, _ code: Int64, _ message: String) -> Response {
  rpc(.object([("jsonrpc", "2.0"), ("id", id ?? .null), ("error", rpcError(code, message))]))
}

private func rpc(_ body: JSON) -> Response { text(body.text, contentType: "application/json") }
