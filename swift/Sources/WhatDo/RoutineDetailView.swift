import SwiftUI
import WhatDoCore
import WhatDoFeatures
import WhatDoStyle

/// A routine's sheet: its name and where it stands, the days it's planned for with notes for each, the last two weeks to
/// tap, putting it off, how often, then its history and Stop Tracking.
struct RoutineDetailView: View {
  @Bindable var model: RoutineDetailModel
  @FocusState private var naming: Bool
  @State private var pickingEarlier = false
  @State private var pickingPutOff = false
  @State private var planning = false
  /// The day of the history whose notes were opened to write in.
  @State private var writing: LocalDate?

  var body: some View {
    Form {
      if let routine = model.routine, let today = model.today {
        let status = routine.status(today: today)
        Section {
          TextField("Name", text: $model.name)
            .font(.title3.bold())
            .labelsHidden()
            .focused($naming)
            .onSubmit { Task { await model.nameCommitted() } }
          Text(summary(routine, status, today)).foregroundStyle(.secondary)
        }
        Section("Planned") {
          ForEach(model.plannedDays, id: \.self) { day in
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                DayPickerButton(title: day.label(today: today), today: today, min: today, selected: day) { other in
                  Task { await model.planMoved(from: day, to: other) }
                }
                Spacer()
                RemoveButton(help: "Unplan") { await model.unplanTapped(day) }
              }
              DayNotes(model: model, day: day)
            }
          }
          Button("Plan a Day…", systemImage: "calendar.badge.plus") { planning = true }
            .dayPicker(isPresented: $planning, today: today, min: today) { day in Task { await model.planTapped(day) } }
        }
        Section("Tap the days you did it") {
          LastDays(done: Set(routine.days), today: today) { day in Task { await model.dayTapped(day) } }
          Button("Earlier…", systemImage: "calendar") { pickingEarlier = true }
            .dayPicker(
              isPresented: $pickingEarlier, today: today, min: today.adding(days: -3650), max: today.adding(days: -LastDays.count)
            ) { day in Task { await model.earlierPicked(day) } }
        }
        actions(routine, status, today)
        Section {
          Picker("How often", selection: howOften(routine)) {
            Text("Whenever").tag(HowOften.whenever)
            ForEach(Routine.presets, id: \.0) { label, rhythm in Text(label).tag(HowOften.preset(rhythm)) }
            Text("Custom…").tag(HowOften.custom)
          }
          if model.windowOpen, let rhythm = routine.rhythm {
            Picker("At least", selection: Binding(get: { rhythm.min }, set: { min in
              Task { await model.windowChanged(min: min, max: rhythm.max) }
            })) {
              ForEach(Routine.spans, id: \.self) { Text(Routine.span($0)).tag($0) }
            }
            Picker("At most", selection: Binding(get: { rhythm.max }, set: { max in
              Task { await model.windowChanged(min: rhythm.min, max: max) }
            })) {
              ForEach(Routine.spans.filter { $0 >= rhythm.min }, id: \.self) { Text(Routine.span($0)).tag(Optional($0)) }
              Text("No limit").tag(Int?.none)
            }
          }
        }
        let history = model.history
        if !history.isEmpty {
          Section("History") {
            ForEach(history.prefix(8), id: \.self) { day in
              let done = routine.days.contains(day)
              let noted = !model.notes(on: day).isEmpty || writing == day
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                  Text("· \(done ? Routine.since(day, today: today) : "Planned, not done")").foregroundStyle(.secondary)
                  Spacer()
                  if !noted {
                    Button("Add Notes", systemImage: "square.and.pencil") { writing = day }
                      .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("Add notes")
                  }
                  RemoveButton(help: "Remove") { if done { await model.removeTapped(day) } else { await model.unplanTapped(day) } }
                }
                if noted { DayNotes(model: model, day: day, startsFocused: writing == day) }
              }
            }
          }
        }
        Section {
          Button("Stop Tracking", role: .destructive) { Task { await model.stopTrackingTapped() } }
        }
      }
    }
    .animation(Motion.list, value: model.routine)
    .animation(Motion.fold, value: model.windowOpen)
    .formStyle(.grouped)
    // Pulled down, a sheet closes without Close.
    .onDisappear { Task { await model.notesCommitted() } }
    .onChange(of: naming) { if !naming { Task { await model.nameCommitted() } } }
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Close") { Task { await model.closeTapped() } }.keyboardShortcut(.cancelAction)
      }
    }
    .detailSheet()
  }

  /// What its row offers besides Done and its planned days, and Bring Back Now while it's put off.
  @ViewBuilder
  private func actions(_ routine: Routine, _ status: Routine.Status, _ today: LocalDate) -> some View {
    let offered = routine.actions(today: today)
    let isPutOff = if case .putOff = status { true } else { false }
    if offered.leading.contains(.doToday) || offered.trailing.contains(.putOff) || isPutOff {
      Section {
        if offered.leading.contains(.doToday) {
          Button(RoutineAction.doToday.title, systemImage: RoutineAction.doToday.symbol) {
            Task { await model.planTapped(today) }
          }
        }
        if offered.trailing.contains(.putOff) {
          Menu {
            PutOffChoices { days in Task { await model.putOffTapped(days: days) } }
            Button("Pick Day…") { pickingPutOff = true }
          } label: {
            Label(RoutineAction.putOff.title, systemImage: RoutineAction.putOff.symbol)
          }
          .dayPicker(isPresented: $pickingPutOff, today: today) { day in
            Task { await model.putOffTapped(days: today.days(until: day)) }
          }
        }
        if isPutOff {
          Button("Bring Back Now", systemImage: "arrow.uturn.backward") { Task { await model.bringBackTapped() } }
        }
      }
    }
  }

  private enum HowOften: Hashable {
    case whenever
    case preset(Routine.Rhythm)
    case custom
  }

  private func howOften(_ routine: Routine) -> Binding<HowOften> {
    Binding {
      if model.windowOpen { return .custom }
      return routine.rhythm.map { rhythm in
        // As the presets have it, since a rhythm can be stored with its one time spelled out.
        Routine.presets.first { $0.0 == Routine.preset(rhythm) }.map { .preset($0.1) } ?? .custom
      } ?? .whenever
    } set: { choice in
      Task {
        switch choice {
        case .whenever: await model.rhythmTapped(nil)
        case .preset(let rhythm): await model.rhythmTapped(rhythm)
        case .custom: await model.windowTapped()
        }
      }
    }
  }

  private func summary(_ routine: Routine, _ status: Routine.Status, _ today: LocalDate) -> String {
    let last = routine.lastDay(today: today)
    let lastText = last.map {
      "Last time \(Routine.since($0, today: today)), \($0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))."
    } ?? "Not done yet."
    let sentence =
      switch status {
      case .whenever: "No rhythm, so it never comes due."
      case .late(let days): "\(days) \(days == 1 ? "day" : "days") late."
      case .due: last == nil ? "Due: not done yet." : "Due today."
      case .ready(let dueBy): dueBy.map { "Ready. Due by \($0.ahead(today: today))." } ?? "Ready. Never late."
      case .resting(let until): "Back \(until.ahead(today: today))."
      case .putOff(let until): "Put off. Back \(until.ahead(today: today))."
      }
    return "\(lastText) \(sentence)"
  }
}

/// What the user wrote about doing the routine on one day, saved when the field is left.
private struct DayNotes: View {
  let model: RoutineDetailModel
  let day: LocalDate
  var startsFocused = false
  @FocusState private var focused: Bool

  var body: some View {
    TextField(
      "Notes for this day", text: Binding(get: { model.notes(on: day) }, set: { model.notesTyped($0, on: day) }),
      prompt: Text("Add notes"), axis: .vertical
    )
    .labelsHidden()
    .lineLimit(1...6)
    .textFieldStyle(.plain)
    .foregroundStyle(.secondary)
    .focused($focused)
    .onAppear { if startsFocused { focused = true } }
    .onChange(of: focused) { if !focused { Task { await model.notesCommitted(on: day) } } }
  }
}

private struct RemoveButton: View {
  let help: String
  let action: () async -> Void

  var body: some View {
    Button(help, systemImage: "xmark") { Task { await action() } }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .foregroundStyle(.secondary)
      .help(help)
  }
}

/// The last two weeks up to today, a week to a line, each day filled in when the routine was done. Tapping one logs it
/// or takes it back off.
private struct LastDays: View {
  static let count = 14
  let done: Set<LocalDate>
  let today: LocalDate
  let tapped: (LocalDate) -> Void

  var body: some View {
    Grid(horizontalSpacing: 4, verticalSpacing: 4) {
      ForEach([1, 0], id: \.self) { weeksBack in
        GridRow {
          ForEach((0..<7).reversed(), id: \.self) { back in
            let day = today.adding(days: -(weeksBack * 7 + back))
            DayCell(day: day, value: "\(day.day)", filled: done.contains(day), outlined: day == today) { tapped(day) }
              .accessibilityLabel(day.label(today: today))
              .accessibilityAddTraits(done.contains(day) ? .isSelected : [])
          }
        }
      }
    }
  }
}
