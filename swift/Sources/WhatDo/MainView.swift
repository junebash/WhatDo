import SwiftUI
import SwiftUINavigation
import WhatDoCore
import WhatDoFeatures

struct MainView: View {
  @Bindable var model: MainModel

  var body: some View {
    NavigationSplitView {
      List(selection: $model.place) {
        ForEach(MainModel.Place.allCases) { place in
          Label(place.title, systemImage: place.systemImage)
            .badge(model.badge(for: place))
        }
      }
      .navigationSplitViewColumnWidth(min: 150, ideal: 170)
    } detail: {
      Group {
        if let book = model.book {
          switch model.place ?? .today {
          case .inbox: InboxView(model: model, book: book)
          case .today: TodayView(model: model, book: book)
          case .later: LaterView(model: model, book: book)
          case .habits: HabitsView(model: model, book: book)
          }
        } else {
          ProgressView()
        }
      }
      .navigationTitle((model.place ?? .today).title)
      .safeAreaInset(edge: .top, spacing: 0) {
        if let problem = model.connectionProblem {
          Label(problem, systemImage: "wifi.slash")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(8)
            .background(.bar)
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { CaptureBar(model: model) }
    }
    .task { await model.task() }
    .sheet(item: $model.destination.taskDetail) { model in
      TaskDetailView(model: model)
    }
    .alert($model.destination.alert) { action in
      await model.alertButtonTapped(action)
    }
  }
}

extension MainModel.Place {
  var title: String {
    switch self {
    case .inbox: "Inbox"
    case .today: "Today"
    case .later: "Later"
    case .habits: "Habits"
    }
  }

  var systemImage: String {
    switch self {
    case .inbox: "tray"
    case .today: "sun.max"
    case .later: "calendar"
    case .habits: "arrow.triangle.2.circlepath"
    }
  }
}

/// The one place to add a task. It asks nothing and files to the Inbox; the field keeps focus.
struct CaptureBar: View {
  @Bindable var model: MainModel
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let task = model.capturedTask {
        HStack(spacing: 6) {
          Text("“\(task.title)” is in the Inbox.").foregroundStyle(.secondary).lineLimit(1)
          Button("Do today") { Task { await model.doTodayButtonTapped() } }
            .buttonStyle(.link)
        }
        .font(.callout)
      }
      TextField("Capture anything", text: $model.captureText, prompt: Text("Capture anything… end with @context to tag it"))
        .textFieldStyle(.roundedBorder)
        .focused($focused)
        .onSubmit { Task { await model.captureSubmitted() } }
    }
    .padding(12)
    .background(.bar)
    .bind($model.isCaptureFocused, to: $focused)
  }
}
