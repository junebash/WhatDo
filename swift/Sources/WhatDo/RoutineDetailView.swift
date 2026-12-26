import SwiftUI
import WhatDoCore
import WhatDoFeatures
import WhatDoStyle

/// A routine's sheet: its name and where it stands, the last two weeks to tap, putting it on Today or off, how often,
/// then its history and Stop Tracking.
struct RoutineDetailView: View {
  @Bindable var model: RoutineDetailModel
  @FocusState private var naming: Bool
  @State private var pickingEarlier = false
  @State private var pickingPutOff = false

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
        if !routine.days.isEmpty {
          Section("History") {
            ForEach(routine.days.prefix(8), id: \.self) { day in
              HStack {
                Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                Text("· \(Routine.since(day, today: today))").foregroundStyle(.secondary)
                Spacer()
                Button { Task { await model.removeTapped(day) } } label: { Image(systemName: "xmark") }
                  .buttonStyle(.borderless)
                  .foregroundStyle(.secondary)
                  .help("Remove")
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
    .onChange(of: naming) { if !naming { Task { await model.nameCommitted() } } }
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Close") { Task { await model.closeTapped() } }.keyboardShortcut(.cancelAction)
      }
    }
    .detailSheet()
  }

  /// What its row offers besides Done, and Bring Back Now while it's put off.
  @ViewBuilder
  private func actions(_ routine: Routine, _ status: Routine.Status, _ today: LocalDate) -> some View {
    let offered = routine.actions(today: today)
    let onToday = offered.leading.first { $0 == .doToday || $0 == .takeOffToday }
    let isPutOff = if case .putOff = status { true } else { false }
    if onToday != nil || !offered.trailing.isEmpty || isPutOff {
      Section {
        if let onToday {
          Button(onToday.title, systemImage: onToday.symbol) { Task { await model.onTodayTapped() } }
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
      } footer: {
        if onToday != nil { Text("On Today just for today. Tomorrow it's off again, done or not.") }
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
