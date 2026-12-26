import SwiftUI
import WhatDoCore
import WhatDoFeatures
import WhatDoStyle

/// A task's sheet. It saves as it goes, like the web's: the title on Return or leaving it, notes when they're left,
/// chips at once. A move closes the sheet with Undo.
struct TaskDetailView: View {
  @Bindable var model: TaskDetailModel
  @FocusState private var focus: Field?

  @State private var pickingDay = false
  @State private var namingContext = false
  @State private var namingProject = false
  @Environment(\.calendar) private var calendar

  enum Field { case title, notes }

  var body: some View {
    Form {
      if let task = model.task, let today = model.today {
        TextField("Title", text: $model.title, axis: .vertical)
          .font(.title3.bold())
          .labelsHidden()
          .focused($focus, equals: .title)
          .onSubmit { Task { await model.titleCommitted() } }
        TextField("Notes", text: $model.notes, axis: .vertical)
          .lineLimit(2...8)
          .focused($focus, equals: .notes)
        if task.placement.isOpen {
          if let history = task.history(today: today, calendar: calendar) {
            Text(history).font(.callout).foregroundStyle(.secondary)
          }
          // The task as one sentence: each part shows what's set and opens its own choices.
          Section {
            FlowLayout(spacing: 6) {
              let when = whenPhrase(task.placement, today)
              Text(when.lead)
              Menu(when.token) {
                Button("Today", systemImage: Move.today.symbol) { move(.scheduled(today)) }
                Button("Tomorrow", systemImage: Move.tomorrow.symbol) { move(.scheduled(today.adding(days: 1))) }
                Button("Pick Day…", systemImage: Move.day(today).symbol) { pickingDay = true }
                Button("Backlog", systemImage: Move.backlog.symbol) { move(.backlog) }
                Button("Waiting…", systemImage: Move.waiting(days: 0).symbol) { model.holding = true }
              }
              .sentenceToken(set: true)
              .dayPicker(isPresented: $pickingDay, today: today, selected: task.placement.scheduledDay) { move(.scheduled($0)) }
              Text("at")
              WhereMenu(contexts: model.main?.recentContexts ?? [], current: task.context, naming: $namingContext, icon: false) { context in
                // Tapping the context it has takes it off, so only a change is sent.
                if context != task.context, let context = context ?? task.context { Task { await model.contextTapped(context) } }
              }
              .sentenceToken(set: task.context != nil)
              Text("for")
              let projects = model.main?.book?.contents.openProjects ?? []
              let project = projects.first { $0.project.id == task.project }?.project.name
              Menu(project ?? "no project") {
                Picker("Project", selection: Binding(get: { task.project }, set: { id in Task { await model.projectTapped(id) } })) {
                  Text("None").tag(Project.ID?.none)
                  ForEach(projects, id: \.project.id) { Text($0.project.name).tag(Project.ID?.some($0.project.id)) }
                }
                .pickerStyle(.inline)
                Divider()
                Button("New Project…", systemImage: "plus") { namingProject = true }
              }
              .sentenceToken(set: project != nil)
            }
            .padding(.vertical, 4)
            if model.holding {
              LabeledContent("Check back") {
                HStack { CheckBackButtons(today: today, current: task.placement.waitingDay) { move(.waiting($0)) } }
              }
            }
          }
          Section {
            if model.canBeNextAction {
              Button("Make Next Action", systemImage: "arrow.up.forward") { Task { await model.makeNextActionTapped() } }
            }
            Button("Done", systemImage: Move.done.symbol) { move(.done(today)) }
            Button("Drop", systemImage: Move.drop.symbol, role: .destructive) { move(.canceled) }
          }
        }
      }
    }
    .alert("New Context", isPresented: $namingContext) {
      TextField("Name", text: $model.newContext)
      Button("Add") { Task { await model.newContextSubmitted() } }
      Button("Cancel", role: .cancel) { model.newContext = "" }
    }
    .alert("New Project", isPresented: $namingProject) {
      TextField("Name", text: $model.newProject)
      Button("Add") { Task { await model.newProjectSubmitted() } }
      Button("Cancel", role: .cancel) { model.newProject = "" }
    }
    .formStyle(.grouped)
    .onChange(of: focus) { old, _ in
      if old == .title { Task { await model.titleCommitted() } }
      if old == .notes { Task { await model.notesCommitted() } }
    }
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        // "Close", since Done finishes the task.
        Button("Close") { Task { await model.closeTapped() } }.keyboardShortcut(.cancelAction)
      }
    }
    .detailSheet()
  }

  private func move(_ placement: Placement) {
    Task { await model.move(to: placement) }
  }

  /// Where the task is, as the start of its sentence: "On" Today, "In" the Backlog, "Waiting till" Monday.
  private func whenPhrase(_ placement: Placement, _ today: LocalDate) -> (lead: String, token: String) {
    if let day = placement.scheduledDay { return ("On", day.label(today: today)) }
    if let day = placement.waitingDay { return ("Waiting till", day.label(today: today)) }
    return ("In", placement == .backlog ? "the Backlog" : "the Inbox")
  }
}

extension View {
  /// A part of a task's sentence: a menu that reads as a word, muted while nothing is set.
  func sentenceToken(set: Bool) -> some View {
    menuStyle(.button)
      .buttonStyle(.bordered)
      .foregroundStyle(set ? Color.primary : Color.secondary)
      .fixedSize()
  }
}

extension View {
  /// A task's or routine's sheet: a fixed width over a Mac window; on a phone, the whole screen with its bar for Close.
  func detailSheet() -> some View {
    #if os(macOS)
      frame(width: 520)
    #else
      NavigationStack { self.navigationBarTitleDisplayMode(.inline) }.presentationDetents([.medium, .large])
    #endif
  }
}

/// A row of choices: one line on a Mac; on a phone they wrap onto as many lines as they need, each at its own width.
/// Each is a button of its own with its words showing: a list would otherwise take them for one row's button, press them
/// all together and drop their titles.
struct ChoiceRow<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    Group {
      #if os(iOS)
        FlowLayout(spacing: 8) { content }
      #else
        HStack { content }
      #endif
    }
    .labelStyle(.titleAndIcon)
    .buttonStyle(.bordered)
    // Quiet, so the one that stands out is the one to press.
    .tint(Palette.text)
  }
}

struct FlowLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(proposal.width ?? .infinity, subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let arranged = arrange(bounds.width, subviews)
    for (i, subview) in subviews.enumerated() {
      let point = arranged.points[i]
      subview.place(
        at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: ProposedViewSize(arranged.sizes[i]))
    }
  }

  /// Each subview at its own width, or the line's when it's wider than that, such as a long sentence, and in the middle
  /// of its line's height.
  private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], sizes: [CGSize], size: CGSize) {
    var points: [CGPoint] = []
    var sizes: [CGSize] = []
    var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
    var first = 0
    func endLine() {
      for i in first..<points.count { points[i].y += (line - sizes[i].height) / 2 }
      first = points.count
    }
    for subview in subviews {
      var size = subview.sizeThatFits(.unspecified)
      if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
      if x > 0, x + size.width > width {
        endLine()
        x = 0
        y += line + spacing
        line = 0
      }
      points.append(CGPoint(x: x, y: y))
      sizes.append(size)
      x += size.width + spacing
      line = max(line, size.height)
      widest = max(widest, x - spacing)
    }
    endLine()
    return (points, sizes, CGSize(width: widest, height: y + line))
  }
}
