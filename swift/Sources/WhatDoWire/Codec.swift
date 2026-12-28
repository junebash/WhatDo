import WhatDoCore

// The shapes the web app's TypeScript types have (src/core): events in the decoded form its reducer receives, and
// tasks, projects and routines as records. Events are stored and synced in this shape too (WhatDoSync). An absent optional is a missing key, never null, as JSON.stringify writes
// undefined fields.

// MARK: Decoding

extension LocalDate {
  /// A day packed as the integer yyyymmdd, which is how days cross the boundary on their own.
  public init(packed: Int32) {
    self.init(year: Int(packed / 10000), month: Int(packed / 100 % 100), day: Int(packed % 100))
  }

  public var packed: Int32 { Int32(year * 10000 + month * 100 + day) }
}

private func date(_ json: JSON?) -> LocalDate? {
  json?.string.flatMap(LocalDate.init)
}

public func decodeRecorded(_ json: JSON) -> Recorded? {
  guard let at = json["at"]?.int64, let event = json["event"].flatMap(decodeEvent) else { return nil }
  return Recorded(event, at: at)
}

/// Whether this build knows the event tag. An event with another tag was written by a newer build: it's kept and
/// passed on, not applied. One with a known tag that doesn't decode is malformed. Routine events keep the tags they
/// had when routines were called habits, since stored journals hold them.
public func isKnownEventTag(_ tag: String) -> Bool {
  switch tag {
  case "TaskCreated", "TaskRenamed", "TaskMoved", "TaskReordered", "TaskContextSet", "TaskProjectSet", "TaskNotesSet",
    "TaskSkipped", "TaskSkipUndone", "TaskRestarted", "ProjectCreated", "ProjectClosed", "HabitCreated", "HabitRenamed",
    "HabitRhythmSet", "HabitLogged", "HabitPutOff", "HabitArchived", "HabitPlanned",
    "HabitDayPlanned", "HabitDayNotesSet":
    true
  default: false
  }
}

public func decodeEvent(_ json: JSON) -> TaskEvent? {
  guard let tag = json["_tag"]?.string, let payload = json["payload"], let id = payload["id"]?.string else {
    return nil
  }
  let string = { (key: String) in payload[key]?.string }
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
      restore = .init(deferrals: deferrals, firstPlanned: date(json["firstPlanned"]))
    }
    return .taskMoved(id: .init(rawValue: id), to: to, restore: restore)
  case "TaskReordered":
    guard let anchor = string("anchor"), let side = string("side"), side == "before" || side == "after" else {
      return nil
    }
    // With a day, the id is a routine's, planned for that day. A build from before that finds no task with the id and
    // leaves its order alone.
    func item(_ id: String, _ dayKey: String) -> DayItem.ID? {
      guard let json = payload[dayKey] else { return .task(.init(rawValue: id)) }
      return date(json).map { .routine(.init(rawValue: id), on: $0) }
    }
    guard let moved = item(id, "date"), let anchor = item(anchor, "anchorDate") else { return nil }
    return .reordered(moved, anchor: anchor, side: side == "after" ? .after : .before)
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
    return date(payload["date"]).map {
      .routineLogged(id: .init(rawValue: id), date: $0, undone: payload["undone"]?.bool ?? false)
    }
  case "HabitPutOff":
    var putOff: Routine.PutOff?
    if let json = payload["putOff"] {
      guard let decoded = decodePutOff(json) else { return nil }
      putOff = decoded
    }
    return .routinePutOff(id: .init(rawValue: id), putOff: putOff)
  case "HabitArchived":
    return payload["archived"]?.bool.map { .routineArchived(id: .init(rawValue: id), archived: $0) }
  case "HabitPlanned":
    var planned: LocalDate?
    if let json = payload["date"] {
      guard let decoded = date(json) else { return nil }
      planned = decoded
    }
    return .routinePlannedOnly(id: .init(rawValue: id), date: planned)
  case "HabitDayPlanned":
    guard let day = date(payload["date"]), let planned = payload["planned"]?.bool else { return nil }
    return .routineDayPlanned(id: .init(rawValue: id), date: day, planned: planned)
  case "HabitDayNotesSet":
    return date(payload["date"]).map {
      .routineDayNotesSet(id: .init(rawValue: id), date: $0, notes: string("notes"))
    }
  default:
    return nil
  }
}

public func decodePlacement(_ json: JSON) -> Placement? {
  let day = date(json["date"])
  switch json["_tag"]?.string {
  case "Inbox": return .inbox
  case "Backlog": return .backlog
  case "Canceled": return .canceled
  case "Scheduled": return day.map { .scheduled($0) }
  case "Waiting": return day.map { .waiting($0) }
  case "Done": return day.map { .done($0) }
  default: return nil
  }
}

public func decodeRhythm(_ json: JSON) -> Routine.Rhythm? {
  json["min"]?.int.map { Routine.Rhythm(min: $0, max: json["max"]?.int, times: json["times"]?.int) }
}

public func decodePutOff(_ json: JSON) -> Routine.PutOff? {
  guard let until = date(json["until"]), let on = date(json["on"]) else { return nil }
  return .init(until: until, on: on)
}

public func decodeTask(_ json: JSON) -> Todo? {
  guard let id = json["id"]?.string, let title = json["title"]?.string,
    let placement = json["placement"].flatMap(decodePlacement), let createdAt = json["createdAt"]?.int64,
    let deferrals = json["deferrals"]?.int, let skips = json["skips"]?.int
  else { return nil }
  return Todo(
    id: .init(rawValue: id), title: title, placement: placement, context: json["context"]?.string,
    project: json["project"]?.string.map { .init(rawValue: $0) }, notes: json["notes"]?.string,
    createdAt: createdAt, deferrals: deferrals, skips: skips, firstPlanned: date(json["firstPlanned"]))
}

public func decodeProject(_ json: JSON) -> Project? {
  guard let id = json["id"]?.string, let name = json["name"]?.string, let closed = json["closed"]?.bool else {
    return nil
  }
  return Project(id: .init(rawValue: id), name: name, closed: closed)
}

/// A routine record, or just what its status depends on: `id`, `name` and `createdAt` may be left out.
public func decodeRoutine(_ json: JSON) -> Routine? {
  var days: [LocalDate] = []
  for day in json["days"]?.array ?? [] {
    guard let decoded = date(day) else { return nil }
    days.append(decoded)
  }
  var plannedDays: [LocalDate] = []
  for day in json["plannedDays"]?.array ?? [] {
    guard let decoded = date(day) else { return nil }
    plannedDays.append(decoded)
  }
  var notes: [LocalDate: String] = [:]
  for note in json["notes"]?.array ?? [] {
    guard let day = date(note["date"]), let text = note["notes"]?.string else { return nil }
    notes[day] = text
  }
  var putOff: Routine.PutOff?
  if let json = json["putOff"] {
    guard let decoded = decodePutOff(json) else { return nil }
    putOff = decoded
  }
  return Routine(
    id: .init(rawValue: json["id"]?.string ?? ""), name: json["name"]?.string ?? "",
    rhythm: json["rhythm"].flatMap(decodeRhythm), days: days, putOff: putOff,
    archived: json["archived"]?.bool ?? false, plannedDays: plannedDays, notes: notes,
    createdAt: json["createdAt"]?.int64 ?? 0)
}

public func decodeBook(_ json: JSON) -> TaskBook? {
  var book = TaskBook()
  for task in json["tasks"]?.array ?? [] {
    guard let decoded = decodeTask(task) else { return nil }
    book.tasks.append(decoded)
  }
  for project in json["projects"]?.array ?? [] {
    guard let decoded = decodeProject(project) else { return nil }
    book.projects.append(decoded)
  }
  for routine in json["routines"]?.array ?? [] {
    guard let decoded = decodeRoutine(routine) else { return nil }
    book.routines.append(decoded)
  }
  return book
}

// MARK: Encoding

extension JSONWriter {
  public mutating func date(_ value: LocalDate) {
    string(value.description)
  }

  public mutating func placement(_ placement: Placement) {
    beginObject()
    key("_tag")
    switch placement {
    case .inbox: string("Inbox")
    case .backlog: string("Backlog")
    case .canceled: string("Canceled")
    case .scheduled(let day):
      string("Scheduled")
      key("date")
      date(day)
    case .waiting(let day):
      string("Waiting")
      key("date")
      date(day)
    case .done(let day):
      string("Done")
      key("date")
      date(day)
    }
    endObject()
  }

  public mutating func task(_ task: Todo) {
    beginObject()
    key("id")
    string(task.id.rawValue)
    key("title")
    string(task.title)
    key("placement")
    placement(task.placement)
    if let context = task.context {
      key("context")
      string(context)
    }
    if let project = task.project {
      key("project")
      string(project.rawValue)
    }
    if let notes = task.notes {
      key("notes")
      string(notes)
    }
    key("createdAt")
    int(task.createdAt)
    key("deferrals")
    int(task.deferrals)
    key("skips")
    int(task.skips)
    if let firstPlanned = task.firstPlanned {
      key("firstPlanned")
      date(firstPlanned)
    }
    endObject()
  }

  public mutating func project(_ project: Project) {
    beginObject()
    key("id")
    string(project.id.rawValue)
    key("name")
    string(project.name)
    key("closed")
    bool(project.closed)
    endObject()
  }

  public mutating func routine(_ routine: Routine) {
    beginObject()
    key("id")
    string(routine.id.rawValue)
    key("name")
    string(routine.name)
    if let rhythm = routine.rhythm {
      key("rhythm")
      self.rhythm(rhythm)
    }
    key("days")
    beginArray()
    for day in routine.days { date(day) }
    endArray()
    if let putOff = routine.putOff {
      key("putOff")
      self.putOff(putOff)
    }
    key("archived")
    bool(routine.archived)
    plans(routine)
    key("createdAt")
    int(routine.createdAt)
    endObject()
  }

  /// A routine's `plannedDays` and its days' `notes`, each left out when there are none.
  public mutating func plans(_ routine: Routine) {
    if !routine.plannedDays.isEmpty {
      key("plannedDays")
      beginArray()
      for day in routine.plannedDays { date(day) }
      endArray()
    }
    if !routine.notes.isEmpty {
      key("notes")
      beginArray()
      for (day, text) in routine.notes.sorted(by: { $0.key < $1.key }) {
        beginObject()
        key("date")
        date(day)
        key("notes")
        string(text)
        endObject()
      }
      endArray()
    }
  }

  public mutating func rhythm(_ rhythm: Routine.Rhythm) {
    beginObject()
    key("min")
    int(rhythm.min)
    if let max = rhythm.max {
      key("max")
      int(max)
    }
    if let times = rhythm.times {
      key("times")
      int(times)
    }
    endObject()
  }

  public mutating func putOff(_ putOff: Routine.PutOff) {
    beginObject()
    key("until")
    date(putOff.until)
    key("on")
    date(putOff.on)
    endObject()
  }

  /// Every task, project and routine, in the book's order. The import's digest is a hash of exactly these bytes.
  public mutating func book(_ book: TaskBook) {
    beginObject()
    key("tasks")
    beginArray()
    for task in book.tasks { self.task(task) }
    endArray()
    key("projects")
    beginArray()
    for project in book.projects { self.project(project) }
    endArray()
    key("routines")
    beginArray()
    for routine in book.routines { self.routine(routine) }
    endArray()
    endObject()
  }

  /// An event as `{"_tag":…,"payload":…}`, the shape `decodeEvent` reads.
  public mutating func event(_ event: TaskEvent) {
    beginObject()
    key("_tag")
    switch event {
    case let .taskCreated(id, title, placement, context, project, notes):
      string("TaskCreated")
      payload(id.rawValue) {
        $0.key("title")
        $0.string(title)
        $0.key("placement")
        $0.placement(placement)
        $0.optional("context", context)
        $0.optional("project", project?.rawValue)
        $0.optional("notes", notes)
      }
    case let .taskRenamed(id, title):
      string("TaskRenamed")
      payload(id.rawValue) {
        $0.key("title")
        $0.string(title)
      }
    case let .taskMoved(id, to, restore):
      string("TaskMoved")
      payload(id.rawValue) {
        $0.key("to")
        $0.placement(to)
        if let restore {
          $0.key("restore")
          $0.beginObject()
          $0.key("deferrals")
          $0.int(restore.deferrals)
          if let firstPlanned = restore.firstPlanned {
            $0.key("firstPlanned")
            $0.date(firstPlanned)
          }
          $0.endObject()
        }
      }
    case let .reordered(id, anchor, side):
      string("TaskReordered")
      let (id, day) = id.parts, (anchor, anchorDay) = anchor.parts
      payload(id) {
        $0.optional("date", day?.description)
        $0.key("anchor")
        $0.string(anchor)
        $0.optional("anchorDate", anchorDay?.description)
        $0.key("side")
        $0.string(side == .after ? "after" : "before")
      }
    case let .taskContextSet(id, context):
      string("TaskContextSet")
      payload(id.rawValue) { $0.optional("context", context) }
    case let .taskProjectSet(id, project):
      string("TaskProjectSet")
      payload(id.rawValue) { $0.optional("project", project?.rawValue) }
    case let .taskNotesSet(id, notes):
      string("TaskNotesSet")
      payload(id.rawValue) { $0.optional("notes", notes) }
    case let .taskSkipped(id):
      string("TaskSkipped")
      payload(id.rawValue) { _ in }
    case let .taskSkipUndone(id):
      string("TaskSkipUndone")
      payload(id.rawValue) { _ in }
    case let .taskRestarted(id):
      string("TaskRestarted")
      payload(id.rawValue) { _ in }
    case let .projectCreated(id, name):
      string("ProjectCreated")
      payload(id.rawValue) {
        $0.key("name")
        $0.string(name)
      }
    case let .projectClosed(id):
      string("ProjectClosed")
      payload(id.rawValue) { _ in }
    case let .routineCreated(id, name, rhythm):
      string("HabitCreated")
      payload(id.rawValue) {
        $0.key("name")
        $0.string(name)
        if let rhythm {
          $0.key("rhythm")
          $0.rhythm(rhythm)
        }
      }
    case let .routineRenamed(id, name):
      string("HabitRenamed")
      payload(id.rawValue) {
        $0.key("name")
        $0.string(name)
      }
    case let .routineRhythmSet(id, rhythm):
      string("HabitRhythmSet")
      payload(id.rawValue) {
        if let rhythm {
          $0.key("rhythm")
          $0.rhythm(rhythm)
        }
      }
    case let .routineLogged(id, date, undone):
      string("HabitLogged")
      payload(id.rawValue) {
        $0.key("date")
        $0.date(date)
        if undone {
          $0.key("undone")
          $0.bool(true)
        }
      }
    case let .routinePutOff(id, putOff):
      string("HabitPutOff")
      payload(id.rawValue) {
        if let putOff {
          $0.key("putOff")
          $0.putOff(putOff)
        }
      }
    case let .routineArchived(id, archived):
      string("HabitArchived")
      payload(id.rawValue) {
        $0.key("archived")
        $0.bool(archived)
      }
    case let .routinePlannedOnly(id, date):
      string("HabitPlanned")
      payload(id.rawValue) {
        if let date {
          $0.key("date")
          $0.date(date)
        }
      }
    case let .routineDayPlanned(id, date, planned):
      string("HabitDayPlanned")
      payload(id.rawValue) {
        $0.key("date")
        $0.date(date)
        $0.key("planned")
        $0.bool(planned)
      }
    case let .routineDayNotesSet(id, date, notes):
      string("HabitDayNotesSet")
      payload(id.rawValue) {
        $0.key("date")
        $0.date(date)
        $0.optional("notes", notes)
      }
    }
    endObject()
  }

  private mutating func payload(_ id: String, _ fields: (inout JSONWriter) -> Void) {
    key("payload")
    beginObject()
    key("id")
    string(id)
    fields(&self)
    endObject()
  }

  private mutating func optional(_ name: StaticString, _ value: String?) {
    guard let value else { return }
    key(name)
    string(value)
  }

  public mutating func status(_ status: Routine.Status) {
    beginObject()
    key("_tag")
    switch status {
    case .whenever: string("Whenever")
    case .resting(let until):
      string("Resting")
      key("until")
      date(until)
    case .putOff(let until):
      string("PutOff")
      key("until")
      date(until)
    case .ready(let dueBy):
      string("Ready")
      if let dueBy {
        key("dueBy")
        date(dueBy)
      }
    case .due: string("Due")
    case .late(let days):
      string("Late")
      key("days")
      int(days)
    }
    endObject()
  }
}

extension DayItem.ID {
  /// The id as a reorder stores it: a task's, or a routine's with the day it's planned for.
  fileprivate var parts: (id: String, day: LocalDate?) {
    switch self {
    case .task(let id): (id.rawValue, nil)
    case .routine(let id, let day): (id.rawValue, day)
    }
  }
}
