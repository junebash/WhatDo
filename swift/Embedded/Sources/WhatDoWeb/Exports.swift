import WhatDoCore
import WhatDoWire

// The web app's calls into WhatDoCore (wrapped by src/core/wasm.ts). Books stay in here, one per handle, so a query
// never ships a book across: the app keeps the handle of each book it holds and releases it once that book is gone.
// Swift's arrays are copied on write, so a book derived from another shares everything that didn't change.
//
// Text crosses through two buffers: the app writes a request into `core_input(size)` and reads the answer from
// `core_output()`, `core_output_size()` bytes of UTF-8. Days cross on their own as integers, yyyymmdd.

nonisolated(unsafe) private var input: [UInt8] = []
nonisolated(unsafe) var output: [UInt8] = []
nonisolated(unsafe) var books: [Int32: TaskBook] = [0: TaskBook()]
nonisolated(unsafe) var nextHandle: Int32 = 1

func request(_ size: Int32) -> JSON? {
  input.withUnsafeBufferPointer { JSON.parse(UnsafeBufferPointer(rebasing: $0[..<Int(size)])) }
}

private func text(_ size: Int32) -> String {
  String(decoding: input[..<Int(size)], as: UTF8.self)
}

@_expose(wasm, "core_input")
@_cdecl("core_input")
func coreInput(_ size: Int32) -> UnsafeMutablePointer<UInt8>? {
  if input.count < Int(size) { input = [UInt8](repeating: 0, count: Int(size)) }
  return input.withUnsafeMutableBufferPointer { $0.baseAddress }
}

@_expose(wasm, "core_output")
@_cdecl("core_output")
func coreOutput() -> UnsafePointer<UInt8>? {
  output.withUnsafeBufferPointer { $0.baseAddress }
}

@_expose(wasm, "core_output_size")
@_cdecl("core_output_size")
func coreOutputSize() -> Int32 {
  Int32(output.count)
}

// MARK: Books

/// Applies the JSON array of recorded events in the input to the book `handle` holds, and answers the handle of the
/// result, or -1 when an event doesn't decode. The output lists the result's tasks, projects and routines in order:
/// the id alone for one that's the same as in the book it started from, the whole record otherwise.
@_expose(wasm, "core_apply")
@_cdecl("core_apply")
func coreApply(_ handle: Int32, _ size: Int32) -> Int32 {
  guard let old = books[handle], let events = request(size)?.array else { return -1 }
  var book = old
  for json in events {
    guard let recorded = decodeRecorded(json) else { return -1 }
    book.apply(recorded)
  }
  let new = nextHandle
  nextHandle += 1
  books[new] = book
  var writer = JSONWriter()
  writer.beginObject()
  writer.key("tasks")
  writeChanged(old.tasks, book.tasks, &writer) { $0.task($1) }
  writer.key("projects")
  writeChanged(old.projects, book.projects, &writer) { $0.project($1) }
  writer.key("routines")
  writeChanged(old.routines, book.routines, &writer) { $0.routine($1) }
  writer.endObject()
  output = writer.bytes
  return new
}

func writeChanged<T: Identifiable & Equatable>(
  _ old: [T], _ new: [T], _ writer: inout JSONWriter, _ record: (inout JSONWriter, T) -> Void
) where T.ID == Identifier<T> {
  var before: [T.ID: T] = [:]
  for item in old { before[item.id] = item }
  writer.beginArray()
  for item in new {
    if before[item.id] == item { writer.string(item.id.rawValue) } else { record(&writer, item) }
  }
  writer.endArray()
}

@_expose(wasm, "core_release")
@_cdecl("core_release")
func coreRelease(_ handle: Int32) {
  if handle != 0 { books[handle] = nil }
}

/// The queries over a book, numbered as src/core/wasm.ts numbers them.
private enum Query: Int32 {
  case scheduledOn, doneOn, leftovers, upcoming, backlog, waiting, checkBack, inbox, contexts, projects, routines,
    routinesDoneOn, doneBefore, routinesOnToday
}

/// Answers a query on the book `handle` holds as JSON in the output: tasks and routines by id. `since` is 0 for none.
/// False for an unknown handle or query.
@_expose(wasm, "core_query")
@_cdecl("core_query")
func coreQuery(_ handle: Int32, _ query: Int32, _ today: Int32, _ since: Int32) -> Bool {
  guard let book = books[handle], let query = Query(rawValue: query) else { return false }
  let today = LocalDate(packed: today)
  var writer = JSONWriter()
  func ids<T: Identifiable>(_ items: [T]) where T.ID: CustomStringConvertible {
    writer.beginArray()
    for item in items { writer.string(item.id.description) }
    writer.endArray()
  }
  switch query {
  case .scheduledOn: ids(book.scheduledOn(today))
  case .doneOn: ids(book.doneOn(today))
  case .leftovers: ids(book.leftovers(today: today))
  case .upcoming: ids(book.upcoming(today: today))
  case .backlog: ids(book.backlog)
  case .waiting: ids(book.waiting(today: today))
  case .checkBack: ids(book.checkBack(today: today))
  case .inbox: ids(book.inbox)
  case .contexts:
    writer.beginArray()
    for context in book.contexts(since: since == 0 ? nil : LocalDate(packed: since)) { writer.string(context) }
    writer.endArray()
  case .projects:
    writer.beginArray()
    for entry in book.openProjects {
      writer.beginObject()
      writer.key("id")
      writer.string(entry.project.id.rawValue)
      writer.key("steps")
      ids(entry.steps)
      writer.endObject()
    }
    writer.endArray()
  case .routines: ids(book.activeRoutines)
  case .routinesDoneOn: ids(book.routinesDoneOn(today))
  case .routinesOnToday: ids(book.routinesOnToday(today))
  case .doneBefore:
    writer.beginArray()
    for day in book.doneBefore(today) {
      writer.beginObject()
      writer.key("date")
      writer.date(day.date)
      writer.key("tasks")
      ids(day.tasks)
      writer.key("routines")
      ids(day.routines)
      writer.endObject()
    }
    writer.endArray()
  }
  output = writer.bytes
  return true
}

// MARK: Routines and tasks

/// A routine's status on `today` and its lateness, for the routine record in the input (only `rhythm`, `days` and
/// `putOff` count), as `{"status":…,"lateness":…}` with no `lateness` when it has none. False when it doesn't decode.
@_expose(wasm, "core_routine")
@_cdecl("core_routine")
func coreRoutine(_ today: Int32, _ size: Int32) -> Bool {
  guard let routine = request(size).flatMap(decodeRoutine) else { return false }
  let today = LocalDate(packed: today)
  var writer = JSONWriter()
  writer.beginObject()
  writer.key("status")
  writer.status(routine.status(today: today))
  if let lateness = routine.lateness(today: today) {
    writer.key("lateness")
    writer.double(lateness)
  }
  writer.endObject()
  output = writer.bytes
  return true
}

/// How long a task has been put off: `scheduled` is its day when it's scheduled and `firstPlanned` its first
/// planned day, each 0 for none.
@_expose(wasm, "core_days_put_off")
@_cdecl("core_days_put_off")
func coreDaysPutOff(_ firstPlanned: Int32, _ scheduled: Int32, _ today: Int32) -> Int32 {
  let task = Todo(
    id: "", title: "", placement: scheduled == 0 ? .backlog : .scheduled(LocalDate(packed: scheduled)),
    firstPlanned: firstPlanned == 0 ? nil : LocalDate(packed: firstPlanned))
  return Int32(task.daysPutOff(today: LocalDate(packed: today)))
}

// MARK: LocalDate

@_expose(wasm, "core_add_days")
@_cdecl("core_add_days")
func coreAddDays(_ date: Int32, _ days: Int32) -> Int32 {
  LocalDate(packed: date).adding(days: Int(days)).packed
}

@_expose(wasm, "core_days_between")
@_cdecl("core_days_between")
func coreDaysBetween(_ from: Int32, _ to: Int32) -> Int32 {
  Int32(LocalDate(packed: from).days(until: LocalDate(packed: to)))
}

@_expose(wasm, "core_weekday")
@_cdecl("core_weekday")
func coreWeekday(_ date: Int32) -> Int32 {
  Int32(LocalDate(packed: date).weekday)
}

@_expose(wasm, "core_start_of_month")
@_cdecl("core_start_of_month")
func coreStartOfMonth(_ date: Int32, _ months: Int32) -> Int32 {
  LocalDate(packed: date).startOfMonth(adding: Int(months)).packed
}

// MARK: Context

/// The context the UTF-8 text in the input names, as UTF-8 in the output. False when it names none.
@_expose(wasm, "core_normalize")
@_cdecl("core_normalize")
func coreNormalize(_ size: Int32) -> Bool {
  guard let context = Context.normalize(text(size)) else { return false }
  output = Array(context.utf8)
  return true
}

/// Splits the UTF-8 text in the input into `{"title":…,"context":…}`, with no `context` when it has none.
@_expose(wasm, "core_extract")
@_cdecl("core_extract")
func coreExtract(_ size: Int32) {
  let (title, context) = Context.extract(text(size))
  var writer = JSONWriter()
  writer.beginObject()
  writer.key("title")
  writer.string(title)
  if let context {
    writer.key("context")
    writer.string(context)
  }
  writer.endObject()
  output = writer.bytes
}
