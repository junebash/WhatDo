// Settings.swift
//
// DO-21: the Settings surface — the home DO-107 named ("coefficient tuning
// belongs to the Settings surface, DO-21") when it stripped the Engage list's
// inline priority-coefficient steppers. This file gives every synced urgency
// knob DO-43 already wired into scoring (`ListFeature/ListModel`'s `scorer`,
// `AppFeature/ActionFieldsModel`'s identically-shaped one) somewhere a human
// can actually see and change it, plus the DO-52 energy-option vocabulary and
// the DO-24 per-device notification-preference toggles
// (`NotificationRescheduling.swift` is what actually reads and acts on them).
// Mirrors
// `TagManagement.swift`'s shape deliberately: one long-lived `@Observable`
// model, immediate (no-draft) writes straight through `SyncEngine.write(_:)`,
// live `@FetchAll` queries feeding a thin view — this is this app's fourth
// surface built on that exact recipe (`ContainerDetail.swift`,
// `ActionFields.swift`, `TagManagement.swift` are the other three).
//
// ## What lives here, and what deliberately doesn't
//
// - **Per-priority coefficients** (`CoefficientRecord`) and the **DO-43
//   term-knob singleton** (`CoefficientConfigRecord`: due/planned-quad/
//   triage/blocking) — both driven by ``CoefficientKnobRow``, one row shape
//   for every knob regardless of which table backs it, so a future DO-43
//   knob is one new ``CoefficientKnobKind`` case, not a hand-rolled SwiftUI
//   block.
// - **Energy options** (DO-52): create / rename / reorder / delete, the
//   `EnergyOption` analogue of `TagManagementView`'s tag list.
// - **Per-tag coefficients are deliberately NOT here.** DO-20's
//   `TagManagementView` already owns that field end-to-end (create, rename,
//   coefficient, delete); duplicating a second editable copy here would give
//   two UIs the same write surface with no reason for either to be the
//   canonical one. This screen instead points at Tags (see
//   `TagCoefficientPointer` below).
// - **Per-type notification toggles are local (`@AppStorage`), NOT synced.**
//   See ``NotificationTogglesSection``'s doc comment for the full reasoning;
//   short version: DO-24 frames delivery as inherently per-device, a synced
//   flag would let one device's opt-out silence a *different* device the
//   user still wants notified on, and the scoping handed to this ticket names
//   every OTHER surface here as a synced-config consumer but never these
//   toggles. Flagged for June: if that reading is wrong, promoting these
//   three flags to a synced singleton is a contained follow-up — it would
//   mirror ``SharedMutations/CoefficientConfig``'s exact shape. DO-24 (landed
//   separately, `NotificationRescheduling.swift`) reads these same three keys
//   (via ``NotificationTogglePreferences/current``, `UserDefaults.standard`
//   live) to decide what to schedule.
//
// ## Clear-to-default's actual semantics (DO-123)
//
// The DO-43 wire shape stores "unset" as a `nil` column
// (`CoefficientConfigRecord`) or an absent row (`CoefficientRecord`), and
// `FieldChange.CoefficientConfigField`'s cases now carry `Double?` (DO-123):
// `nil` is a real, distinct payload meaning "unset," decoded the same as any
// missing-override state on read. ``SettingsModel/resetKnobToDefault(_:)``
// writes that `nil` — never a resolved number — so a knob genuinely reverts
// to "tracks the engine default even if that default is retuned later,"
// rather than pinning today's default value forever. (An earlier version of
// this comment described the pre-DO-123 gap where `resetKnobToDefault`
// literally could not do this; see git history for that account if useful
// context ever resurfaces.) The coefficient-config entity still has no
// delete/tombstone lifecycle — resetting a field is a `setFields` write of
// `nil`, not a delete.
//
// One sync-compat hazard this widening cannot fully close: an app peer built
// before DO-123 has no `Optional` case to decode a `nil` coefficient-config
// payload into, so a Reset mutation minted by a DO-123+ peer will hard-fail
// that older peer's next pull (`PostgresMutationStore.decodePayload`/
// `mutations(since:)` throw `corruptRow`, with no per-row skip) — a stalled
// pull, not merely a missed update. Old (always-non-nil) payloads already in
// a log decode into the new `Double?` cases with no special handling needed;
// only the reverse direction is unsound. See ``SharedMutations/FieldChange/coefficient(_:_:)``'s
// doc. Practical mitigation: every peer must be upgraded past DO-123 before
// any user taps Reset.

import DatabaseClient
import Dependencies
import DesignSystem
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine
import UrgencyEngine

// MARK: - Coefficient knobs

/// Every urgency coefficient this screen can tune, spanning both backing
/// tables (`CoefficientRecord` for ``priority(_:)``, `CoefficientConfigRecord`
/// for the rest) behind one shape — see the file header for why a new DO-43
/// knob only ever needs a new case here.
public enum CoefficientKnobKind: Hashable, Sendable, Identifiable {
  case priority(Priority)
  case due
  case plannedCoefficient
  case plannedBaseBoost
  case plannedGrowthPerDay
  case plannedCap
  case triageModifier
  case blockingMagnitude

  public var id: Self { self }

  /// Sentence-case label, matching ``DesignSystem/PriorityFlag``'s existing
  /// `priority.rawValue.capitalized` convention for the priority case.
  public var title: String {
    switch self {
    case .priority(let priority): return "Priority — \(priority.rawValue.capitalized)"
    case .due: return "Due-date proximity"
    case .plannedCoefficient: return "Planned-date weight"
    case .plannedBaseBoost: return "Planned-date base boost"
    case .plannedGrowthPerDay: return "Planned-date growth per day"
    case .plannedCap: return "Planned-date cap"
    case .triageModifier: return "Inbox / Triage boost"
    case .blockingMagnitude: return "Blocking boost"
    }
  }

  /// The engine's own built-in constant for this knob — the value a row
  /// resolves to while unset, and what ``SettingsModel/resetKnobToDefault(_:)``
  /// writes back (see the file header's "clear-to-default" section for why
  /// that write is a real value, not a true unset).
  public var defaultValue: Double {
    switch self {
    case .priority(let priority): return PriorityTerm.defaultCoefficients[priority] ?? 0
    case .due: return DueDateTerm.defaultCoefficient
    case .plannedCoefficient: return PlannedDateTerm.defaultCoefficient
    case .plannedBaseBoost: return PlannedDateTerm.defaultBaseBoost
    case .plannedGrowthPerDay: return PlannedDateTerm.defaultGrowthPerDayReceded
    case .plannedCap: return PlannedDateTerm.defaultCap
    case .triageModifier: return TriageModifierTerm.defaultCoefficient
    case .blockingMagnitude: return BlockingTerm.defaultCoefficient
    }
  }
}

/// One knob's display row: the resolved value (a synced override merged over
/// ``CoefficientKnobKind/defaultValue``, exactly like
/// `ListFeature/ListModel`'s `scorer` merges the same tables) plus whether
/// that value is actually a user override — the "default" indication DO-21's
/// brief asks for.
public struct CoefficientKnobRow: Identifiable, Equatable, Sendable {
  public var id: CoefficientKnobKind { kind }

  public let kind: CoefficientKnobKind
  public let value: Double
  public let isOverridden: Bool
}

// MARK: - Model

/// DO-21 write intents for every knob this screen owns: per-priority and
/// DO-43 term-knob coefficients, and the DO-52 energy-option vocabulary. One
/// long-lived instance for the app's lifetime — like `TagManagementModel`,
/// every row here is independently live-edited, so there is no single
/// "current selection" to reset.
@MainActor @Observable public final class SettingsModel {
  /// The user-set per-priority urgency multipliers, observed reactively — the
  /// identical bare `@FetchAll` `ListFeature/ListModel` already uses for the
  /// same table.
  @ObservationIgnored @FetchAll public var coefficientRecords: [CoefficientRecord]

  /// The synced DO-43 term-knob singleton, observed reactively. Zero or one
  /// rows — the singleton query ``DatabaseClient/CoefficientConfigRecord/current``.
  @ObservationIgnored @FetchAll(CoefficientConfigRecord.current) public
    var coefficientConfigRecords: [CoefficientConfigRecord]

  /// Live (non-tombstoned) energy options, in display order, observed
  /// reactively.
  @ObservationIgnored @FetchAll(EnergyOptionRecord.live) public var energyOptionRecords:
    [EnergyOptionRecord]

  /// Live (non-tombstoned) actions — fetched solely so ``delete(_:)`` can mint
  /// the ``SharedMutations/ReferenceCascade`` batch that clears every action's
  /// ``SharedModels/Action/energy`` field before tombstoning the option it
  /// names (the energy-option analogue of `TagManagementModel/actionRecords`'
  /// membership-cleanup role). Nothing else on this screen reads it.
  @ObservationIgnored @FetchAll(ActionRecord.live) public var actionRecords: [ActionRecord]

  /// The last local-write failure, surfaced inline (PRD §8.10: never silent,
  /// never thrown to the UI).
  public var errorMessage: String?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init() {}

  /// Force every reactive query to reload synchronously — tests / warm-up,
  /// mirrors `TagManagementModel/load()`.
  public func load() async throws {
    try await $coefficientRecords.load()
    try await $coefficientConfigRecords.load()
    try await $energyOptionRecords.load()
    try await $actionRecords.load()
  }

  // MARK: Coefficient knobs

  /// The four priority-coefficient rows, in ``SharedModels/Priority``'s
  /// declared (least-to-most-urgent) order — a row's absence from
  /// ``coefficientRecords`` is what "unset, showing the engine default" means
  /// for this table (there is no nullable column here, unlike the term-knob
  /// singleton — presence of the row itself is the override flag).
  public var priorityKnobs: [CoefficientKnobRow] {
    Priority.allCases.map { priority in
      let record = coefficientRecords.first { $0.priority == priority }
      let kind = CoefficientKnobKind.priority(priority)
      return CoefficientKnobRow(
        kind: kind,
        value: record?.value ?? kind.defaultValue,
        isOverridden: record != nil
      )
    }
  }

  /// The seven DO-43 term-knob rows, in the same order the ticket's field
  /// list names them.
  public var termKnobs: [CoefficientKnobRow] {
    let config = coefficientConfigRecords.first
    return [
      knobRow(.due, override: config?.dueCoefficient),
      knobRow(.plannedCoefficient, override: config?.plannedCoefficient),
      knobRow(.plannedBaseBoost, override: config?.plannedBaseBoost),
      knobRow(.plannedGrowthPerDay, override: config?.plannedGrowthPerDay),
      knobRow(.plannedCap, override: config?.plannedCap),
      knobRow(.triageModifier, override: config?.triageModifierCoefficient),
      knobRow(.blockingMagnitude, override: config?.blockingMagnitudeCoefficient),
    ]
  }

  private func knobRow(_ kind: CoefficientKnobKind, override: Double?) -> CoefficientKnobRow {
    CoefficientKnobRow(
      kind: kind,
      value: override ?? kind.defaultValue,
      isOverridden: override != nil
    )
  }

  /// Write a new value for `kind` — an optimistic write straight through the
  /// sync engine, routed to whichever mutation actually owns that field
  /// (``SharedMutations/Mutation/setCoefficient(_:to:id:author:timestamp:sequence:)``
  /// for priority, ``SharedMutations/Mutation/setCoefficientConfigFields(_:id:author:timestamp:sequence:)``
  /// for every term knob).
  @discardableResult public func setKnob(_ kind: CoefficientKnobKind, to value: Double) -> Bool {
    switch kind {
    case .priority(let priority): return write(.setCoefficient(priority, to: value))
    case .due: return write(.setCoefficientConfigFields([.dueCoefficient(value)]))
    case .plannedCoefficient:
      return write(.setCoefficientConfigFields([.plannedCoefficient(value)]))
    case .plannedBaseBoost: return write(.setCoefficientConfigFields([.plannedBaseBoost(value)]))
    case .plannedGrowthPerDay:
      return write(.setCoefficientConfigFields([.plannedGrowthPerDay(value)]))
    case .plannedCap: return write(.setCoefficientConfigFields([.plannedCap(value)]))
    case .triageModifier:
      return write(.setCoefficientConfigFields([.triageModifierCoefficient(value)]))
    case .blockingMagnitude:
      return write(.setCoefficientConfigFields([.blockingMagnitudeCoefficient(value)]))
    }
  }

  /// Clear `kind` back to unset (DO-123) — a `nil` write, not
  /// ``CoefficientKnobKind/defaultValue``, so the row reads back
  /// `isOverridden == false` and tracks the engine default even if that
  /// default is retuned later. See the file header's "clear-to-default"
  /// section for the sync-compat boundary this creates.
  @discardableResult public func resetKnobToDefault(_ kind: CoefficientKnobKind) -> Bool {
    let change: FieldChange
    switch kind {
    case .priority(let priority): change = .coefficient(priority, nil)
    case .due: change = .dueCoefficient(nil)
    case .plannedCoefficient: change = .plannedCoefficient(nil)
    case .plannedBaseBoost: change = .plannedBaseBoost(nil)
    case .plannedGrowthPerDay: change = .plannedGrowthPerDay(nil)
    case .plannedCap: change = .plannedCap(nil)
    case .triageModifier: change = .triageModifierCoefficient(nil)
    case .blockingMagnitude: change = .blockingMagnitudeCoefficient(nil)
    }
    return write(.setCoefficientConfigFields([change]))
  }

  // MARK: Energy options (DO-52)

  /// The live energy-option vocabulary, in display order.
  public var energyOptions: [EnergyOption] { energyOptionRecords.map(\.energyOption) }

  /// Create an energy option named `name` at the end of the display order.
  /// Blank/whitespace-only is a no-op, mirroring every other title-like field
  /// in this app. Unlike `TagManagementModel/createTag(named:)` this never
  /// resolve-or-creates against an existing name: energy options are a small,
  /// user-curated set the user is expected to see in full while typing (this
  /// screen lists every one), so a same-named duplicate is the user's own
  /// call to make, not a silent merge on their behalf.
  @discardableResult public func createEnergyOption(named name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let nextIndex = (energyOptionRecords.map(\.sortIndex).max() ?? -1) + 1
    return write(.create(EnergyOption(name: trimmed, sortIndex: nextIndex)))
  }

  /// Write a new name for `optionID`. Blank/whitespace-only is a no-op.
  @discardableResult public func rename(
    _ optionID: SharedUtilities.EntityID<EnergyOption>,
    to name: String
  ) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    return write(.setEnergyOptionFields(optionID, [.energyOptionName(trimmed)]))
  }

  /// Move `optionID` one place earlier in the display order by swapping
  /// `sortIndex` with its immediate predecessor in ``energyOptionRecords``'s
  /// already-sorted order — two independent per-field last-writer-wins
  /// writes, the same discipline every other reorderable field in this app
  /// uses (``SharedModels/EnergyOption/sortIndex``'s own doc comment is
  /// explicit that there is deliberately no bespoke "move" mutation). Returns
  /// `false`, writing nothing, if `optionID` is already first.
  @discardableResult public func moveUp(_ optionID: SharedUtilities.EntityID<EnergyOption>) -> Bool
  { move(optionID, by: -1) }

  /// The mirror of ``moveUp(_:)``, one place later. Returns `false`, writing
  /// nothing, if `optionID` is already last.
  @discardableResult public func moveDown(
    _ optionID: SharedUtilities.EntityID<EnergyOption>
  ) -> Bool { move(optionID, by: 1) }

  /// `ForEach.onMove`-shaped reorder: apply the drag's permutation, keep the
  /// existing `sortIndex` multiset in display order, and write only the rows
  /// whose `sortIndex` actually changed — the same per-field last-writer-wins
  /// discipline as ``moveUp(_:)``/``moveDown(_:)`` (no bespoke "move"
  /// mutation; see ``SharedModels/EnergyOption/sortIndex``), just N rows at
  /// once instead of a single swap. A drag that lands where it started writes
  /// nothing and returns `false`.
  @discardableResult public func moveEnergyOptions(
    fromOffsets source: IndexSet,
    toOffset destination: Int
  ) -> Bool {
    var reordered = energyOptionRecords
    reordered.move(fromOffsets: source, toOffset: destination)
    guard reordered.map(\.id) != energyOptionRecords.map(\.id) else { return false }
    let sortIndexesInDisplayOrder = energyOptionRecords.map(\.sortIndex)
    for (record, sortIndex) in zip(reordered, sortIndexesInDisplayOrder)
    where record.sortIndex != sortIndex {
      let wrote = write(
        .setEnergyOptionFields(
          SharedUtilities.EntityID(rawValue: record.id),
          [.energyOptionSortIndex(sortIndex)]
        )
      )
      guard wrote else { return false }
    }
    return true
  }

  private func move(_ optionID: SharedUtilities.EntityID<EnergyOption>, by offset: Int) -> Bool {
    guard let index = energyOptionRecords.firstIndex(where: { $0.id == optionID.rawValue }) else {
      return false
    }
    let swapIndex = index + offset
    guard energyOptionRecords.indices.contains(swapIndex) else { return false }
    let moved = energyOptionRecords[index]
    let neighbor = energyOptionRecords[swapIndex]
    let movedWrote = write(
      .setEnergyOptionFields(
        SharedUtilities.EntityID(rawValue: moved.id),
        [.energyOptionSortIndex(neighbor.sortIndex)]
      )
    )
    let neighborWrote = write(
      .setEnergyOptionFields(
        SharedUtilities.EntityID(rawValue: neighbor.id),
        [.energyOptionSortIndex(moved.sortIndex)]
      )
    )
    return movedWrote && neighborWrote
  }

  /// Delete `optionID` with DO-113 reference cleanup: every live action whose
  /// ``SharedModels/Action/energy`` names it has that field cleared to `nil`
  /// first, then the option itself is tombstoned — the
  /// ``SharedMutations/ReferenceCascade`` batch, minted against a throwaway
  /// ``SharedMutations/WorldState`` holding just the actions this model already
  /// fetches, exactly as `TagManagementModel/delete(_:)` does for membership
  /// rows.
  ///
  /// The cleanup is not cosmetic: `energy` renders through
  /// `ActionFields.swift`'s inspector Picker, whose only rows are `nil`
  /// ("Not set") and the *live* options — an action left pointing at a deleted
  /// option matches neither, so SwiftUI would show a blank, unlabeled control
  /// rather than the "same as never set" state a bare tombstone would imply.
  /// Clearing the field to `nil` is what actually delivers that "never set"
  /// outcome. Writes go through the same optimistic per-mutation path as
  /// everything else; a failure mid-batch stops and surfaces, leaving the
  /// remaining rows live and retryable.
  @discardableResult public func delete(_ optionID: SharedUtilities.EntityID<EnergyOption>) -> Bool
  {
    var state = WorldState()
    state.actions = Dictionary(
      actionRecords.lazy.map { ($0.action.id, $0.action) },
      uniquingKeysWith: { first, _ in first }
    )
    for mutation in ReferenceCascade.mutations(deletingEnergyOption: optionID, in: state) {
      guard write(mutation) else { return false }
    }
    return true
  }

  @discardableResult private func write(_ mutation: Mutation) -> Bool {
    do {
      try syncEngine.write(mutation)
      errorMessage = nil
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }
}

// MARK: - View

/// The Settings surface: coefficient tuning, energy-option management, a
/// pointer to Tags for per-tag coefficients, and local notification
/// preferences. Hosted two ways (see `App/Sources/WhatDoApp.swift`): as the
/// native macOS `Settings` scene (⌘,), and as a `SidebarDestination.settings`
/// content-column swap so iOS — which has no `Settings` scene — reaches the
/// identical surface through the nav shell every other top-level destination
/// already uses. Deliberately carries no `.frame`/window sizing of its own so
/// it behaves correctly filling either host; the macOS scene sizes its own
/// window.
public struct SettingsView: View {
  var model: SettingsModel

  @State private var newEnergyOptionName = ""
  @FocusState private var newEnergyOptionFieldFocused: Bool

  public init(model: SettingsModel) { self.model = model }

  public var body: some View {
    Form {
      Section("Priority coefficients") {
        ForEach(model.priorityKnobs) { row in CoefficientKnobRowView(row: row, model: model) }
      }
      Section {
        ForEach(model.termKnobs) { row in CoefficientKnobRowView(row: row, model: model) }
      } header: {
        Text("Urgency term knobs")
      } footer: {
        Text(
          "Overrides the urgency engine's built-in defaults (PRD §8.3). \u{201C}Default\u{201D} rows use the engine's placeholder tuning constants pending DO-104's real-data pass."
        ).font(.caption).foregroundStyle(.secondary)
      }
      Section {
        energyOptionRows
        energyOptionCreateRow
      } header: {
        Text("Energy options")
      }
      Section {
        TagCoefficientPointer()
      } header: {
        Text("Tag coefficients")
      }
      NotificationTogglesSection()
      if let errorMessage = model.errorMessage {
        Section { Text(errorMessage).foregroundStyle(.red) }
      }
    }.formStyle(.grouped).navigationTitle("Settings")
  }

  @ViewBuilder private var energyOptionRows: some View {
    let options = model.energyOptions
    if options.isEmpty {
      Text("No energy options yet.").foregroundStyle(.tertiary)
    } else {
      ForEach(options, id: \.id) { option in EnergyOptionRowView(option: option, model: model) }
        .onMove { source, destination in
          model.moveEnergyOptions(fromOffsets: source, toOffset: destination)
        }
    }
  }

  private var energyOptionCreateRow: some View {
    HStack(spacing: DesignTokens.Spacing.space2) {
      TextField("New energy option", text: $newEnergyOptionName).focused(
        $newEnergyOptionFieldFocused
      ).onSubmit(createEnergyOption)
      Button("Add", action: createEnergyOption).disabled(
        newEnergyOptionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      )
    }
  }

  /// Create the drafted energy option and clear the field on success; a
  /// blank/no-op submit leaves the field untouched, mirroring
  /// `TagManagementView.createTag()`.
  private func createEnergyOption() {
    guard model.createEnergyOption(named: newEnergyOptionName) else { return }
    newEnergyOptionName = ""
  }
}

/// One coefficient-knob row shared by both the priority section and the
/// term-knob section: title, a "Default"/"Custom" indicator, an inline
/// value editor (text field + stepper, committed on submit/blur exactly like
/// `TagManagementRowView`'s coefficient editor), and a Reset button enabled
/// only while the knob actually carries a synced override.
private struct CoefficientKnobRowView: View {
  let row: CoefficientKnobRow
  let model: SettingsModel

  @State private var draft: Double
  @FocusState private var valueFocused: Bool

  /// Matches `TagManagementRowView.coefficientStep` — the one step size every
  /// coefficient editor in this app uses, so every stepper feels identical
  /// regardless of which entity it tunes.
  private static let step = 0.5

  init(row: CoefficientKnobRow, model: SettingsModel) {
    self.row = row
    self.model = model
    _draft = State(initialValue: row.value)
  }

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space3) {
      VStack(alignment: .leading, spacing: 2) {
        Text(row.kind.title)
        Text(row.isOverridden ? "Custom" : "Default").font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: DesignTokens.Spacing.space2)
      HStack(spacing: DesignTokens.Spacing.space1) {
        // `labelsHidden`: in a macOS grouped `Form`, a labeled TextField
        // renders its title as a visible leading label — squeezed against the
        // 56pt field it hyphenated to "Val-ue". The title is for
        // accessibility only; the row's own leading text names the knob.
        TextField("Value", value: $draft, format: .number.precision(.fractionLength(0...2)))
          .labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 56)
          .focused($valueFocused).onSubmit(commit).onChange(of: valueFocused) { _, focused in
            if !focused { commit() }
          }
        Stepper(
          "Value stepper",
          onIncrement: { adjust(by: Self.step) },
          onDecrement: { adjust(by: -Self.step) }
        ).labelsHidden().controlSize(.large)
      }
      Button("Reset", action: resetToDefault).buttonStyle(.borderless).disabled(!row.isOverridden)
    }.padding(.vertical, DesignTokens.Spacing.space1)
      // Re-seed the local draft when the underlying knob changes beneath an
      // *unfocused* control. `State(initialValue:)` in `init` seeds `draft`
      // only on first mount — SwiftUI keeps the `@State` storage across the
      // reconstructions this row's stable identity (`row.id`) causes, so a
      // sibling window, a peer device's sync, or a server-confirmed write that
      // moves `row.value` would otherwise leave `draft` (and every `commit`/
      // `adjust` computed off it) stale, silently clobbering that other write
      // on the next Stepper tap. The `!valueFocused` guard is what keeps this
      // from stomping the value the user is actively typing: while the field
      // has focus the draft is theirs, and the reactive refresh waits until
      // they commit or blur.
      .onChange(of: row.value) { _, newValue in if !valueFocused { draft = newValue } }
  }

  private func commit() {
    guard draft != row.value else { return }
    if !model.setKnob(row.kind, to: draft) { draft = row.value }
  }

  /// Deltas are computed off ``draft``, never ``row/value`` — the identical
  /// rapid-tap rationale `TagManagementRowView.adjustCoefficient(by:)`
  /// documents (``row`` only refreshes once the reactive query re-delivers
  /// this tap's own write).
  private func adjust(by delta: Double) {
    let newValue = draft + delta
    if model.setKnob(row.kind, to: newValue) { draft = newValue } else { draft = row.value }
  }

  private func resetToDefault() {
    if model.resetKnobToDefault(row.kind) {
      draft = row.kind.defaultValue
    } else {
      draft = row.value
    }
  }
}

/// One energy-option row: an inline-editable name and a delete affordance
/// behind a confirmation dialog — the energy-option analogue of
/// `TagManagementRowView`. Reordering is the enclosing `ForEach`'s `.onMove`
/// drag, not per-row chevrons (which read as tiny mystery glyphs in the
/// grouped form).
private struct EnergyOptionRowView: View {
  let option: EnergyOption
  let model: SettingsModel

  @State private var nameDraft: String
  @FocusState private var nameFocused: Bool
  @State private var isConfirmingDelete = false

  init(option: EnergyOption, model: SettingsModel) {
    self.option = option
    self.model = model
    _nameDraft = State(initialValue: option.name)
  }

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space2) {
      // `labelsHidden`: in a macOS grouped `Form`, a labeled TextField renders
      // its title as a visible leading label ("Name") with the editable text
      // shoved trailing — the title here is for accessibility only.
      TextField("Name", text: $nameDraft).labelsHidden().textFieldStyle(.plain).focused(
        $nameFocused
      ).onSubmit(commitName).onChange(of: nameFocused) { _, focused in if !focused { commitName() }
      }

      Spacer(minLength: DesignTokens.Spacing.space2)

      Button(role: .destructive) {
        isConfirmingDelete = true
      } label: {
        Image(systemName: "trash")
      }.buttonStyle(.plain).help("Delete \(option.name)").confirmationDialog(
        "Delete \u{201C}\(option.name)\u{201D}?",
        isPresented: $isConfirmingDelete,
        titleVisibility: .visible
      ) {
        Button("Delete", role: .destructive) { model.delete(option.id) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(
          "Actions carrying this energy option will have their energy cleared. This can't be undone."
        )
      }
    }
  }

  private func commitName() {
    guard nameDraft != option.name else { return }
    if !model.rename(option.id, to: nameDraft) { nameDraft = option.name }
  }
}

/// A static pointer to Tags, not a second editable coefficient list — see the
/// file header's "what deliberately doesn't" section for why this screen
/// declines to duplicate `TagManagementView`'s write surface.
private struct TagCoefficientPointer: View {
  var body: some View {
    Text("Per-tag urgency coefficients are managed in Tags (sidebar), not here.").font(.caption)
      .foregroundStyle(.secondary)
  }
}

/// Local, per-device notification opt-in/opt-out flags. `NotificationRescheduling.swift`'s
/// ``NotificationReschedulerModel`` is what actually reads these three keys
/// (via ``NotificationTogglePreferences/current``) and schedules/cancels the
/// system's pending local notifications from them — this view only owns the
/// UI for setting them, per this screen's `@AppStorage`, no-draft, immediate-
/// write recipe (see the file header).
///
/// **Deliberately `@AppStorage` (per device), not a synced mutation** —
/// unlike every other control on this screen. DO-24's own gist frames
/// delivery itself as "per device" (a notification fires ON a specific
/// device); a synced boolean would let one device's opt-out silently silence
/// a *different* device the user still wants notified on, which is the
/// opposite of "per device." The DO-21 brief that scoped this screen also
/// names every OTHER surface here as consuming the newly-synced coefficient
/// config but never mentions these toggles alongside it. Flagged for June in
/// the file header — if synced is actually wanted, promoting these three
/// flags to a singleton entity is a contained follow-up mirroring
/// ``SharedMutations/CoefficientConfig``'s exact shape.
private struct NotificationTogglesSection: View {
  // The three keys are named once, in `NotificationRescheduling.swift`'s
  // `NotificationPreferenceStorageKey`, and referenced here — not
  // re-literaled — so this view and `NotificationTogglePreferences.current`'s
  // read can never drift onto two different strings for the "same" toggle.
  @AppStorage(NotificationPreferenceStorageKey.due) private var dueEnabled = true
  @AppStorage(NotificationPreferenceStorageKey.planned) private var plannedEnabled = true
  @AppStorage(NotificationPreferenceStorageKey.deferDate) private var deferEnabled = true

  var body: some View {
    Section {
      Toggle("Due date reminders", isOn: $dueEnabled)
      Toggle("Planned date reminders", isOn: $plannedEnabled)
      Toggle("Defer date reminders", isOn: $deferEnabled)
    } header: {
      Text("Notifications")
    } footer: {
      Text("Stored on this device only — each device decides for itself whether it notifies.").font(
        .caption
      ).foregroundStyle(.secondary)
    }
  }
}

// MARK: - Previews

#Preview("Settings — populated") {
  let _ = prepareDependencies { try? $0.bootstrapDatabase() }

  SettingsView(model: SettingsModel()).frame(width: 480, height: 640)
}

#Preview("Settings — empty energy options") {
  let _ = prepareDependencies { try? $0.bootstrapDatabase() }

  SettingsView(model: SettingsModel()).frame(width: 480, height: 640)
}
