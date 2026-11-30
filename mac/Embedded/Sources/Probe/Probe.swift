import WhatDoCore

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
    habits: [
      Habit(id: "h", name: "Run", rhythm: .init(min: 2, max: 4), status: .late(days: 3)),
      Habit(id: "i", name: "Read", status: .resting(until: today.adding(days: 1))),
      Habit(id: "j", name: "Floss", rhythm: .init(min: 1, max: 2), status: .ready(dueBy: today.adding(days: 1))),
    ])
  let plan = book.todayPlan, inbox = book.inbox, later = book.later, habits = book.habitGroups
  let leapDay = later.days.first?.date == LocalDate(year: 2028, month: 2, day: 29)
  let digits = [
    plan.three.count, plan.done.count, inbox.leftovers.count, inbox.checkBack.count, later.days.count,
    later.waiting.count, habits.due.count, habits.ready.count, habits.comingUp.count,
    (context == "errands" && title == "Buy milk" && leapDay) ? 1 : 0,
  ]
  return Int32(digits.reduce(0) { $0 * 10 + $1 })
}
