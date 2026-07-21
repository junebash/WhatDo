// ListFeature
//
// The bare "engage list" surface of the vertical slice (PRD §8.11) — a plain
// SwiftUI `List`, still mostly *not* the design-system UI (that full rebuild
// is DO-107's job). It proves the loop is observable from the top: a
// locally-minted action shows up immediately, urgency-sorted; a user-set
// coefficient reorders the list; and "Sync now" drives the ``SyncEngine``
// round-trip.
//
// ``ListModel`` is an `@Observable` model that reads the materialized store
// reactively (`@FetchAll` over ``DatabaseClient``'s ``ActionRecord`` /
// ``CoefficientRecord`` / ``ProjectRecord`` tables) and routes every write
// through the ``SyncEngine`` as an optimistic mutation. Ranking is delegated to
// the pure ``UrgencyEngine``, recomputed from the fetched inputs plus `now` —
// never a stored order (PRD Cornerstone 1). Everything is resolved via
// `swift-dependencies`, so the same model runs live, in tests, and in previews.
// DO-95 adds a second engage gate alongside urgency ranking: an action is
// visible only if every project in its containment chain is Active (see
// ``isEngageEligible(_:projectsByID:)``, below ``ListModel``).
//
// DO-98 adopts exactly one ``DesignSystem`` component here — ``ActionRow``'s
// urgency readout is a real ``UrgencyScore`` rather than a plain `Text` — as
// this ticket's required "at least one real surface," kept deliberately
// narrow so DO-107's later full rebuild has a clean surface to work from
// rather than a partially-restyled one.

import ApiClient
import DatabaseClient
import Dependencies
import DesignSystem
import Foundation
import SQLiteData
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine
import UrgencyEngine

// MARK: - Model

/// The observable model behind the engage list. Holds the text-field draft and
/// the last sync summary as observed state; reads actions and coefficients
/// reactively from the local store; and exposes add / set-priority / complete /
/// set-coefficient / sync intents that all go through the ``SyncEngine``.
@MainActor @Observable public final class ListModel {
  /// Live (non-tombstoned) actions, observed reactively from the local store.
  /// `@ObservationIgnored` because the `@FetchAll` wrapper drives its own
  /// observation; the `@Observable` macro must not also wrap the stored value.
  @ObservationIgnored @FetchAll(ActionRecord.live) public var actionRecords: [ActionRecord]

  /// The user-set per-priority urgency multipliers, observed reactively.
  @ObservationIgnored @FetchAll public var coefficientRecords: [CoefficientRecord]

  /// Live (non-tombstoned) projects, observed reactively — consulted by
  /// ``engageActions`` for the DO-95 on-hold gate (§8.4): an action files
  /// under a project, not just an area, so admitting it to engage requires
  /// knowing that project's (and its ancestors') status.
  @ObservationIgnored @FetchAll(ProjectRecord.live) public var projectRecords: [ProjectRecord]

  /// The add-task text field's current contents.
  public var newActionTitle: String = ""

  /// A short, non-blocking summary of the last ``syncNow()`` pass (PRD §8.10:
  /// rejects are surfaced, never silent), or `nil` before the first sync.
  public var syncSummary: String?

  /// The last local-write failure, if any, surfaced non-blockingly.
  public var lastErrorMessage: String?

  /// The time of the last ``syncNow()`` pass that completed without a
  /// transport error (a server-side rejection still counts as "completed" —
  /// only a thrown error leaves this untouched). Unlike ``syncSummary``, this
  /// never auto-clears, so it is the field a *persistent* sync-status
  /// indicator (as opposed to a transient banner) should read.
  public private(set) var lastSyncedAt: Date?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine
  @ObservationIgnored @Dependency(\.date) private var date
  @ObservationIgnored @Dependency(\.continuousClock) private var clock

  /// The in-flight debounced auto-sync, if any. Each local write cancels and
  /// reschedules it, so a burst of rapid edits coalesces into a single sync
  /// pass rather than one round-trip per keystroke. `internal` (not `private`)
  /// only so tests can await the scheduled pass deterministically.
  @ObservationIgnored var pendingAutoSync: Task<Void, Never>?

  /// How long to wait after the last local write before auto-syncing. Long
  /// enough that rapid edits coalesce, short enough to feel automatic.
  private static let autoSyncDebounce: Duration = .seconds(2)

  /// The in-flight success-banner auto-dismiss, if any. A *success* summary
  /// fades on its own after ``successBannerDuration``; error / rollback
  /// summaries have no such task and linger until the user dismisses them
  /// (PRD §8.10: a reject is surfaced, never silently dropped).
  @ObservationIgnored var pendingSummaryDismiss: Task<Void, Never>?

  /// How long a success summary stays up before fading on its own — long
  /// enough to read, short enough not to nag.
  private static let successBannerDuration: Duration = .seconds(4)

  public init() {}

  // MARK: Derived state

  /// The engage list: live, still-open actions sorted by descending urgency,
  /// recomputed fresh from `now` and the current coefficients. Completed and
  /// cancelled actions drop out (they are terminal — PRD §8.4), and so does
  /// any action whose containment chain passes through a non-Active project
  /// (DO-95 — see ``isEngageEligible(_:projectsByID:)``).
  public var engageActions: [Action] {
    let projectsByID = Dictionary(
      projectRecords.lazy.map { ($0.id, $0.project) },
      uniquingKeysWith: { first, _ in first }
    )
    return actionRecords.lazy
      .map(\.action)
      .filter { isEngageEligible($0, projectsByID: projectsByID) }
      .sortedByUrgency(now: date.now, scorer: scorer)
  }

  /// This action's total urgency at `now`, using the user's current
  /// coefficients — the number shown next to each row.
  public func urgency(for action: Action) -> Double { scorer.score(for: action, now: date.now) }

  /// The coefficient the user has set for `priority`, or the engine default if
  /// none has been set yet.
  public func coefficient(for priority: Priority) -> Double { priorityCoefficients[priority] ?? 0 }

  /// The urgency scorer built from the user's current coefficients, falling back
  /// to the engine defaults for any level the user hasn't tuned.
  private var scorer: UrgencyScorer {
    .standard(priority: PriorityTerm(coefficients: priorityCoefficients))
  }

  private var priorityCoefficients: [Priority: Double] {
    var result = PriorityTerm.defaultCoefficients
    for record in coefficientRecords { result[record.priority] = record.value }
    return result
  }

  // MARK: Intents

  /// Capture the drafted title as a new action and clear the field. Blank /
  /// whitespace-only titles are ignored.
  ///
  /// Capture lands the action in Triage (PRD §8.4: `Triage` via capture), the
  /// only category in which an action may be parentless — the MVP capture field
  /// has no parent picker yet, and the §8.1 containment invariant forbids a
  /// parentless non-Triage action. Triage items still appear in the engage list
  /// (only Done/Cancelled drop out), so capture stays immediately visible.
  public func addAction() {
    let title = newActionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    write(.create(Action(title: title)))
    newActionTitle = ""
  }

  /// Set an action's priority level (a coefficient source, so this can reorder
  /// the list).
  public func setPriority(_ priority: Priority, for action: Action) {
    write(.setActionFields(action.id, [.priority(priority)]))
  }

  /// Mark an action done so it drops out of the engage list.
  public func complete(_ action: Action) { write(.setActionFields(action.id, [.status(.done)])) }

  /// Tombstone an action so it drops out of the engage list for good. Routed
  /// through the same optimistic-write path as every other change, so the
  /// delete syncs (and rolls back on a server reject) like any mutation.
  public func delete(_ action: Action) { write(.deleteAction(action.id)) }

  /// Set the urgency multiplier the user assigns to a priority level — the knob
  /// that makes reordering visible.
  public func setCoefficient(_ priority: Priority, to value: Double) {
    write(.setCoefficient(priority, to: value))
  }

  /// Manually drive one ``SyncEngine`` round-trip (push, pull, roll back any
  /// rejects) and record a short summary. Never throws to the caller. Also
  /// cancels any pending debounced auto-sync, since this pass subsumes it.
  public func syncNow() async {
    pendingAutoSync?.cancel()
    do {
      let outcome = try await syncEngine.sync()
      lastSyncedAt = date.now
      if let rejection = outcome.rejectionMessage {
        setSyncSummary(rejection, autoDismiss: false)
      } else {
        setSyncSummary(
          "Synced — \(outcome.accepted) pushed, \(outcome.pulled) pulled.", autoDismiss: true)
      }
    } catch { setSyncSummary("Sync failed: \(error.localizedDescription)", autoDismiss: false) }
  }

  /// Clear any surfaced sync summary and cancel a pending auto-dismiss — the
  /// user tapping "Dismiss" on the banner.
  public func dismissSyncSummary() {
    pendingSummaryDismiss?.cancel()
    syncSummary = nil
  }

  /// Force the reactive queries to reload synchronously — for tests and
  /// previews that assert on state right after a write, without waiting on the
  /// observation scheduler.
  public func load() async throws {
    try await $actionRecords.load()
    try await $coefficientRecords.load()
    try await $projectRecords.load()
  }

  /// Apply a locally-minted mutation optimistically through the sync engine,
  /// surfacing (rather than throwing) any failure. On success, (re)arm the
  /// debounced auto-sync so the change reaches the server without the user
  /// having to reach for "Sync now".
  private func write(_ mutation: Mutation) {
    do {
      try syncEngine.write(mutation)
      lastErrorMessage = nil
      scheduleAutoSync()
    } catch { lastErrorMessage = error.localizedDescription }
  }

  /// Cancel any pending auto-sync and schedule a fresh one one debounce interval
  /// out. Rapid successive writes each cancel the prior task, so only the last
  /// one survives to fire — coalescing a burst into a single sync pass.
  private func scheduleAutoSync() {
    pendingAutoSync?.cancel()
    pendingAutoSync = Task { [weak self, clock] in
      // A newer write cancels this sleep before the interval elapses; a
      // cancelled sleep throws, so we simply bail without syncing.
      guard (try? await clock.sleep(for: Self.autoSyncDebounce)) != nil else { return }
      // Hand off before syncing: `syncNow` cancels `pendingAutoSync`, and at
      // this point that is *this* task — cancelling it here would poison the
      // in-flight network request with cooperative cancellation.
      self?.pendingAutoSync = nil
      await self?.syncNow()
    }
  }

  /// Surface `message` as the sync summary, replacing any prior one. A success
  /// summary (`autoDismiss`) schedules its own fade one ``successBannerDuration``
  /// out; an error / rollback summary does not, so it lingers until dismissed.
  /// Either way we first cancel any prior fade so a fresh error can't be wiped
  /// by the previous success's timer.
  private func setSyncSummary(_ message: String, autoDismiss: Bool) {
    pendingSummaryDismiss?.cancel()
    syncSummary = message
    guard autoDismiss else { return }
    pendingSummaryDismiss = Task { [weak self, clock] in
      // A newer summary cancels this sleep; a cancelled sleep throws, so we
      // bail without clearing what replaced us.
      guard (try? await clock.sleep(for: Self.successBannerDuration)) != nil else { return }
      self?.syncSummary = nil
    }
  }
}

/// Whether `action` is admitted to the engage list given the live project set
/// (DO-95, PRD §8.4). Two gates: the action's own status must be non-terminal,
/// and **every `Project` ancestor in its containment chain must be Active** — an
/// On Hold or terminal (Done/Cancelled) project hides its actions, transitively
/// through sub-projects. Actions filed directly under an Area, or still in
/// Triage (no parent), have no project gate and stay visible.
///
/// A parent project that is missing from `projectsByID` (tombstoned, or not yet
/// synced to this device) gates the action **out** — we surface an action only
/// when its whole project chain is confirmed Active, never on an unverifiable
/// parent. The `visited` set defends against a malformed containment cycle
/// (the DAG forbids cycles, but a bad local state must not hang the list).
private func isEngageEligible(_ action: Action, projectsByID: [UUID: Project]) -> Bool {
  guard action.status != .done, action.status != .cancelled else { return false }

  var next: ActionParent? = action.parent
  var visited: Set<UUID> = []
  while let parent = next {
    switch parent {
    case .area: return true  // reached an area; no project above gates
    case .project(let projectID):
      let raw = projectID.rawValue
      guard visited.insert(raw).inserted else { return false }  // cycle guard
      guard let project = projectsByID[raw] else { return false }  // vanished/held/unsynced
      guard project.status == .active else { return false }  // On Hold / terminal
      next = project.parent.map(ActionParent.init)  // ascend one level
    }
  }
  return true  // nil parent (Triage) — visible
}

/// `ProjectParent` and `ActionParent` are structurally identical
/// (`project(EntityID)` / `area(EntityID)`); this lifts a project's parent into the walk's
/// `ActionParent` cursor so one loop ascends both action→project and
/// project→project edges. File-private: a presentation-layer convenience, not a
/// domain type — `SharedModels` intentionally keeps the two parents distinct.
extension ActionParent {
  fileprivate init(_ projectParent: ProjectParent) {
    switch projectParent {
    case .project(let id): self = .project(id)
    case .area(let id): self = .area(id)
    }
  }
}

// MARK: - View

/// The plain SwiftUI engage list: add a task, see titles + live urgency, tune a
/// per-priority coefficient to reorder, and sync manually.
public struct ListView: View {
  @State private var model: ListModel
  @Binding private var selection: SharedUtilities.EntityID<Action>?

  /// `selection` defaults to `.constant(nil)` so previews and any bare-
  /// construction test keep working unchanged (DO-94): only `AppFeature`'s
  /// composition root passes a real binding, threading it to
  /// ``AppFeature/AppModel/selectedActionID`` so a row click drives the
  /// inline fields panel.
  public init(
    model: ListModel = ListModel(), selection: Binding<SharedUtilities.EntityID<Action>?> = .constant(nil)
  ) {
    _model = State(wrappedValue: model)
    _selection = selection
  }

  public var body: some View {
    List(selection: $selection) {
      Section("Add a task") {
        HStack {
          TextField("New task", text: $model.newActionTitle).textFieldStyle(.roundedBorder).onSubmit
          { model.addAction() }
          Button("Add") { model.addAction() }.disabled(
            model.newActionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }

      Section("Engage — urgency sorted") {
        if model.engageActions.isEmpty {
          ContentUnavailableView(
            "Nothing to engage", systemImage: "checkmark.circle",
            description: Text("Add a task above and it shows up here, urgency-sorted."))
        }
        ForEach(model.engageActions) { action in
          ActionRow(
            action: action, urgency: model.urgency(for: action),
            onSetPriority: { model.setPriority($0, for: action) },
            onComplete: { model.complete(action) }, onDelete: { model.delete(action) }
          ).tag(action.id)
        }.onDelete { indexSet in for index in indexSet { model.delete(model.engageActions[index]) }
        }
      }

      Section("Priority coefficients") {
        ForEach(Priority.allCases, id: \.self) { priority in
          Stepper(
            value: Binding(
              get: { model.coefficient(for: priority) },
              set: { model.setCoefficient(priority, to: $0) }), in: 0...100, step: 1
          ) {
            LabeledContent(
              priority.rawValue.capitalized, value: model.coefficient(for: priority),
              format: urgencyFormat)
          }
        }
      }

      if let summary = model.syncSummary {
        Section {
          HStack {
            Text(summary).font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Dismiss") { model.dismissSyncSummary() }.buttonStyle(.borderless)
          }
        }
      }

      // A local write that the store refuses (e.g. completing a parentless
      // Triage action, §8.1) is surfaced here, never silently dropped
      // (PRD §8.10). Rendered distinctly from the sync summary and lingering
      // until dismissed, since a reject is not self-correcting.
      if let error = model.lastErrorMessage {
        Section {
          HStack {
            Text(error).font(.callout).foregroundStyle(.red)
            Spacer()
            Button("Dismiss") { model.lastErrorMessage = nil }.buttonStyle(.borderless)
          }
        }
      }
    }.toolbar { Button("Sync now") { Task { await model.syncNow() } } }
  }
}

/// One engage-list row: title, its live urgency, a priority picker (a coefficient
/// source, so changing it can reorder the list), and a complete button.
private struct ActionRow: View {
  let action: Action
  let urgency: Double
  let onSetPriority: (Priority) -> Void
  let onComplete: () -> Void
  let onDelete: () -> Void

  // The picker reads straight from `action.priority` and writes through
  // `onSetPriority` — no local @State mirror. A cached copy would go stale when
  // the priority changes externally (sync pull, optimistic-write rollback),
  // leaving the picker showing a value the model no longer holds. Because the
  // getter tracks the model directly, SwiftUI only writes the binding on an
  // actual user selection, so `onSetPriority` fires exactly once per pick.
  private var priority: Binding<Priority> {
    Binding(get: { action.priority }, set: { onSetPriority($0) })
  }

  var body: some View {
    HStack {
      Text(action.title)
      Spacer()
      // DO-98: the design-tokens engage row shows a right-aligned, heat-
      // colored UrgencyScore rather than a plain number — see
      // `DesignSystem/UrgencyScore.swift`. `provisionalScore` buckets this
      // slice's raw score into a heat color with the module's documented
      // placeholder thresholds (real, coefficient-aware thresholds are a
      // later ticket); the number itself is still the exact score.
      UrgencyScore(provisionalScore: urgency)
      Picker("Priority", selection: priority) {
        ForEach(Priority.allCases, id: \.self) { priority in
          Text(priority.rawValue.capitalized).tag(priority)
        }
      }.labelsHidden().fixedSize()
      Button(action: onComplete) { Image(systemName: "checkmark.circle") }.buttonStyle(.borderless)
        .help("Complete")
    }.contextMenu {
      Button("Complete", systemImage: "checkmark.circle", action: onComplete)
      Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
    }
  }
}

/// The consistent way to show an urgency / coefficient number: one decimal place
/// and no grouping separators, so a big value reads "urgency 1234.5", never
/// "1,234.5" (PRD §8.11 shows a plain, compact number). A concrete (not generic)
/// value so it drops straight into a string interpolation's `format:` slot.
private let urgencyFormat = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
  .grouping(.never)

// MARK: - Previews

#Preview("Engage list") {
  let _ = prepareDependencies {
    try? $0.bootstrapDatabase()
    // In-memory sync so "Sync now" completes without a server.
    $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
    try? $0.defaultDatabase.write { db in
      for action in [
        Action(title: "Refactor the sync engine", status: .toDo, priority: .high),
        Action(title: "Reply to the design handoff", status: .toDo, priority: .medium),
        Action(title: "Water the plants", status: .toDo, priority: .low),
      ] { try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
    }
  }

  ListView().frame(width: 480, height: 640)
}
