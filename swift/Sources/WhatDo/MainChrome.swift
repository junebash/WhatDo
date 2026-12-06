import SwiftUI
import WhatDoStyle
import SwiftUINavigation
import WhatDoCore
import WhatDoFeatures

extension View {
  /// What both apps put around the places: the banners above, the capture bar below, the sheets and alerts, and the
  /// model's task. `bottom` is what goes under the capture field's line, such as the iPhone's tabs.
  func mainChrome<Bottom: View>(_ model: MainModel, @ViewBuilder bottom: () -> Bottom) -> some View {
    modifier(MainChrome(model: model, bottom: bottom()))
  }
}

private struct MainChrome<Bottom: View>: ViewModifier {
  @Bindable var model: MainModel
  let bottom: Bottom

  func body(content: Content) -> some View {
    content
      .safeAreaInset(edge: .top, spacing: 0) {
        VStack(spacing: 0) {
          if let problem = model.connectionProblem {
            Banner(text: problem, systemImage: "wifi.slash")
          }
          if let notice = model.notice {
            Banner(text: notice, systemImage: "exclamationmark.triangle") {
              Button("Dismiss") { model.notice = nil }.buttonStyle(.accentLink)
            }
          }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { CaptureBar(model: model) { bottom } }
      .task { await model.task() }
      .sheet(item: $model.destination.taskDetail) { TaskDetailView(model: $0) }
      .sheet(item: $model.destination.routineDetail) { RoutineDetailView(model: $0) }
      .alert($model.destination.alert) { action in
        await model.alertButtonTapped(action)
      }
  }
}

/// The place open now, or a spinner until the device has loaded.
struct PlaceView: View {
  let model: MainModel

  var body: some View {
    Group {
      if let book = model.book {
        switch model.place ?? .today {
        case .inbox: InboxView(model: model, book: book)
        case .today: TodayView(model: model, book: book)
        case .later: LaterView(model: model, book: book)
        case .routines: RoutinesView(model: model, book: book)
        }
      } else {
        ProgressView()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.bg)
  }
}

struct Banner<Accessory: View>: View {
  let text: String
  let systemImage: String
  @ViewBuilder var accessory: Accessory

  var body: some View {
    HStack {
      Label(text, systemImage: systemImage)
      accessory
    }
    .font(.callout)
    .foregroundStyle(Palette.text)
    .frame(maxWidth: .infinity)
    .padding(8)
    .background(Palette.review)
    .overlay(alignment: .bottom) { Palette.reviewBorder.frame(height: 1) }
  }
}

extension Banner where Accessory == EmptyView {
  init(text: String, systemImage: String) {
    self.init(text: text, systemImage: systemImage) { EmptyView() }
  }
}

/// The ⋯ menu of the web's header.
struct MoreMenu: View {
  let model: MainModel

  var body: some View {
    Menu {
      // What used to sit on the places themselves: the daily three on Today, sending the whole Inbox to the Backlog.
      if model.place ?? .today == .today, model.todayScreen?.asking == true, model.picks == nil {
        Button("Pick Three", systemImage: "star") { model.pickButtonTapped() }
        Button("Not Today", systemImage: "star.slash") { model.notNowPickingButtonTapped() }
        Divider()
      }
      if model.place == .inbox, model.sortQueue.queued.count > 1 {
        Button("All to Backlog", systemImage: "tray.and.arrow.down") { Task { await model.allToBacklog(model.sortQueue.queued) } }
        Divider()
      }
      Toggle("Inbox as a List", isOn: Binding(model.$sortAsList))
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    .help("More")
  }
}

extension MainModel {
  /// Today's date beside its title, as the web's header shows it.
  var dateSubtitle: String {
    guard place == .today, let book else { return "" }
    return book.today.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
  }
}

/// Narrows every place to one context. Only shown once some open task has a context.
struct ContextFilter: View {
  @Bindable var model: MainModel

  var body: some View {
    if !model.activeContexts.isEmpty {
      Menu(model.contextFilter.map { "@\($0)" } ?? "@ All") {
        Button("All") { model.contextFilter = nil }
        Divider()
        ForEach(model.activeContexts, id: \.self) { context in
          Toggle("@\(context)", isOn: Binding(get: { model.contextFilter == context }, set: { _ in model.contextFilter = context }))
        }
      }
      .help("Show one context")
    }
  }
}

extension MainModel.Place {
  var title: String {
    switch self {
    case .inbox: "Inbox"
    case .today: "Today"
    case .later: "Later"
    case .routines: "Routines"
    }
  }

  var systemImage: String {
    switch self {
    case .inbox: "tray"
    case .today: "sun.max"
    case .later: "calendar"
    case .routines: "arrow.triangle.2.circlepath"
    }
  }

  var shortcut: KeyEquivalent {
    switch self {
    case .inbox: "1"
    case .today: "2"
    case .later: "3"
    case .routines: "4"
    }
  }
}

/// The one place to add a task. It asks nothing and files to the Inbox; the field keeps focus. The line above it
/// says what was captured or decided, with Do today or Undo, and leaves by itself.
///
/// `tabs` go between that line and the field, as on the web's phone layout; like the Now strip, they're put away while
/// the keyboard is up.
struct CaptureBar<Tabs: View>: View {
  @Bindable var model: MainModel
  @ViewBuilder var tabs: Tabs
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !typing, model.place != .today, let timer = model.timer, let task = model.book?.tasks.first(where: { $0.id == timer.id }) {
        Button { model.go(to: .today) } label: {
          HStack {
            TimerText(endsAt: timer.endsAt).font(.callout.monospacedDigit().bold()).foregroundStyle(.tint)
            Text(task.title).lineLimit(1)
            Spacer()
            Text("Open").foregroundStyle(.tint)
          }
        }
        .buttonStyle(.plain)
        .help("Now: \(task.title). Open Today.")
      }
      switch model.line {
      case .captured(_, let title, let onToday):
        HStack(spacing: 6) {
          Text(onToday ? "On Today" : "Added to Inbox").bold()
          Text(title).foregroundStyle(.secondary).lineLimit(1)
          if !onToday, model.capturedTask != nil {
            Button("Do today") { Task { await model.doTodayButtonTapped() } }.buttonStyle(.accentLink)
          }
        }
        .font(.callout)
      case .offer(let offer):
        HStack(spacing: 6) {
          // Two lines, so a long title doesn't push the "→ Tomorrow" it ends with out of view.
          Text(offer.text).lineLimit(2)
          Button("Undo") { Task { await model.undoButtonTapped() } }
            .buttonStyle(.accentLink)
            .keyboardShortcut("z")
        }
        .font(.callout)
      case nil:
        EmptyView()
      }
      if !typing { tabs }
      TextField("Capture", text: $model.captureText, prompt: Text("Capture"))
        .textFieldStyle(.roundedBorder)
        .focused($focused)
        .onSubmit {
          Task { await model.captureSubmitted() }
          // Return puts the keyboard away on the iPhone; the next entry should find it still up.
          focused = true
        }
    }
    .padding(12)
    .background(Palette.bg)
    .bind($model.isCaptureFocused, to: $focused)
  }

  /// The iPhone's keyboard is up for the field. A Mac's field keeps focus and has no keyboard to make room for.
  private var typing: Bool {
    #if os(iOS)
      focused
    #else
      false
    #endif
  }
}

/// "9:41" counting down to `endsAt`, then "Time's up".
struct TimerText: View {
  let endsAt: Date

  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.5)) { context in
      let left = max(0, endsAt.timeIntervalSince(context.date))
      let seconds = Int(left.rounded(.up))
      Text(left > 0 ? "\(seconds / 60):\(String(format: "%02d", seconds % 60))" : "Time's up")
    }
  }
}
