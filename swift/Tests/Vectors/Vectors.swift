import WhatDoCore

/// Checks WhatDoCore against one of the shared test vectors in /vectors (format in vectors/README.md): decodes its
/// inputs, runs them through the core, renders the answers in the vector's JSON shape and compares.
public enum Vectors {
  /// Every difference between what the vector expects and what WhatDoCore answers, empty when they agree.
  public static func check(_ bytes: [UInt8]) -> [String] {
    guard let file = JSONValue.parse(bytes) else { return ["not JSON"] }
    if file["events"] != nil { return checkBook(file) }
    if file["addDays"] != nil { return checkLocalDate(file) }
    if file["normalize"] != nil { return checkContext(file) }
    return ["not a known kind of vector"]
  }

  // MARK: Book

  static func checkBook(_ file: JSONValue) -> [String] {
    var history: [Recorded] = []
    for (i, entry) in (file["events"]?.array ?? []).enumerated() {
      guard let at = entry["at"]?.number, let event = entry["event"].flatMap(decodeEvent) else {
        return ["events[\(i)]: can't decode \(entry.rendered)"]
      }
      history.append(Recorded(event, at: Int64(at)))
    }
    let book = TaskBook(replaying: history)
    var differences = (file["book"] ?? .null).differences(render(book), at: "book")
    for (i, expected) in (file["views"]?.array ?? []).enumerated() {
      guard let today = expected["today"]?.string.flatMap(LocalDate.init),
        let since = expected["since"]?.string.flatMap(LocalDate.init)
      else { return differences + ["views[\(i)]: no today or since"] }
      differences += expected.differences(views(book, today: today, since: since), at: "views[\(i)]")
    }
    return differences
  }

  static func decodeEvent(_ json: JSONValue) -> TaskEvent? {
    guard let tag = json["_tag"]?.string, let payload = json["payload"], let id = payload["id"]?.string else {
      return nil
    }
    let string = { (key: String) in payload[key]?.string }
    let date = { (key: String) in payload[key]?.string.flatMap(LocalDate.init) }
    switch tag {
    case "TaskCreated":
      guard let title = string("title"), let placement = payload["placement"].flatMap(decodePlacement) else {
        return nil
      }
      return .taskCreated(
        id: .init(rawValue: id), title: title, placement: placement, context: string("context"),
        project: string("project").map { .init(rawValue: $0) }, notes: string("notes"))
    case "TaskRenamed":
      return string("title").map { .taskRenamed(id: .init(rawValue: id), title: $0) }
    case "TaskMoved":
      guard let to = payload["to"].flatMap(decodePlacement) else { return nil }
      var restore: TaskEvent.Restore?
      if let json = payload["restore"] {
        guard let deferrals = json["deferrals"]?.int else { return nil }
        restore = .init(deferrals: deferrals, firstPlanned: json["firstPlanned"]?.string.flatMap(LocalDate.init))
      }
      return .taskMoved(id: .init(rawValue: id), to: to, restore: restore)
    case "TaskReordered":
      guard let anchor = string("anchor"), let side = string("side"), side == "before" || side == "after" else {
        return nil
      }
      let item = { (id: String, dayKey: String) -> DayItem.ID in
        date(dayKey).map { .routine(.init(rawValue: id), on: $0) } ?? .task(.init(rawValue: id))
      }
      return .reordered(item(id, "date"), anchor: item(anchor, "anchorDate"), side: side == "after" ? .after : .before)
    case "TaskContextSet": return .taskContextSet(id: .init(rawValue: id), context: string("context"))
    case "TaskProjectSet":
      return .taskProjectSet(id: .init(rawValue: id), project: string("project").map { .init(rawValue: $0) })
    case "TaskNotesSet": return .taskNotesSet(id: .init(rawValue: id), notes: string("notes"))
    case "TaskSkipped": return .taskSkipped(id: .init(rawValue: id))
    case "TaskSkipUndone": return .taskSkipUndone(id: .init(rawValue: id))
    case "TaskRestarted": return .taskRestarted(id: .init(rawValue: id))
    case "ProjectCreated": return string("name").map { .projectCreated(id: .init(rawValue: id), name: $0) }
    case "ProjectClosed": return .projectClosed(id: .init(rawValue: id))
    case "HabitCreated":
      guard let name = string("name") else { return nil }
      return .routineCreated(id: .init(rawValue: id), name: name, rhythm: payload["rhythm"].flatMap(decodeRhythm))
    case "HabitRenamed": return string("name").map { .routineRenamed(id: .init(rawValue: id), name: $0) }
    case "HabitRhythmSet":
      return .routineRhythmSet(id: .init(rawValue: id), rhythm: payload["rhythm"].flatMap(decodeRhythm))
    case "HabitLogged":
      return date("date").map {
        .routineLogged(id: .init(rawValue: id), date: $0, undone: payload["undone"]?.bool ?? false)
      }
    case "HabitPutOff":
      var putOff: Routine.PutOff?
      if let json = payload["putOff"] {
        guard let until = json["until"]?.string.flatMap(LocalDate.init),
          let on = json["on"]?.string.flatMap(LocalDate.init)
        else { return nil }
        putOff = .init(until: until, on: on)
      }
      return .routinePutOff(id: .init(rawValue: id), putOff: putOff)
    case "HabitArchived":
      return payload["archived"]?.bool.map { .routineArchived(id: .init(rawValue: id), archived: $0) }
    case "HabitPlanned":
      if payload["date"] != nil, date("date") == nil { return nil }
      return .routinePlannedOnly(id: .init(rawValue: id), date: date("date"))
    case "HabitDayPlanned":
      guard let day = date("date"), let planned = payload["planned"]?.bool else { return nil }
      return .routineDayPlanned(id: .init(rawValue: id), date: day, planned: planned)
    case "HabitDayNotesSet":
      return date("date").map { .routineDayNotesSet(id: .init(rawValue: id), date: $0, notes: string("notes")) }
    default:
      return nil
    }
  }

  static func decodePlacement(_ json: JSONValue) -> Placement? {
    let date = json["date"]?.string.flatMap(LocalDate.init)
    switch json["_tag"]?.string {
    case "Inbox": return .inbox
    case "Backlog": return .backlog
    case "Canceled": return .canceled
    case "Scheduled": return date.map { .scheduled($0) }
    case "Waiting": return date.map { .waiting($0) }
    case "Done": return date.map { .done($0) }
    default: return nil
    }
  }

  static func decodeRhythm(_ json: JSONValue) -> Routine.Rhythm? {
    json["min"]?.int.map { Routine.Rhythm(min: $0, max: json["max"]?.int, times: json["times"]?.int) }
  }

  // MARK: Rendering, in the shapes vectors/README.md describes

  /// An object without the fields that are nil, as JSON.stringify leaves out undefined ones.
  static func object(_ fields: [(String, JSONValue?)]) -> JSONValue {
    var object: [String: JSONValue] = [:]
    for (key, value) in fields { if let value { object[key] = value } }
    return .object(object)
  }

  static func string(_ value: String?) -> JSONValue? { value.map { .string($0) } }
  static func day(_ value: LocalDate?) -> JSONValue? { value.map { .string($0.description) } }
  static func int(_ value: Int?) -> JSONValue? { value.map { .number(Double($0)) } }
  static func ids<T: Identifiable>(_ items: [T]) -> JSONValue where T.ID: CustomStringConvertible {
    .array(items.map { .string($0.id.description) })
  }

  static func render(_ placement: Placement) -> JSONValue {
    switch placement {
    case .inbox: object([("_tag", .string("Inbox"))])
    case .backlog: object([("_tag", .string("Backlog"))])
    case .canceled: object([("_tag", .string("Canceled"))])
    case .scheduled(let date): object([("_tag", .string("Scheduled")), ("date", day(date))])
    case .waiting(let date): object([("_tag", .string("Waiting")), ("date", day(date))])
    case .done(let date): object([("_tag", .string("Done")), ("date", day(date))])
    }
  }

  static func render(_ status: Routine.Status) -> JSONValue {
    switch status {
    case .whenever: object([("_tag", .string("Whenever"))])
    case .resting(let until): object([("_tag", .string("Resting")), ("until", day(until))])
    case .putOff(let until): object([("_tag", .string("PutOff")), ("until", day(until))])
    case .ready(let dueBy): object([("_tag", .string("Ready")), ("dueBy", day(dueBy))])
    case .due: object([("_tag", .string("Due"))])
    case .late(let days): object([("_tag", .string("Late")), ("days", int(days))])
    }
  }

  static func render(_ book: TaskBook) -> JSONValue {
    object([
      (
        "tasks",
        .array(
          book.tasks.map { task in
            object([
              ("id", string(task.id.rawValue)), ("title", string(task.title)), ("placement", render(task.placement)),
              ("context", string(task.context)), ("project", string(task.project?.rawValue)),
              ("notes", string(task.notes)), ("createdAt", .number(Double(task.createdAt))),
              ("deferrals", int(task.deferrals)), ("skips", int(task.skips)), ("firstPlanned", day(task.firstPlanned)),
            ])
          })
      ),
      (
        "projects",
        .array(
          book.projects.map {
            object([("id", string($0.id.rawValue)), ("name", string($0.name)), ("closed", .bool($0.closed))])
          })
      ),
      (
        "routines",
        .array(
          book.routines.map { routine in
            object([
              ("id", string(routine.id.rawValue)), ("name", string(routine.name)),
              (
                "rhythm",
                routine.rhythm.map {
                  object([("min", int($0.min)), ("max", int($0.max)), ("times", int($0.times))])
                }
              ),
              ("days", .array(routine.days.map { .string($0.description) })),
              ("putOff", routine.putOff.map { object([("until", day($0.until)), ("on", day($0.on))]) }),
              ("archived", .bool(routine.archived)),
              ("plannedDays", routine.plannedDays.isEmpty ? nil : .array(routine.plannedDays.map { .string($0.description) })),
              (
                "notes",
                routine.notes.isEmpty
                  ? nil
                  : .array(
                    routine.notes.sorted { $0.key < $1.key }.map { object([("date", day($0.key)), ("notes", string($0.value))]) })
              ),
              ("createdAt", .number(Double(routine.createdAt))),
            ])
          })
      ),
    ])
  }

  static func views(_ book: TaskBook, today: LocalDate, since: LocalDate) -> JSONValue {
    let routines = book.activeRoutines
    let items = book.items(on: today)
    let missed = book.missedRoutines(today: today)
    var daysPutOff: [(String, JSONValue?)] = []
    for task in book.tasks { daysPutOff.append((task.id.rawValue, int(task.daysPutOff(today: today)))) }
    return object([
      ("today", day(today)),
      ("since", day(since)),
      ("scheduledOn", ids(book.scheduledOn(today))),
      ("doneOn", ids(book.doneOn(today))),
      ("leftovers", ids(book.leftovers(today: today))),
      ("upcoming", ids(book.upcoming(today: today))),
      ("backlog", ids(book.backlog)),
      ("waiting", ids(book.waiting(today: today))),
      ("checkBack", ids(book.checkBack(today: today))),
      ("inbox", ids(book.inbox)),
      ("contexts", .array(book.contexts().map { .string($0) })),
      ("contextsSince", .array(book.contexts(since: since).map { .string($0) })),
      (
        "projects",
        .array(book.openProjects.map { object([("id", string($0.project.id.rawValue)), ("steps", ids($0.steps))]) })
      ),
      (
        "routines",
        .array(
          routines.map { routine in
            object([
              ("id", string(routine.id.rawValue)), ("status", render(routine.status(today: today))),
              ("lateness", routine.lateness(today: today).map { .number($0) }),
            ])
          })
      ),
      ("routinesByLateness", ids(Routine.byLateness(routines, today: today))),
      ("routinesDoneOn", ids(book.routinesDoneOn(today))),
      ("routinesOnToday", ids(book.routinesOnToday(today))),
      ("items", items.contains { $0.task == nil } ? ids(items) : nil),
      ("missed", missed.isEmpty ? nil : ids(missed)),
      (
        "doneBefore",
        .array(
          book.doneBefore(today).map {
            object([("date", day($0.date)), ("tasks", ids($0.tasks)), ("routines", ids($0.routines))])
          })
      ),
      ("daysPutOff", object(daysPutOff)),
    ])
  }

  // MARK: LocalDate and Context

  static func checkLocalDate(_ file: JSONValue) -> [String] {
    var differences: [String] = []
    func each(_ name: String, _ answer: (JSONValue) -> JSONValue?) {
      for (i, entry) in (file[name]?.array ?? []).enumerated() {
        guard let expected = entry["result"] else { continue }
        let got = answer(entry) ?? .null
        differences += expected.differences(got, at: "\(name)[\(i)] \(entry.rendered)")
      }
    }
    let date = { (entry: JSONValue, key: String) in entry[key]?.string.flatMap(LocalDate.init) }
    each("addDays") { e in date(e, "date").flatMap { d in e["days"]?.int.map { .string(d.adding(days: $0).description) } } }
    each("daysBetween") { e in
      guard let from = date(e, "from"), let to = date(e, "to") else { return nil }
      return int(from.days(until: to))
    }
    each("weekday") { e in date(e, "date").map { .number(Double($0.weekday)) } }
    each("startOfMonth") { e in
      date(e, "date").flatMap { d in e["months"]?.int.map { .string(d.startOfMonth(adding: $0).description) } }
    }
    each("daysOfMonth") { e in date(e, "date").map { .array($0.daysOfMonth.map { .string($0.description) }) } }
    return differences
  }

  static func checkContext(_ file: JSONValue) -> [String] {
    var differences: [String] = []
    for (i, entry) in (file["normalize"]?.array ?? []).enumerated() {
      guard let raw = entry["raw"]?.string, let expected = entry["result"] else { continue }
      differences += expected.differences(string(Context.normalize(raw)) ?? .null, at: "normalize[\(i)] \(entry.rendered)")
    }
    for (i, entry) in (file["extract"]?.array ?? []).enumerated() {
      guard let text = entry["text"]?.string else { continue }
      let (title, context) = Context.extract(text)
      let got = object([("text", .string(text)), ("title", .string(title)), ("context", string(context) ?? .null)])
      differences += entry.differences(got, at: "extract[\(i)]")
    }
    return differences
  }
}
