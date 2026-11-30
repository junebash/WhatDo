import WhatDoCore

// The shapes the web app's TypeScript types have (src/core): events in the decoded form its reducer receives, and
// tasks, projects and habits as records. An absent optional is a missing key, never null, as JSON.stringify writes
// undefined fields.

// MARK: Decoding

extension LocalDate {
  /// A day packed as the integer yyyymmdd, which is how days cross the boundary on their own.
  init(packed: Int32) {
    self.init(year: Int(packed / 10000), month: Int(packed / 100 % 100), day: Int(packed % 100))
  }

  var packed: Int32 { Int32(year * 10000 + month * 100 + day) }
}

private func date(_ json: JSON?) -> LocalDate? {
  json?.string.flatMap(LocalDate.init)
}

func decodeRecorded(_ json: JSON) -> Recorded? {
  guard let at = json["at"]?.int64, let event = json["event"].flatMap(decodeEvent) else { return nil }
  return Recorded(event, at: at)
}

func decodeEvent(_ json: JSON) -> TaskEvent? {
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
    return .taskReordered(id: .init(rawValue: id), anchor: .init(rawValue: anchor), side: side == "after" ? .after : .before)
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
    return .habitCreated(id: .init(rawValue: id), name: name, rhythm: payload["rhythm"].flatMap(decodeRhythm))
  case "HabitRenamed": return string("name").map { .habitRenamed(id: .init(rawValue: id), name: $0) }
  case "HabitRhythmSet":
    return .habitRhythmSet(id: .init(rawValue: id), rhythm: payload["rhythm"].flatMap(decodeRhythm))
  case "HabitLogged":
    return date(payload["date"]).map {
      .habitLogged(id: .init(rawValue: id), date: $0, undone: payload["undone"]?.bool ?? false)
    }
  case "HabitPutOff":
    var putOff: Habit.PutOff?
    if let json = payload["putOff"] {
      guard let decoded = decodePutOff(json) else { return nil }
      putOff = decoded
    }
    return .habitPutOff(id: .init(rawValue: id), putOff: putOff)
  case "HabitArchived":
    return payload["archived"]?.bool.map { .habitArchived(id: .init(rawValue: id), archived: $0) }
  default:
    return nil
  }
}

func decodePlacement(_ json: JSON) -> Placement? {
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

func decodeRhythm(_ json: JSON) -> Habit.Rhythm? {
  json["min"]?.int.map { Habit.Rhythm(min: $0, max: json["max"]?.int, times: json["times"]?.int) }
}

func decodePutOff(_ json: JSON) -> Habit.PutOff? {
  guard let until = date(json["until"]), let on = date(json["on"]) else { return nil }
  return .init(until: until, on: on)
}

func decodeTask(_ json: JSON) -> Todo? {
  guard let id = json["id"]?.string, let title = json["title"]?.string,
    let placement = json["placement"].flatMap(decodePlacement), let createdAt = json["createdAt"]?.int64,
    let deferrals = json["deferrals"]?.int, let skips = json["skips"]?.int
  else { return nil }
  return Todo(
    id: .init(rawValue: id), title: title, placement: placement, context: json["context"]?.string,
    project: json["project"]?.string.map { .init(rawValue: $0) }, notes: json["notes"]?.string,
    createdAt: createdAt, deferrals: deferrals, skips: skips, firstPlanned: date(json["firstPlanned"]))
}

func decodeProject(_ json: JSON) -> Project? {
  guard let id = json["id"]?.string, let name = json["name"]?.string, let closed = json["closed"]?.bool else {
    return nil
  }
  return Project(id: .init(rawValue: id), name: name, closed: closed)
}

/// A habit record, or just what its status depends on: `id`, `name` and `createdAt` may be left out.
func decodeHabit(_ json: JSON) -> Habit? {
  var days: [LocalDate] = []
  for day in json["days"]?.array ?? [] {
    guard let decoded = date(day) else { return nil }
    days.append(decoded)
  }
  var putOff: Habit.PutOff?
  if let json = json["putOff"] {
    guard let decoded = decodePutOff(json) else { return nil }
    putOff = decoded
  }
  return Habit(
    id: .init(rawValue: json["id"]?.string ?? ""), name: json["name"]?.string ?? "",
    rhythm: json["rhythm"].flatMap(decodeRhythm), days: days, putOff: putOff,
    archived: json["archived"]?.bool ?? false, createdAt: json["createdAt"]?.int64 ?? 0)
}

func decodeBook(_ json: JSON) -> TaskBook? {
  var book = TaskBook()
  for task in json["tasks"]?.array ?? [] {
    guard let decoded = decodeTask(task) else { return nil }
    book.tasks.append(decoded)
  }
  for project in json["projects"]?.array ?? [] {
    guard let decoded = decodeProject(project) else { return nil }
    book.projects.append(decoded)
  }
  for habit in json["habits"]?.array ?? [] {
    guard let decoded = decodeHabit(habit) else { return nil }
    book.habits.append(decoded)
  }
  return book
}

// MARK: Encoding

extension JSONWriter {
  mutating func date(_ value: LocalDate) {
    string(value.description)
  }

  mutating func placement(_ placement: Placement) {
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

  mutating func task(_ task: Todo) {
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

  mutating func project(_ project: Project) {
    beginObject()
    key("id")
    string(project.id.rawValue)
    key("name")
    string(project.name)
    key("closed")
    bool(project.closed)
    endObject()
  }

  mutating func habit(_ habit: Habit) {
    beginObject()
    key("id")
    string(habit.id.rawValue)
    key("name")
    string(habit.name)
    if let rhythm = habit.rhythm {
      key("rhythm")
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
    key("days")
    beginArray()
    for day in habit.days { date(day) }
    endArray()
    if let putOff = habit.putOff {
      key("putOff")
      beginObject()
      key("until")
      date(putOff.until)
      key("on")
      date(putOff.on)
      endObject()
    }
    key("archived")
    bool(habit.archived)
    key("createdAt")
    int(habit.createdAt)
    endObject()
  }

  mutating func status(_ status: Habit.Status) {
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
