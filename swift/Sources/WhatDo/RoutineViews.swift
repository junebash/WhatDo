import SwiftUI
import WhatDoCore
import WhatDoFeatures
import WhatDoStyle

/// Every routine: today's, the ones coming, and those with no rhythm.
struct RoutinesView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let groups = book.routineGroups
    List {
      if groups.isEmpty {
        Text("Things you do now and then, to see when you last did them. Give one a rhythm and it says when it's due.")
          .foregroundStyle(.secondary)
      }
      RoutinesToday(model: model, book: book, title: "Today")
      section("Soon", groups.soon)
      section("Whenever", groups.whenever)
      Section {
        AddHere(prompt: "New routine", label: "New Routine") { await model.addRoutine($0) }
      }
    }
  }

  @ViewBuilder
  private func section(_ title: String, _ routines: [Routine]) -> some View {
    if !routines.isEmpty {
      Section("\(title) · \(routines.count)") {
        ForEach(routines) { RoutineRow(model: model, routine: $0, today: book.today) }
      }
    }
  }
}

/// Today's routines and how many are done, the same in every phase of Today and at the top of Later's Routines.
struct RoutinesToday: View {
  let model: MainModel
  let book: Book
  var title = "Routines today"

  var body: some View {
    let routines = book.routinesToday
    if !routines.isEmpty {
      let done = routines.count { $0.days.contains(book.today) }
      Section {
        ForEach(routines) { RoutineRow(model: model, routine: $0, today: book.today) }
      } header: {
        Text(done == 0 ? "\(title) · \(routines.count)" : "\(title) · \(done) of \(routines.count) done")
          .contentTransition(.numericText())
      }
    }
  }
}

/// A routine as a task's row: a ring to tick, its name, and one line for where it stands and how often it's meant to
/// happen. Clicking it opens its sheet.
struct RoutineRow: View {
  let model: MainModel
  let routine: Routine
  let today: LocalDate
  @State private var asking = false
  #if os(iOS)
    @State private var pickingDay = false
  #endif

  var body: some View {
    let shown = model.marked(routine)
    let sign = sign(shown)
    HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
      SignButton(kind: sign) { await model.log(routine, done: !routine.days.contains(today)) }
      VStack(alignment: .leading, spacing: 2) {
        Text(shown.name).foregroundStyle(sign == .done ? .secondary : .primary)
          .fixedSize(horizontal: false, vertical: true)
        standing(shown).font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .onTapGesture { model.routineTapped(routine) }
    .accessibilityAction(named: "Details") { model.routineTapped(routine) }
    .rowActions(
      routine.actions(today: today), onSign: sign == .done ? .notDone : .done,
      perform: { action in
        if action == .putOff { asking = true } else { await model.perform(action, on: routine) }
      }
    ) {
      Divider()
      Button("Details…", systemImage: "info.circle") { model.routineTapped(routine) }
    }
    #if os(iOS)
      .confirmationDialog("Put off \(routine.name)", isPresented: $asking, titleVisibility: .visible) {
        PutOffChoices(putOff: putOff)
        Button("Pick Day…") { pickingDay = true }
      }
      .dayPicker(isPresented: $pickingDay, today: today) { putOff(days: today.days(until: $0)) }
    #else
      // A Mac's dialog has room for three choices.
      .popover(isPresented: $asking) {
        VStack(alignment: .leading, spacing: 8) {
          Text("Put off \(routine.name)").font(.headline)
          ChoiceRow {
            PutOffChoices(putOff: putOff)
            DayPickerButton(title: "Pick Day", today: today) { putOff(days: today.days(until: $0)) }
          }
        }
        .padding()
      }
    #endif
    .allowsHitTesting(!model.isMarked(routine))
  }

  private func putOff(days: Int) {
    asking = false
    Task { await model.putOff(routine, days: days) }
  }

  private func sign(_ shown: Routine) -> Signifier.Kind {
    if shown.days.contains(today) { return .done }
    guard shown.status(today: today).backOn != nil else { return .open }
    return model.isMarked(routine) ? .ahead : .resting
  }

  private func standing(_ shown: Routine) -> Text {
    let (state, rhythm) = shown.standing(today: today)
    guard let state else { return Text(rhythm) }
    return Text(state).fontWeight(.semibold).foregroundStyle(shown.standingColor(today: today)) + Text(" · \(rhythm)")
  }
}

extension Routine {
  fileprivate func standingColor(today: LocalDate) -> Color {
    if days.contains(today) { return Palette.accent }
    return switch status(today: today) {
    case .due, .late: Palette.attention
    case .ready: Palette.accent
    case .resting, .putOff: Palette.ahead
    case .whenever: Palette.textMuted
    }
  }
}

/// How long a routine is usually put off for; any other day is picked on a calendar.
struct PutOffChoices: View {
  let putOff: (Int) -> Void

  var body: some View {
    Button("Tomorrow") { putOff(1) }
    Button("In 3 Days") { putOff(3) }
    Button("In a Week") { putOff(7) }
  }
}

/// A routine done on a day gone by; its mark takes the day back off.
struct RoutineDoneRow: View {
  let model: MainModel
  let routine: Routine
  let date: LocalDate

  var body: some View {
    let done = model.marked(routine).days.contains(date)
    HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
      SignButton(kind: done ? .done : .open) { await model.log(routine, on: date, done: false) }
      VStack(alignment: .leading, spacing: 2) {
        Text(routine.name).foregroundStyle(done ? .secondary : .primary)
        Text((["Routine", routine.rhythmLabel] as [String?]).compactMap { $0 }.joined(separator: " · "))
          .font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .onTapGesture { model.routineTapped(routine) }
    .accessibilityAction(named: "Details") { model.routineTapped(routine) }
    .allowsHitTesting(!model.isMarked(routine))
  }
}
