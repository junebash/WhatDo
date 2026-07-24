// InboxFeature
//
// The Inbox surface (PRD §8.4/§8.6, DO-29): every Triage-status action, live,
// oldest-first — the entry point for DO-28's clarify flow. Read-only in this
// issue: ``InboxModel`` depends on ``DatabaseClient`` but not `SyncEngine`,
// because DO-29 has no write of its own to make — Clarify is delegated to the
// caller via a closure, not performed here. P14's "Inbox + Mark done" adds a
// `SyncEngine` dependency and a `complete(_:)` intent later: a strict,
// additive change to this file, not a rework of it.
//
// Kept free of anything macOS-only (no AppKit, no NavigationSplitView) so the
// identical module links into P14's iOS target — the same way CaptureFeature
// is kept write-only so the Share Extension (P15) can link it standalone.

import DatabaseClient
import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedUtilities
import SwiftUI

// MARK: - Model

/// The observable model behind the Inbox: reads live Triage-status actions
/// reactively and exposes them oldest-first, so the surface answers "what have
/// I not filed yet, in the order I captured it." Carries no write intents of
/// its own — see the module doc.
@MainActor @Observable public final class InboxModel {
  /// Live (non-tombstoned), Triage-status actions, oldest-first — the
  /// ``DatabaseClient/ActionRecord/triage`` query. `@ObservationIgnored`
  /// because `@FetchAll` drives its own observation (matches
  /// ``ListFeature/ListModel/actionRecords``).
  @ObservationIgnored @FetchAll(ActionRecord.triage) public var triageRecords: [ActionRecord]

  public init() {}

  /// The Inbox list: every Triage action, oldest-first. A plain `map`, not a
  /// client-side filter/sort — ``DatabaseClient/ActionRecord/triage`` already
  /// carries both. The Inbox is *exactly* the Triage set; no availability
  /// gating applies the way ``ListFeature/ListModel/engageActions`` gates
  /// engage, so a Triage action with a future defer date still appears here.
  public var triageActions: [Action] { triageRecords.map(\.action) }

  /// Whether the Inbox has anything to show — the empty-state gate.
  public var isEmpty: Bool { triageRecords.isEmpty }

  /// Force the reactive query to reload synchronously — for tests that assert
  /// on `triageActions` right after a direct write, without waiting on the
  /// observation scheduler (mirrors ``ListFeature/ListModel/load()`` and
  /// ``AppFeature/SidebarModel/load()``).
  public func load() async throws { try await $triageRecords.load() }
}

// MARK: - View

/// The plain SwiftUI Inbox list (PRD §8.4/§8.6): every Triage action, oldest-
/// first, each with a "Clarify" affordance. `onClarify` is this module's one
/// public seam into DO-28's clarify flow — `InboxView` knows nothing about
/// parent-picking or convert-to-project; it only reports which action the
/// user picked. Threading the intent out through a closure (rather than
/// storing a selection on `InboxModel`) is the same decoupling
/// `ListFeature/ListView`'s `ActionRow` uses for `onComplete`/`onDelete`: the
/// feature module stays independent of whatever the composition root does
/// with the intent.
public struct InboxView: View {
  @State private var model: InboxModel
  var onClarify: (Action) -> Void
  @Binding private var selection: SharedUtilities.EntityID<Action>?

  /// `onClarify` defaults to a no-op so previews and any future non-clarify
  /// host can construct the view bare; the live composition root passes
  /// ``AppFeature/AppModel/beginClarify(_:)``. `selection` defaults to
  /// `.constant(nil)` for the same reason (DO-94): only `AppFeature` passes a
  /// real binding, to ``AppFeature/AppModel/selectedActionID``.
  public init(
    model: InboxModel = InboxModel(),
    onClarify: @escaping (Action) -> Void = { _ in },
    selection: Binding<SharedUtilities.EntityID<Action>?> = .constant(nil)
  ) {
    _model = State(wrappedValue: model)
    self.onClarify = onClarify
    _selection = selection
  }

  public var body: some View {
    List(selection: $selection) {
      if model.isEmpty {
        ContentUnavailableView(
          "Inbox zero",
          systemImage: "tray",
          description: Text("Captured items land here until they're clarified.")
        )
      } else {
        ForEach(model.triageActions) { action in
          InboxRow(action: action, onClarify: { onClarify(action) }).tag(action.id)
        }
      }
    }
  }
}

/// One Inbox row: title, a relative capture timestamp, an optional due-date
/// caption, and the Clarify affordance (button + context menu).
private struct InboxRow: View {
  let action: Action
  let onClarify: () -> Void

  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text(action.title)
        HStack(spacing: 8) {
          Text(action.createdAt, format: .relative(presentation: .named)).font(.caption)
            .foregroundStyle(.secondary)
          if let dueDate = action.dueDate {
            Text("Due \(dueDate, format: .dateTime.month().day())").font(.caption).foregroundStyle(
              .secondary
            )
          }
        }
      }
      Spacer()
      Button("Clarify", action: onClarify).buttonStyle(.bordered)
    }.contextMenu { Button("Clarify", systemImage: "tray.and.arrow.up", action: onClarify) }
  }
}

// MARK: - Previews

#Preview("Inbox") {
  let _ = prepareDependencies {
    try? $0.bootstrapDatabase()
    try? $0.defaultDatabase.write { db in
      for action in [Action(title: "Call the dentist"), Action(title: "Read the P6 design doc")] {
        try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      }
    }
  }

  InboxView().frame(width: 480, height: 640)
}
