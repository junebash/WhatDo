import WhatDoCore
import Vectors
import WhatDoSync

/// Runs every Book query and Context.extract on a small book and packs the counts into one number, one decimal digit
/// each, for check.mjs to compare with the answer worked out from the PWA's rules.
@_expose(wasm, "probe")
@_cdecl("probe")
func probe() -> Int32 {
  let today = LocalDate(year: 2028, month: 2, day: 28)
  let (title, context) = Context.extract("Buy milk @Errands")
  let book = Book(
    today: today,
    tasks: [
      Todo(id: "a", title: title, placement: .scheduled(today), context: context),
      Todo(id: "b", title: "Old", placement: .scheduled(today.adding(days: -2))),
      Todo(id: "c", title: "Leap day", placement: Move.tomorrow.placement(today: today)),
      Todo(id: "d", title: "Check", placement: .waiting(today)),
      Todo(id: "e", title: "Later", placement: Move.waiting(days: 3).placement(today: today)),
      Todo(id: "f", title: "Done", placement: Move.done.placement(today: today)),
    ],
    routines: [
      // Late by 3, resting until tomorrow, and ready, due by tomorrow.
      Routine(id: "h", name: "Run", rhythm: .init(min: 2, max: 4), days: [today.adding(days: -7)]),
      Routine(id: "i", name: "Read", rhythm: .init(min: 2), days: [today.adding(days: -1)]),
      Routine(id: "j", name: "Floss", rhythm: .init(min: 1, max: 2), days: [today.adding(days: -1)]),
    ])
  let plan = book.todayPlan, inbox = book.inbox, later = book.later, routines = book.routineGroups
  let leapDay = later.days.first?.date == LocalDate(year: 2028, month: 2, day: 29)
  let digits = [
    plan.three.count, plan.done.count, inbox.leftovers.count, inbox.checkBack.count, later.days.count,
    later.waiting.count, routines.due.count, routines.ready.count, routines.comingUp.count,
    (context == "errands" && title == "Buy milk" && leapDay && decides(book)) ? 1 : 0,
  ]
  return Int32(digits.reduce(0) { $0 * 10 + $1 })
}

/// The context filter, Today's line and the decisions, so Embedded compiles them too.
private func decides(_ book: Book) -> Bool {
  let plan = book.todayPlan(in: "errands"), first = plan.planned[0]
  let moved = Decision.move(first, to: .backlog), later = Decision.putLaterToday(book.todayPlan.planned, at: 1)
  return plan.planned.count == 1 && book.inbox(in: nil).stalled.isEmpty && book.later.listed.count == 7
    && moved.undo.count == 1 && later != nil && book.boardDays.count == 14
    && Decision.log(book.routines[0], on: book.today, done: true).events.count == 1
}

// The shared vectors, checked in Wasm: check.mjs writes a vector's bytes into `vectorBuffer(size)`, calls
// `vectorCheck(size)` for the number of differences, and reads the first ones as UTF-8 from `vectorReport`.

nonisolated(unsafe) private var buffer: UnsafeMutablePointer<UInt8>?
nonisolated(unsafe) private var report: [UInt8] = []

@_expose(wasm, "vectorBuffer")
@_cdecl("vectorBuffer")
func vectorBuffer(_ size: Int32) -> UnsafeMutablePointer<UInt8> {
  buffer?.deallocate()
  let new = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(size))
  buffer = new
  return new
}

@_expose(wasm, "vectorCheck")
@_cdecl("vectorCheck")
func vectorCheck(_ size: Int32) -> Int32 {
  let differences = buffer.map { Vectors.check(Array(UnsafeBufferPointer(start: $0, count: Int(size)))) } ?? ["no buffer"]
  report = Array(differences.prefix(5).joined(separator: "\n").utf8)
  return Int32(differences.count)
}

@_expose(wasm, "vectorReport")
@_cdecl("vectorReport")
func vectorReport() -> UnsafePointer<UInt8>? {
  report.withUnsafeBufferPointer { $0.baseAddress }
}

@_expose(wasm, "vectorReportSize")
@_cdecl("vectorReportSize")
func vectorReportSize() -> Int32 {
  Int32(report.count)
}

// Compiles the store, so Embedded checks all of it until the web module exports it.
@_expose(wasm, "storeProbe")
@_cdecl("storeProbe")
func storeProbe() -> Int32 {
  var store = Store()
  _ = store.handle(.loaded(entries: [], pending: [], cursor: 0))
  _ = store.handle(.write(.taskCreated(id: "a", title: "A", placement: .inbox), id: "1", now: 5))
  _ = store.handle(.connected)
  _ = store.handle(.received(Message(Message.ack(["1"]).text)!))
  return Int32(store.book.tasks.count * 10 + store.pending.count)
}
