// ContainerCreate.swift
//
// DO-93: the minimal "New Area" / "New Project" affordance — a single-gesture
// write path that creates a titled, top-level (parentless) Area or Project.
// Mirrors CaptureFeature/CaptureModel's shape (fresh-per-presentation model,
// write-only dependency surface, trim-and-guard-blank commit): it plays the
// identical role for containers that capture plays for actions.
//
// Kept inside AppFeature rather than split into its own module: unlike
// CaptureFeature (linked by the P14 iOS app and P15 Share Extension — separate
// binaries), container creation has no consumer that cannot import AppFeature.
// DO-28's clarify flow (same round, same app) reuses this by embedding
// `ContainerCreateForm` inline in the sheet it already owns and consuming
// `create()`'s returned `ActionParent`.
//
// The view is deliberately split into a chromeless `ContainerCreateForm` (the
// reusable unit DO-28 embeds) and a `.sheet` wrapper `ContainerCreateSheet`
// (the sidebar's standalone modal). See `ContainerCreateForm`'s doc for why.

import Dependencies
import Foundation
import SharedModels
import SharedMutations
import SwiftUI
import SyncEngine

// MARK: - Model

/// The observable model behind one presentation of the create-container
/// affordance (DO-93). Minted fresh each time it is presented
/// (``AppFeature/AppModel/presentContainerCreate(_:)``), mirroring
/// ``CaptureFeature/CaptureModel`` — a prior draft must never leak into the
/// next presentation, and creating a container is a single fire-once gesture,
/// not a persistent editing session.
///
/// Depends on nothing but ``SyncEngine`` (no `DatabaseClient`, no reactive
/// queries) — so creation stays a pure write, embeddable from any host: the
/// sidebar today, DO-28's clarify session next.
@MainActor @Observable public final class ContainerCreateModel: Identifiable {
  /// Which entity kind the affordance mints.
  ///
  /// Its own type, not a reuse of ``SharedMutations/EntityKind`` — that enum
  /// also carries `.action`/`.coefficientConfig`, which this picker may never
  /// select, so reusing it would make an illegal selection representable.
  public enum Kind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case area
    case project

    public var id: Self { self }

    /// The display noun for the sheet header and the kind picker.
    public var displayName: String {
      switch self {
      case .area: return "Area"
      case .project: return "Project"
      }
    }
  }

  /// A stable per-instance id so `.sheet(item:)` can key on it.
  public let id = UUID()

  /// Which kind to create. Set by the caller at construction (the sidebar's
  /// "New Area"/"New Project" menu items each pass a fixed kind). Left `var`,
  /// not `let`, so ``ContainerCreateForm``'s picker can offer a correction
  /// path and so DO-28 can bind it when it embeds the form with no pre-chosen
  /// kind — deliberately *not* defaulted in `init`, so every call site states
  /// its intent rather than silently getting `.area`.
  public var kind: Kind

  /// The name field's current contents — the one field this minimal affordance
  /// has. Status and parent are deliberately absent: a new container starts
  /// top-level (`parent: nil`) with its entity's own default status
  /// (``SharedModels/Area`` → `.active`, ``SharedModels/Project`` → `.onHold`;
  /// see the design doc §5). DO-95 adds the on-hold/active toggle; DO-28's
  /// tree-picker is where a non-top-level parent is assigned — neither
  /// belongs in a bare "name it and create it" form.
  public var title: String = ""

  /// The last local-write failure, if any — surfaced inline in the form, which
  /// stays open so the draft isn't lost. Mirrors
  /// ``CaptureFeature/CaptureModel/errorMessage``.
  public var errorMessage: String?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init(kind: Kind) { self.kind = kind }

  /// Whether the title is non-blank — gates the Create button / Return key.
  public var canCreate: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// Write the drafted container as a new, top-level entity of ``kind`` and
  /// return the ``SharedModels/ActionParent`` referring to it — the exact
  /// payload DO-28's clarify write files an action's `.parent` field into via
  /// ``SharedMutations/FieldChange/parent(_:)``.
  ///
  /// One ``SharedMutations/Mutation/create(_:)`` carrying the full initial
  /// snapshot, matching capture's single-mutation shape (not a create followed
  /// by a field write). Synchronous, like every ``SyncEngine/write``.
  ///
  /// Returns `nil` on a blank title (guard, mirroring
  /// ``CaptureFeature/CaptureModel/capture()``) or a write failure — in which
  /// case ``errorMessage`` is set and the draft (title) is left untouched so a
  /// retry doesn't lose it. On success the draft title is cleared, which also
  /// makes a stray double-submit a structural no-op (the second call's blank
  /// guard fails). A top-level create can never violate the §8.1 containment
  /// invariant (no parent to validate, no cycle to close), so a throw here is
  /// realistically a local-store failure, not a validation reject.
  @discardableResult public func create() -> ActionParent? {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    do {
      switch kind {
      case .area:
        let area = Area(title: trimmed)
        try syncEngine.write(.create(area))
        errorMessage = nil
        title = ""
        return .area(area.id)
      case .project:
        let project = Project(title: trimmed)
        try syncEngine.write(.create(project))
        errorMessage = nil
        title = ""
        return .project(project.id)
      }
    } catch {
      errorMessage = error.localizedDescription
      return nil
    }
  }
}

// MARK: - Views

/// The reusable, chromeless content of the create-container affordance: a kind
/// picker, the name field, and an inline error line. No navigation chrome, no
/// Cancel/Create buttons, no assumption about how it is hosted.
///
/// **Split from ``ContainerCreateSheet`` on purpose.** The obvious first draft
/// bundles this straight into a `.sheet`-only view, the way `CaptureSheet` is
/// one view. That works for the sidebar (DO-93's only host), but DO-28's
/// clarify surface is *itself* a `.sheet` (`AppModel.pendingClarifyAction`,
/// soon a real `ClarifyModel` session per its own doc). Presenting a second
/// `.sheet` from inside that one is exactly the "two `.sheet(item:)` on the
/// same view is a known SwiftUI flake" trap `AppFeature.swift` already
/// documents working around. So `ContainerCreateForm` is the reusable unit:
/// DO-28 embeds it **inline** in the clarify sheet it already owns (a
/// `DisclosureGroup` or an inline row — its call) with no sheet-inside-sheet
/// and no rework of this view.
public struct ContainerCreateForm: View {
  @Bindable var model: ContainerCreateModel
  var onCommit: () -> Void
  @FocusState private var titleFocused: Bool

  public init(model: ContainerCreateModel, onCommit: @escaping () -> Void) {
    self.model = model
    self.onCommit = onCommit
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Picker("Kind", selection: $model.kind) {
        ForEach(ContainerCreateModel.Kind.allCases) { kind in Text(kind.displayName).tag(kind) }
      }.pickerStyle(.segmented).labelsHidden()

      TextField("Name", text: $model.title).textFieldStyle(.plain).font(
        .system(size: 19, weight: .medium)
      ).focused($titleFocused).onSubmit { if model.canCreate { onCommit() } }

      if let errorMessage = model.errorMessage {
        Text(errorMessage).font(.callout).foregroundStyle(.red)
      }
    }.task { titleFocused = true }
  }
}

/// The native `.sheet` wrapper around ``ContainerCreateForm`` for hosts that
/// want a standalone modal — the sidebar's "+" affordance today. Owns only the
/// chrome (header caption, Cancel/Create buttons, frame/padding); all field
/// logic lives in ``ContainerCreateForm``. A smaller-scale mirror of
/// ``CaptureFeature/CaptureSheet``.
public struct ContainerCreateSheet: View {
  @Bindable var model: ContainerCreateModel
  var onCommit: () -> Void
  var onCancel: () -> Void

  public init(
    model: ContainerCreateModel, onCommit: @escaping () -> Void, onCancel: @escaping () -> Void
  ) {
    self.model = model
    self.onCommit = onCommit
    self.onCancel = onCancel
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("New \(model.kind.displayName)").font(.caption).foregroundStyle(.secondary)

      ContainerCreateForm(model: model, onCommit: onCommit)

      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
        Button("Create", action: onCommit).keyboardShortcut(.defaultAction).disabled(
          !model.canCreate)
      }
    }.padding(24).frame(width: 420)
  }
}

// MARK: - Previews

#Preview("New Area sheet") {
  // No-op the write rather than bootstrapping a real database — matches
  // CaptureSheet's preview rationale: this preview only needs the sheet to
  // render and respond to typing.
  let _ = prepareDependencies { $0.syncEngine.write = { _ in } }
  ContainerCreateSheet(model: ContainerCreateModel(kind: .area), onCommit: {}, onCancel: {})
}

#Preview("New Project sheet") {
  let _ = prepareDependencies { $0.syncEngine.write = { _ in } }
  ContainerCreateSheet(model: ContainerCreateModel(kind: .project), onCommit: {}, onCancel: {})
}
