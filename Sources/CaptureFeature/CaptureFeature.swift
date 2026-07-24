// CaptureFeature
//
// The quick-capture sheet (PRD §8.7, DO-32): a single-gesture write path that
// creates a titled, parentless Triage action. Kept as its own module — rather
// than folded into ``AppFeature``/``ListFeature`` — because it is also the
// write path the Share Extension (P15) and the iOS app (P14) will link
// against, and neither wants the reactive-query/urgency-engine surface those
// features carry. ``CaptureModel`` therefore depends on nothing but
// ``SyncEngine``: capture only ever writes.

import Dependencies
import Foundation
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine

// MARK: - Model

/// The observable model behind one presentation of the quick-capture sheet
/// (PRD §8.7). Minted fresh each time the sheet opens (``AppFeature/AppModel/presentCapture()``)
/// so a prior capture's draft never leaks into the next — capture is a single
/// fire-once gesture, not a persistent editing session.
///
/// Deliberately depends on nothing but ``SyncEngine`` (no `DatabaseClient`, no
/// reactive queries): capture only ever writes, and keeping the surface
/// write-only is what makes this module safe to link from the Share Extension
/// (P15) and the iOS app (P14) without pulling in the full client stack.
@MainActor @Observable public final class CaptureModel: Identifiable {
  /// A stable per-instance id so `.sheet(item:)` can key on it.
  public nonisolated let id = UUID()

  /// The title field's current contents — the one required field.
  public var title: String = ""

  /// Whether the "Add details" disclosure is expanded. View state, but modeled
  /// here (not `@State` in the view) so a test can assert on it without a UI
  /// host, matching this repo's model-level test policy.
  public var isExpanded: Bool = false

  /// Optional capture-time fields, `nil` until the user opens the disclosure
  /// and sets them. Scoped to the design handoff's named set: defer date and
  /// due date. Priority, planned date, and tags/notes are deliberately left
  /// out — see the design doc's §4 for the reasoning.
  public var deferDate: Date?
  public var dueDate: Date?

  /// The last local-write failure, if any — surfaced inline in the sheet,
  /// which stays open so the draft isn't lost.
  public var errorMessage: String?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init() {}

  /// Whether the title is non-blank — gates the Capture button / Return key,
  /// mirroring `ListModel.addAction()`'s blank guard.
  public var canCapture: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// Write the drafted action into Triage, parentless (capture never sets a
  /// parent — DO-28's clarify step does). One ``Mutation/create(_:)`` carrying
  /// every drafted field, not a create followed by a field write.
  ///
  /// Synchronous: ``SyncEngine/write`` is a synchronous optimistic write.
  /// Returns whether it succeeded. On success the draft is cleared, both so
  /// the field reads blank if the sheet is reopened and so a stray
  /// double-submit (Return firing both `.onSubmit` and the default-action
  /// button) becomes a structural no-op: the second call's blank-title guard
  /// fails before it can write a second mutation. On failure
  /// ``errorMessage`` is set and the draft (title + any expanded fields) is
  /// left untouched so the caller can leave the sheet open for a retry — a
  /// bare Triage create cannot violate the §8.1 containment invariant, so a
  /// throw here is realistically a local-store failure, not a validation
  /// reject.
  @discardableResult public func capture() -> Bool {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let action = Action(title: trimmed, dueDate: dueDate, deferDate: deferDate)
    do {
      try syncEngine.write(.create(action))
      errorMessage = nil
      title = ""
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }
}

// MARK: - View

/// The native `.sheet` presentation of quick-capture (PRD §8.7): a bare
/// auto-focused title field that alone is enough to capture, plus an
/// optional-fields disclosure that never steals focus or blocks Return. A
/// real modal `.sheet` (Escape cancels, Return captures) rather than a
/// pixel-match of the web scrim/anchor (P10 lands the formal design-tokens
/// pass).
///
/// Shared verbatim by the macOS shell (⌘N / ⌥Space) and the iOS capture
/// button (DO-14) — the same sheet, laid out for whichever platform hosts it:
/// a fixed 540pt column on macOS (a window has room to spare), full-width on
/// iOS (a phone sheet fills the screen, and a hard 540pt would clip on a
/// narrower device). The ⌘N affordance hint is dropped on iOS, where no such
/// shortcut exists (see `App/iOS/Sources/WhatDoApp.swift`).
public struct CaptureSheet: View {
  @Bindable var model: CaptureModel
  var onCommit: () -> Void
  var onCancel: () -> Void
  @FocusState private var titleFocused: Bool

  public init(model: CaptureModel, onCommit: @escaping () -> Void, onCancel: @escaping () -> Void) {
    self.model = model
    self.onCommit = onCommit
    self.onCancel = onCancel
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Quick capture → Triage").font(.caption).foregroundStyle(.secondary)
        Spacer()
        #if os(macOS)
          Text("⌘N").font(.caption.monospaced()).foregroundStyle(.tertiary)
        #endif
      }

      TextField("What's on your mind?", text: $model.title).textFieldStyle(.plain).font(
        .system(size: 21, weight: .medium)
      ).focused($titleFocused).onSubmit { if model.canCapture { onCommit() } }

      DisclosureGroup("Add details — optional", isExpanded: $model.isExpanded) {
        VStack(alignment: .leading, spacing: 8) {
          OptionalDateRow(label: "Defer until", date: $model.deferDate)
          OptionalDateRow(label: "Due", date: $model.dueDate)
        }.padding(.top, 4)
      }

      if let errorMessage = model.errorMessage {
        Text(errorMessage).font(.callout).foregroundStyle(.red)
      }

      HStack {
        Text("Title is all you need.").font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
        Button("Capture", action: onCommit).keyboardShortcut(.defaultAction).disabled(
          !model.canCapture
        )
      }
    }.padding(24).modifier(AdaptiveSheetWidth()).task { titleFocused = true }
  }
}

/// The one platform difference in ``CaptureSheet``'s layout, pulled into a
/// modifier so the `#if` lives in a plain function body rather than inline in a
/// view's modifier chain (swift-format mangles a mid-chain `#if`). macOS pins a
/// fixed 540pt column — a window has the room, and a fixed width keeps the
/// sheet from resizing as the disclosure expands. iOS adapts to the horizontal
/// size class: a compact-width sheet (iPhone, iPad Slide Over) fills the
/// screen, since a hard 540pt would clip on a narrow device; a regular-width
/// sheet (a large iPad's system card is meaningfully wider than a phone) caps
/// at the same 540pt macOS uses, so the fields and button row don't stretch to
/// the full card width. `maxWidth` rather than a hard `width` on iPad so a
/// smaller regular-width sheet still shrinks gracefully instead of clipping.
private struct AdaptiveSheetWidth: ViewModifier {
  #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif

  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(width: 540)
    #else
      if horizontalSizeClass == .regular {
        content.frame(maxWidth: 540, alignment: .leading)
      } else {
        content.frame(maxWidth: .infinity, alignment: .leading)
      }
    #endif
  }
}

/// One optional-date row: a toggle that mints/clears the date, plus (only
/// once set) a plain date picker. A concrete affordance using only
/// `Binding(get:set:)` — no dependence on a non-standard optional-Date
/// DatePicker initializer.
private struct OptionalDateRow: View {
  let label: String
  @Binding var date: Date?

  var body: some View {
    HStack {
      Toggle(label, isOn: Binding(get: { date != nil }, set: { date = $0 ? .now : nil }))
      if date != nil {
        DatePicker(
          "",
          selection: Binding(get: { date ?? .now }, set: { date = $0 }),
          displayedComponents: .date
        ).labelsHidden()
      }
    }
  }
}

// MARK: - Previews

#Preview("Capture sheet") {
  let _ = prepareDependencies {
    // No-op the write rather than bootstrapping a real database: that
    // extension lives in `DatabaseClient`, which this module deliberately
    // does not import (§1) — capture-only previews only need the sheet to
    // render and respond to typing, not to persist a tap on "Capture".
    $0.syncEngine.write = { _ in }
  }

  CaptureSheet(model: CaptureModel(), onCommit: {}, onCancel: {})
}
