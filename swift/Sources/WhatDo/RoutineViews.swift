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
      RoutinesToday(model: model, today: book.today, routines: book.routinesToday, title: "Today")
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

/// Routines of today and how many are done: while the day is planned and done, only those due with no plan for when,
/// since a planned one is in the day's own list; once it's wrapped up, and in Later's Routines, all of them.
struct RoutinesToday: View {
  let model: MainModel
  let today: LocalDate
  let routines: [Routine]
  let title: String

  var body: some View {
    if !routines.isEmpty {
      let done = routines.count { $0.days.contains(today) }
      Section {
        ForEach(routines) { RoutineRow(model: model, routine: $0, today: today) }
      } header: {
        Text(done == 0 ? "\(title) · \(routines.count)" : "\(title) · \(done) of \(routines.count) done")
          .contentTransition(.numericText())
      }
    }
  }
}

/// A routine as a task's row: a ring to tick, its name, the first line of the day's notes, and one line for where it
/// stands and how often it's meant to happen. Clicking it opens its sheet.
struct RoutineRow: View {
  let model: MainModel
  let routine: Routine
  let today: LocalDate
  /// The day whose list it's in, among tasks, because it's planned for it.
  var day: LocalDate? = nil
  @State private var asking = false
  @State private var planning = false
  #if os(iOS)
    @State private var pickingDay = false
  #endif

  var body: some View {
    let shown = model.marked(routine)
    let sign = sign(shown)
    HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
      if sign.isCheckbox {
        SignButton(kind: sign) { await model.log(routine, done: !routine.days.contains(today)) }
      } else {
        SignifierBadge(kind: sign).accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(shown.name).foregroundStyle(sign == .done ? .secondary : .primary)
          .fixedSize(horizontal: false, vertical: true)
        if let line = routine.notesPreview(on: day ?? today) {
          Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        standing(shown).font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .onTapGesture { model.routineTapped(routine) }
    .accessibilityAction(named: "Details") { model.routineTapped(routine) }
    .rowActions(
      routine.actions(today: today, on: day), onSign: sign.isCheckbox ? (sign == .done ? .notDone : .done) : nil,
      perform: { action in
        if action == .putOff { asking = true } else { await model.perform(action, on: routine, listedOn: day) }
      }
    ) {
      Button(day == nil ? "Plan Day…" : "Pick Day…", systemImage: Move.day(today).symbol) { planning = true }
      Divider()
      Button("Details…", systemImage: "info.circle") { model.routineTapped(routine) }
    }
    .dayPicker(isPresented: $planning, today: today, min: today, selected: day) { picked in
      Task { await model.plan(routine, on: picked, from: day) }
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
    if let day, day > today, shown.isPlanned(on: day) { return .ahead }
    if shown.days.contains(today) { return .done }
    if shown.isPlanned(on: today) { return .open }
    if let day, day < today, shown.isPlanned(on: day) { return .fromEarlier }
    let isBack = shown.status(today: today).backOn == nil
    // Just sent to a later day.
    if model.isMarked(routine), !isBack || shown.nextPlanned(after: today) != nil { return .ahead }
    return isBack ? .open : .resting
  }

  private func standing(_ shown: Routine) -> Text {
    let (state, rest) = shown.standing(today: today, on: day)
    // Among tasks, its symbol says it's a routine.
    let symbol = day == nil ? Text("") : Text("\(Image(systemName: "repeat")) ").accessibilityLabel("Routine, ")
    guard let state else { return symbol + Text(rest) }
    return symbol + Text(state).fontWeight(.semibold).foregroundStyle(shown.standingColor(today: today, on: day))
      + Text(" · \(rest)")
  }
}

extension Routine {
  fileprivate func standingColor(today: LocalDate, on day: LocalDate?) -> Color {
    if let day, day > today, isPlanned(on: day) { return Palette.ahead }
    if days.contains(today) || isPlanned(on: today) { return Palette.accent }
    if let day, day < today, isPlanned(on: day) { return Palette.attention }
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
        if let line = routine.notesPreview(on: date) {
          Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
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
