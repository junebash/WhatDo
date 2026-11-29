import SwiftUI
import WhatDoCore
import WhatDoFeatures

struct TaskDetailView: View {
  @Bindable var model: TaskDetailModel

  var body: some View {
    Form {
      TextField("Title", text: $model.title)
      TextField("Where", text: $model.context, prompt: Text("@errands"))
      Section("Notes") {
        TextEditor(text: $model.notes)
          .font(.body)
          .frame(minHeight: 90)
      }
      Section("Move to") {
        HStack {
          move("Today", .today)
          move("Tomorrow", .tomorrow)
          move("Backlog", .backlog)
          move("Mark done", .done)
        }
        HStack {
          Text("Waiting")
          move("3 days", .waiting(days: 3))
          move("A week", .waiting(days: 7))
        }
        HStack {
          DatePicker("Pick day", selection: $model.pickedDay, displayedComponents: .date)
          Button("Move") { Task { await model.pickDayButtonTapped() } }
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 460)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Cancel") { Task { await model.cancelButtonTapped() } }
      }
      ToolbarItem(placement: .destructiveAction) {
        Button("Drop", role: .destructive) { Task { await model.moveButtonTapped(.drop) } }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Save") { Task { await model.saveButtonTapped() } }
      }
    }
  }

  private func move(_ title: String, _ move: Move) -> some View {
    Button(title) { Task { await model.moveButtonTapped(move) } }
  }
}
