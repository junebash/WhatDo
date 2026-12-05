import SwiftUI
import WhatDoCore
import WhatDoFeatures

/// A habit's sheet: rename, log the last days or earlier, Not yet or Ask now, rhythm, Put on Today, past times, Stop
/// tracking.
struct HabitDetailView: View {
  @Bindable var model: HabitDetailModel
  @FocusState private var naming: Bool

  var body: some View {
    Form {
      if let habit = model.habit, let today = model.today {
        let status = habit.status(today: today)
        TextField("Name", text: $model.name)
          .font(.title3.bold())
          .labelsHidden()
          .focused($naming)
          .onSubmit { Task { await model.nameCommitted() } }
        Text(summary(habit, status, today)).foregroundStyle(.secondary)
        Section("Did it") {
          FlowChips {
            ForEach(0..<7, id: \.self) { back in
              let day = today.adding(days: -back)
              Button(back < 2 ? day.label(today: today) : day.formatted(.dateTime.weekday(.abbreviated))) {
                Task { await model.dayTapped(day) }
              }
              .marked(habit.days.contains(day))
            }
            DayPickerButton(
              title: "Earlier…", today: today, min: today.adding(days: -3650), max: today.adding(days: -7)
            ) { day in Task { await model.earlierPicked(day) } }
          }
        }
        if status.isDue || status.isReady {
          Section("Not yet, ask again in") {
            NotYetPicker { days in Task { await model.notYetTapped(days: days) } }
          }
        }
        if case .putOff = status {
          Button("Ask now instead") { Task { await model.askNowTapped() } }
        }
        Section("How often") {
          FlowChips {
            Button("Whenever") { Task { await model.rhythmTapped(nil) } }.marked(habit.rhythm == nil)
            ForEach(Habit.presets, id: \.0) { label, rhythm in
              Button(label) { Task { await model.rhythmTapped(rhythm) } }
                .marked(!model.windowOpen && Habit.preset(habit.rhythm) == label)
            }
            Button("Window…") { Task { await model.windowTapped() } }.marked(model.windowOpen)
          }
          if model.windowOpen, let rhythm = habit.rhythm {
            Picker("At least", selection: Binding(get: { rhythm.min }, set: { min in
              Task { await model.windowChanged(min: min, max: rhythm.max) }
            })) {
              ForEach(Habit.spans, id: \.self) { Text(Habit.span($0)).tag($0) }
            }
            Picker("At most", selection: Binding(get: { rhythm.max }, set: { max in
              Task { await model.windowChanged(min: rhythm.min, max: max) }
            })) {
              ForEach(Habit.spans.filter { $0 >= rhythm.min }, id: \.self) { Text(Habit.span($0)).tag(Optional($0)) }
              Text("No limit").tag(Int?.none)
            }
          }
        }
        if !habit.days.contains(today) {
          Section {
            Button(habit.isPlanned(today: today) ? "On Today" : "Put on Today") { Task { await model.onTodayTapped() } }
              .marked(habit.isPlanned(today: today))
          } header: {
            Text("Today")
          } footer: {
            Text("Just for today. Tomorrow it's off Today again, done or not.")
          }
        }
        if !habit.days.isEmpty {
          Section("Times") {
            ForEach(habit.days.prefix(8), id: \.self) { day in
              HStack {
                Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                Text("· \(Habit.since(day, today: today))").foregroundStyle(.secondary)
                Spacer()
                Button { Task { await model.removeTapped(day) } } label: { Image(systemName: "xmark") }
                  .buttonStyle(.borderless)
                  .help("Remove")
              }
            }
          }
        }
        Button("Stop tracking", role: .destructive) { Task { await model.stopTrackingTapped() } }
      }
    }
    .formStyle(.grouped)
    .onChange(of: naming) { if !naming { Task { await model.nameCommitted() } } }
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Close") { Task { await model.closeTapped() } }.keyboardShortcut(.cancelAction)
      }
    }
    .detailSheet()
  }

  private func summary(_ habit: Habit, _ status: Habit.Status, _ today: LocalDate) -> String {
    let last = habit.lastDay(today: today)
    let lastText = last.map {
      "Last time \(Habit.since($0, today: today)), \($0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))."
    } ?? "Not done yet."
    let sentence =
      switch status {
      case .whenever: "No rhythm, so it never comes due."
      case .late(let days): "\(days) \(days == 1 ? "day" : "days") late."
      case .due: last == nil ? "Due: not done yet." : "Due today."
      case .ready(let dueBy): dueBy.map { "Ready. Due by \($0.ahead(today: today))." } ?? "Ready. Never late."
      case .resting(let until): "Ready \(until.ahead(today: today))."
      case .putOff(let until): "Not yet. Asks again \(until.ahead(today: today))."
      }
    return "\(lastText) \(sentence)"
  }
}
