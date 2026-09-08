import Foundation
import SharedModels
import SharedUtilities
import Tagged
import ViewSpec

/// A single per-field write: one field key set to one new value.
///
/// This is the payload the ``Operation/setFields(_:)`` op kind carries. Modeling
/// each write as a typed case (rather than a stringly-typed `[String: Any]`) is
/// what makes per-field last-writer-wins both type-safe and replayable: the
/// server can track a winning writer per ``fieldKey`` without ever decoding a
/// value into `Any`, and the client can apply a change to a materialized value
/// with no casting.
///
/// The cases span every entity kind the log touches (PRD §8.11): the
/// ``SharedModels/Action`` fields, the per-priority coefficient that lives on
/// the ``EntityKind/coefficientConfig`` entity, and the
/// ``SharedModels/Project``/``SharedModels/Area`` fields. A change is only
/// meaningful against the matching ``EntityKind``; the ``Mutation`` factory
/// methods pair them correctly.
///
/// ## One typed case per (kind, field), not one shared case per field
///
/// Fields that different kinds happen to share a name for — `title`, `status`,
/// `parent`, the dates — get a **distinct, kind-prefixed case** each
/// (`projectStatus`, `areaStatus`, …) rather than one reused case. Two reasons:
/// the payload types genuinely differ (an action's ``ActionStatusCategory`` is
/// not a project's ``ProjectStatusCategory``; a project's ``ProjectParent`` is
/// not an area's ``SharedModels/Area/parent`` `EntityID<Area>?`), so a single case
/// couldn't stay fully typed; and a distinct case lets each fold's `switch`
/// route a write to the one projection that owns it with no ambiguity.
///
/// Note this is orthogonal to ``fieldKey``: the *keys* can safely collide
/// across kinds today (both `.title` and `.projectTitle` key `"title"`)
/// simply because nothing yet resolves last-writer-wins *by* `fieldKey` —
/// `Mutation`'s own fold is keyed by full `FieldChange` case, not by the
/// string. The production readers of `fieldKey` are duplicate detection
/// *within* one batch (`MutationValidation.malformedReason`, FU-11 — safe
/// because a batch is kind-homogeneous by the time keys are compared) and
/// this repo's tests. It is **not** true that different kinds have disjoint
/// ids: `Mutation.convertToProject`/`.convertToAction` (see `Mutation.swift`)
/// convert an entity in place under its existing id, so one UUID can carry an
/// action-era `.title` write and a project-era `.projectTitle` write, both
/// keyed `"title"`. That's harmless *now* because no fold resolves LWW by
/// `fieldKey`. If per-`fieldKey` last-writer-wins is ever implemented, the
/// keys must be namespaced per kind (e.g. `"title"` vs `"project.title"` vs
/// `"area.title"`) so a same-id convert can't let a stale action-era write
/// clobber, or be clobbered by, a project-era one.
public enum FieldChange: Codable, Sendable, Equatable, Hashable {
  /// Set an action's title.
  case title(String)

  /// Set (or clear) an action's notes.
  case notes(String?)

  /// Set an action's lifecycle category.
  case status(ActionStatusCategory)

  /// Set an action's priority level.
  case priority(Priority)

  /// Set (or clear) an action's parent container.
  case parent(ActionParent?)

  /// Set (or clear) an action's hard deadline.
  case dueDate(Date?)

  /// Set (or clear) an action's available/defer date.
  case deferDate(Date?)

  /// Set (or clear) an action's soft "do this when" date.
  case plannedDate(Date?)

  /// Set (or clear) an action's estimated effort, in seconds (DO-83).
  case timeAvailable(Int?)

  /// Set (or clear) the energy option an action is tagged with (DO-52).
  case energy(EntityID<EnergyOption>?)

  /// Set (or, at `nil`, clear back to unset) the urgency multiplier the user
  /// assigned to a priority level. Lives on the coefficient-config entity,
  /// keyed per priority so each level is its own independently last-written
  /// field.
  ///
  /// `nil` is a real, distinct payload (DO-123) — not merely "no value was
  /// provided" — that a Settings "Reset" write mints to fall back through to
  /// the ``UrgencyEngine`` default at read time, as opposed to pinning that
  /// default's current numeric value forever. Old-shaped (always-non-nil)
  /// payloads already stored in a mutation log decode into this case
  /// unchanged — a present JSON number decodes fine into an
  /// `Optional<Double>`. The reverse is not guaranteed: a payload that
  /// actually carries `nil` cannot be decoded by any peer running before
  /// this case widened — see DO-123 for the accepted compat boundary this
  /// creates (all peers must be on DO-123+ before any Reset is tapped).
  case coefficient(Priority, Double?)

  /// Set (or clear) the ``UrgencyEngine/DueDateTerm`` coefficient (DO-43).
  /// Lives on the coefficient-config entity, mirroring ``coefficient(_:_:)``
  /// but with no per-priority key — there is exactly one due-date
  /// coefficient. See ``coefficient(_:_:)``'s doc for what `nil` means and
  /// its sync-compat hazard.
  case dueCoefficient(Double?)

  /// Set (or clear) the ``UrgencyEngine/PlannedDateTerm`` coefficient
  /// (DO-43). See ``coefficient(_:_:)``'s doc for what `nil` means.
  case plannedCoefficient(Double?)

  /// Set (or clear) the ``UrgencyEngine/PlannedDateTerm`` base boost — the
  /// magnitude a planned date acquires the instant it recedes into the past
  /// unfulfilled (DO-43). See ``coefficient(_:_:)``'s doc for what `nil`
  /// means.
  case plannedBaseBoost(Double?)

  /// Set (or clear) the ``UrgencyEngine/PlannedDateTerm`` per-day growth rate
  /// applied while a planned date keeps receding into the past unfulfilled
  /// (DO-43). See ``coefficient(_:_:)``'s doc for what `nil` means.
  case plannedGrowthPerDay(Double?)

  /// Set (or clear) the ``UrgencyEngine/PlannedDateTerm`` cap — the ceiling
  /// the receded-magnitude growth never exceeds (DO-43). See
  /// ``coefficient(_:_:)``'s doc for what `nil` means.
  case plannedCap(Double?)

  /// Set (or clear) the ``UrgencyEngine/TriageModifierTerm`` coefficient —
  /// the flat boost an unprocessed Triage capture carries (DO-43). See
  /// ``coefficient(_:_:)``'s doc for what `nil` means.
  case triageModifierCoefficient(Double?)

  /// Set (or clear) the ``UrgencyEngine/BlockingTerm`` coefficient: how
  /// strongly being the blocker in a live ``SharedModels/BlocksLink`` raises
  /// the blocking entity's urgency (DO-43, wired to the term by the DO-43
  /// UrgencyEngine-wiring follow-up — see ``ListFeature/ListModel``/
  /// ``AppFeature/ActionFieldsModel``'s `scorer`). See ``coefficient(_:_:)``'s
  /// doc for what `nil` means.
  case blockingMagnitudeCoefficient(Double?)

  /// Set a project's title.
  case projectTitle(String)

  /// Set (or clear) a project's notes.
  case projectNotes(String?)

  /// Set a project's lifecycle category.
  case projectStatus(ProjectStatusCategory)

  /// Set (or clear) a project's parent container (a project or an area).
  case projectParent(ProjectParent?)

  /// Set (or clear) a project's hard deadline.
  case projectDueDate(Date?)

  /// Set (or clear) a project's available/defer date.
  case projectDeferDate(Date?)

  /// Set (or clear) a project's soft "do this when" date.
  case projectPlannedDate(Date?)

  /// Set (or clear) a project's specific-node urgency coefficient (DO-85).
  case projectUrgencyCoefficient(Double?)

  /// Replace a project's flat review checklist (DO-27). The whole list is one
  /// atomically-replaced field (last-writer-wins on the list, not per item),
  /// mirroring ``presetView(_:)``'s "replace atomically" discipline.
  case projectReviewChecklist([String])

  /// Set (or clear) a project's review frequency (DO-27).
  case projectReviewFrequency(ReviewFrequency?)

  /// Set (or clear) a project's next-review date (DO-27). Marking a project
  /// reviewed writes this — advanced by its frequency, or cleared for a one-off.
  case projectReviewDate(Date?)

  /// Set an area's title.
  case areaTitle(String)

  /// Set (or clear) an area's notes.
  case areaNotes(String?)

  /// Set an area's lifecycle category.
  case areaStatus(AreaStatusCategory)

  /// Set (or clear) an area's parent area. Areas nest only under other areas
  /// (PRD §8.1), so the payload is a plain `EntityID<Area>?` rather than a parent enum.
  case areaParent(EntityID<Area>?)

  /// Set (or clear) an area's specific-node urgency coefficient (DO-85) — the
  /// area analogue of ``projectUrgencyCoefficient``.
  case areaUrgencyCoefficient(Double?)

  /// Replace an area's flat review checklist (DO-27) — the area analogue of
  /// ``projectReviewChecklist(_:)``.
  case areaReviewChecklist([String])

  /// Set (or clear) an area's review frequency (DO-27) — the area analogue of
  /// ``projectReviewFrequency(_:)``.
  case areaReviewFrequency(ReviewFrequency?)

  /// Set (or clear) an area's next-review date (DO-27) — the area analogue of
  /// ``projectReviewDate(_:)``.
  case areaReviewDate(Date?)

  /// Set a tag's name (DO-53).
  case tagName(String)

  /// Set a tag's per-tag urgency coefficient (DO-53).
  case tagCoefficient(Double)

  /// Set an energy option's name (DO-52).
  case energyOptionName(String)

  /// Set an energy option's display-order index (DO-52).
  case energyOptionSortIndex(Int)

  /// Set a preset's display name (DO-35).
  case presetName(String)

  /// Re-point a preset at a different ``ViewSpec/ViewSpec`` (DO-35) — the
  /// whole spec is replaced atomically as one field, not decomposed into
  /// per-sub-field writes, since a preset's `view` is edited as a working
  /// copy and only reified back on save (see ``ViewSpec/Preset``'s doc).
  case presetView(ViewSpec)

  /// Set a preset's pill/list display-order index (DO-35).
  case presetSortIndex(Int)

  /// A stable string key naming the field this change writes.
  ///
  /// This is the granularity at which last-writer-wins resolves: two mutations
  /// that write the *same* `fieldKey` conflict; two that write different keys
  /// commute. Per-priority coefficients get distinct keys so setting `.high`
  /// never clobbers `.low`. The strings are stable wire/storage identifiers.
  public var fieldKey: String {
    switch self {
    case .title: return "title"
    case .notes: return "notes"
    case .status: return "status"
    case .priority: return "priority"
    case .parent: return "parent"
    case .dueDate: return "dueDate"
    case .deferDate: return "deferDate"
    case .plannedDate: return "plannedDate"
    case .timeAvailable: return "timeAvailable"
    case .energy: return "energy"
    case .coefficient(let priority, _): return "coefficient.\(priority.rawValue)"
    case .dueCoefficient: return "dueCoefficient"
    case .plannedCoefficient: return "plannedCoefficient"
    case .plannedBaseBoost: return "plannedBaseBoost"
    case .plannedGrowthPerDay: return "plannedGrowthPerDay"
    case .plannedCap: return "plannedCap"
    case .triageModifierCoefficient: return "triageModifierCoefficient"
    case .blockingMagnitudeCoefficient: return "blockingMagnitudeCoefficient"
    case .projectTitle: return "title"
    case .projectNotes: return "notes"
    case .projectStatus: return "status"
    case .projectParent: return "parent"
    case .projectDueDate: return "dueDate"
    case .projectDeferDate: return "deferDate"
    case .projectPlannedDate: return "plannedDate"
    case .projectUrgencyCoefficient: return "urgencyCoefficient"
    case .projectReviewChecklist: return "reviewChecklist"
    case .projectReviewFrequency: return "reviewFrequency"
    case .projectReviewDate: return "reviewDate"
    case .areaTitle: return "title"
    case .areaNotes: return "notes"
    case .areaStatus: return "status"
    case .areaParent: return "parent"
    case .areaUrgencyCoefficient: return "urgencyCoefficient"
    case .areaReviewChecklist: return "reviewChecklist"
    case .areaReviewFrequency: return "reviewFrequency"
    case .areaReviewDate: return "reviewDate"
    case .tagName: return "name"
    case .tagCoefficient: return "coefficient"
    case .energyOptionName: return "name"
    case .energyOptionSortIndex: return "sortIndex"
    case .presetName: return "name"
    case .presetView: return "view"
    case .presetSortIndex: return "sortIndex"
    }
  }
}

// MARK: - Routing projection

/// `FieldChange` deliberately has two representations. The flat cases above
/// are the **wire and construction shape**: they are what `Codable` encodes
/// into the mutation log and outboxes, so they must never change spelling.
/// ``FieldChange/routed`` is the **routing shape**: an in-memory projection
/// that groups the same writes per owning kind, so each fold's per-kind
/// applier can switch exhaustively over *only its own* fields — no
/// "unreachable foreign-kind" arms that would silently swallow a mispaired
/// write. The nested field enums are deliberately **not** `Codable`, so
/// nothing can ever serialize the projection and drift the wire format.
extension FieldChange {
  /// An action-owned field write, unwrapped from its flat wire case.
  public enum ActionField: Sendable, Equatable, Hashable {
    case title(String)
    case notes(String?)
    case status(ActionStatusCategory)
    case priority(Priority)
    case parent(ActionParent?)
    case dueDate(Date?)
    case deferDate(Date?)
    case plannedDate(Date?)
    case timeAvailable(Int?)
    case energy(EntityID<EnergyOption>?)
  }

  /// A project-owned field write, unwrapped from its flat wire case.
  public enum ProjectField: Sendable, Equatable, Hashable {
    case title(String)
    case notes(String?)
    case status(ProjectStatusCategory)
    case parent(ProjectParent?)
    case dueDate(Date?)
    case deferDate(Date?)
    case plannedDate(Date?)
    case urgencyCoefficient(Double?)
    case reviewChecklist([String])
    case reviewFrequency(ReviewFrequency?)
    case reviewDate(Date?)
  }

  /// An area-owned field write, unwrapped from its flat wire case.
  public enum AreaField: Sendable, Equatable, Hashable {
    case title(String)
    case notes(String?)
    case status(AreaStatusCategory)
    case parent(EntityID<Area>?)
    case urgencyCoefficient(Double?)
    case reviewChecklist([String])
    case reviewFrequency(ReviewFrequency?)
    case reviewDate(Date?)
  }

  /// A tag-owned field write, unwrapped from its flat wire case (DO-53).
  public enum TagField: Sendable, Equatable, Hashable {
    case name(String)
    case coefficient(Double)
  }

  /// An energy-option-owned field write, unwrapped from its flat wire case
  /// (DO-52).
  public enum EnergyOptionField: Sendable, Equatable, Hashable {
    case name(String)
    case sortIndex(Int)
  }

  /// A coefficient-config-owned field write, unwrapped from its flat wire case
  /// (DO-43). Every case here writes one independently last-writer-wins field
  /// on the single, well-known-id coefficient-config entity (see
  /// ``SharedMutations/CoefficientConfig``); ``priority`` is further keyed by
  /// ``SharedModels/Priority`` (mirroring ``TagField``/``AreaField``'s
  /// per-kind grouping), the rest are singletons.
  public enum CoefficientConfigField: Sendable, Equatable, Hashable {
    case priority(Priority, Double?)
    case due(Double?)
    case plannedCoefficient(Double?)
    case plannedBaseBoost(Double?)
    case plannedGrowthPerDay(Double?)
    case plannedCap(Double?)
    case triageModifier(Double?)
    /// See ``FieldChange/blockingMagnitudeCoefficient(_:)``.
    case blockingMagnitude(Double?)
  }

  /// A preset-owned field write, unwrapped from its flat wire case (DO-35).
  public enum PresetField: Sendable, Equatable, Hashable {
    case name(String)
    case view(ViewSpec)
    case sortIndex(Int)
  }

  /// A field write grouped by the kind that owns it.
  public enum Routed: Sendable {
    case action(ActionField)
    case project(ProjectField)
    case area(AreaField)
    case tag(TagField)
    case energyOption(EnergyOptionField)
    case coefficientConfig(CoefficientConfigField)
    case preset(PresetField)

    /// The one ``EntityKind`` this field write is meaningful against — derived
    /// from the grouping itself, so the routing and the owning kind can never
    /// disagree. ``MutationValidation`` uses it to reject a `setFields` that
    /// mixes a field into the wrong entity, and ``WorldState/apply(_:)`` drops
    /// the same mispaired write so the reference fold agrees with the SQL
    /// folds' `guard kind == …`.
    public var owningKind: EntityKind {
      switch self {
      case .action: return .action
      case .project: return .project
      case .area: return .area
      case .tag: return .tag
      case .energyOption: return .energyOption
      case .coefficientConfig: return .coefficientConfig
      case .preset: return .preset
      }
    }
  }

  /// The single exhaustive switch over all the flat wire cases. Every fold's
  /// router and ``owningKind`` derive from this one mapping, so adding a
  /// kind's wire cases forces the compiler through here — and from here
  /// through ``Routed``, every router, and every per-kind applier.
  public var routed: Routed {
    switch self {
    case .title(let value): return .action(.title(value))
    case .notes(let value): return .action(.notes(value))
    case .status(let value): return .action(.status(value))
    case .priority(let value): return .action(.priority(value))
    case .parent(let value): return .action(.parent(value))
    case .dueDate(let value): return .action(.dueDate(value))
    case .deferDate(let value): return .action(.deferDate(value))
    case .plannedDate(let value): return .action(.plannedDate(value))
    case .timeAvailable(let value): return .action(.timeAvailable(value))
    case .energy(let value): return .action(.energy(value))
    case .coefficient(let priority, let value):
      return .coefficientConfig(.priority(priority, value))
    case .dueCoefficient(let value): return .coefficientConfig(.due(value))
    case .plannedCoefficient(let value): return .coefficientConfig(.plannedCoefficient(value))
    case .plannedBaseBoost(let value): return .coefficientConfig(.plannedBaseBoost(value))
    case .plannedGrowthPerDay(let value): return .coefficientConfig(.plannedGrowthPerDay(value))
    case .plannedCap(let value): return .coefficientConfig(.plannedCap(value))
    case .triageModifierCoefficient(let value): return .coefficientConfig(.triageModifier(value))
    case .blockingMagnitudeCoefficient(let value):
      return .coefficientConfig(.blockingMagnitude(value))
    case .projectTitle(let value): return .project(.title(value))
    case .projectNotes(let value): return .project(.notes(value))
    case .projectStatus(let value): return .project(.status(value))
    case .projectParent(let value): return .project(.parent(value))
    case .projectDueDate(let value): return .project(.dueDate(value))
    case .projectDeferDate(let value): return .project(.deferDate(value))
    case .projectPlannedDate(let value): return .project(.plannedDate(value))
    case .projectUrgencyCoefficient(let value): return .project(.urgencyCoefficient(value))
    case .projectReviewChecklist(let value): return .project(.reviewChecklist(value))
    case .projectReviewFrequency(let value): return .project(.reviewFrequency(value))
    case .projectReviewDate(let value): return .project(.reviewDate(value))
    case .areaTitle(let value): return .area(.title(value))
    case .areaNotes(let value): return .area(.notes(value))
    case .areaStatus(let value): return .area(.status(value))
    case .areaParent(let value): return .area(.parent(value))
    case .areaUrgencyCoefficient(let value): return .area(.urgencyCoefficient(value))
    case .areaReviewChecklist(let value): return .area(.reviewChecklist(value))
    case .areaReviewFrequency(let value): return .area(.reviewFrequency(value))
    case .areaReviewDate(let value): return .area(.reviewDate(value))
    case .tagName(let value): return .tag(.name(value))
    case .tagCoefficient(let value): return .tag(.coefficient(value))
    case .energyOptionName(let value): return .energyOption(.name(value))
    case .energyOptionSortIndex(let value): return .energyOption(.sortIndex(value))
    case .presetName(let value): return .preset(.name(value))
    case .presetView(let value): return .preset(.view(value))
    case .presetSortIndex(let value): return .preset(.sortIndex(value))
    }
  }

  /// The one ``EntityKind`` this field write is meaningful against.
  public var owningKind: EntityKind { routed.owningKind }
}
