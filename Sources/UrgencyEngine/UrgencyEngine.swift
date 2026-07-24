import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// The urgency engine: a pure, derived score over an ``Action`` (PRD §8.3).
///
/// `urgency = Σ (coefficient × term)`. This first-vertical-slice cut carried a
/// small term set — a single user-set priority coefficient plus one time term
/// (age-from-available) — but the shape (``UrgencyTerm``, ``UrgencyScoring``)
/// was built so later issues could append terms without reworking callers;
/// P9 does exactly that, adding due-date proximity (DO-49), planned-date
/// (DO-48), the inbox/Triage modifier (DO-44), and specific-node inheritance
/// (DO-45).
///
/// Urgency is **never stored or synced** (PRD Cornerstone 1): it is
/// recomputed from synced inputs plus `now` on every input-change or time
/// tick. Nothing in this module persists a score.

/// One term's contribution to an action's total urgency: a coefficient
/// (user-configurable) times a magnitude (derived from the action and the
/// clock).
public struct UrgencyTerm: Sendable, Equatable {
  /// Stable, human-readable identifier for this term, surfaced later in the
  /// urgency breakdown UI (PRD §8.3 "show its work"). Constant per term type
  /// (e.g. "priority", "due") — dynamic, per-instance prose lives in
  /// ``detail``.
  public var name: String

  /// The user-configurable weight applied to `magnitude`.
  public var coefficient: Double

  /// The term's raw, unweighted signal (e.g. days-since-available).
  public var magnitude: Double

  /// Human-readable trace of *this instance's* magnitude — the text an
  /// engage detail view surfaces under this term (PRD §8.3 "show its work" /
  /// Q-BREAK), e.g. `"due in 3 days"`, `"available 12 days ago"`,
  /// `"inherited from area Health (+3.0)"`. Unlike `name`, this varies per
  /// action/clock reading, which is why it is a plain `String` rather than
  /// something the UI could derive from `name` alone.
  public var detail: String

  public init(name: String, coefficient: Double, magnitude: Double, detail: String) {
    self.name = name
    self.coefficient = coefficient
    self.magnitude = magnitude
    self.detail = detail
  }

  /// This term's weighted contribution to the total urgency score.
  public var contribution: Double { coefficient * magnitude }
}

/// Everything a term provider may need to score one action: the action
/// itself, plus (optionally) its resolved ancestor chain for terms that
/// inherit from containers (DO-45's ``InheritanceTerm``).
///
/// Most terms only ever look at `action` — the ancestor maps default empty,
/// so `UrgencyContext(action:)` is all a caller without chain data needs to
/// provide, and every non-inheritance term behaves identically whether or not
/// the maps are populated.
public struct UrgencyContext: Sendable, Equatable {
  /// The action being scored.
  public var action: Action

  /// Every live area, keyed by id, that ``InheritanceTerm`` may need while
  /// walking `action`'s containment chain (PRD §8.3 "specific-node
  /// coefficients"). Left empty by callers that have not wired chain
  /// resolution — the inheritance term then contributes nothing, never
  /// crashes.
  public var areasByID: [EntityID<Area>: Area]

  /// Every live project, keyed by id — the project analogue of
  /// ``areasByID``.
  public var projectsByID: [EntityID<Project>: Project]

  /// Every live action, keyed by id — ``BlockingTerm`` (DO-46) needs this to
  /// resolve a blocked/blocking endpoint's own liveness, terminal status, and
  /// title, exactly as ``Availability`` already does for its own blocking
  /// checks. Left empty by an unwired caller, every blocking lookup simply
  /// finds nothing — the same "unwired caller is a normal state" discipline
  /// ``areasByID``/``projectsByID`` already document.
  public var actionsByID: [EntityID<Action>: Action]

  /// Every live ``SharedModels/BlocksLink``, unfiltered by direction —
  /// ``BlockingTerm`` (DO-46) reads the *outgoing* half
  /// (``SharedModels/blocking(from:)``) the same way ``Availability`` reads
  /// the incoming half, over the identical rows. Left empty, `BlockingTerm`
  /// finds no blocks and contributes nothing.
  public var blocksLinks: [BlocksLink]

  /// Every live tag, keyed by id — the tag analogue of ``areasByID``,
  /// consumed by ``TagCoefficientTerm`` (DO-47) to resolve each tag id in
  /// ``tagMemberships`` to its user-configured ``Tag/coefficient``/name. Left
  /// empty, every membership resolves to nothing and the term contributes
  /// zero.
  public var tagsByID: [EntityID<Tag>: Tag]

  /// Every live ``SharedModels/TagMembership`` row, unfiltered by action —
  /// unlike the containment maps above, an ``Action`` carries no inline tag
  /// reference (PRD §8.1's membership-loss trap, see the type's own doc), so
  /// ``TagCoefficientTerm`` must filter this list down to `action.id` itself
  /// rather than following a field. Left empty, `context.action` resolves to
  /// carrying no tags.
  public var tagMemberships: [TagMembership]

  public init(
    action: Action,
    areasByID: [EntityID<Area>: Area] = [:],
    projectsByID: [EntityID<Project>: Project] = [:],
    actionsByID: [EntityID<Action>: Action] = [:],
    blocksLinks: [BlocksLink] = [],
    tagsByID: [EntityID<Tag>: Tag] = [:],
    tagMemberships: [TagMembership] = []
  ) {
    self.action = action
    self.areasByID = areasByID
    self.projectsByID = projectsByID
    self.actionsByID = actionsByID
    self.blocksLinks = blocksLinks
    self.tagsByID = tagsByID
    self.tagMemberships = tagMemberships
  }
}

/// Something that can derive an ``UrgencyTerm`` for an action at a point in
/// time. New coefficient sources become new conformances, appended to
/// ``UrgencyScorer/termProviders``, without touching existing terms.
public protocol UrgencyTermProviding: Sendable {
  func term(for context: UrgencyContext, now: Date) -> UrgencyTerm
}

extension UrgencyTermProviding {
  /// Convenience for terms (and their tests) that never need the ancestor
  /// maps — the overwhelming majority. Wraps `action` in a bare
  /// ``UrgencyContext`` and defers to the protocol requirement, so callers
  /// with only an `Action` in hand (no resolved chain) don't have to
  /// construct a context by hand.
  public func term(for action: Action, now: Date) -> UrgencyTerm {
    term(for: UrgencyContext(action: action), now: now)
  }
}

/// Pluralizes a day-count for breakdown text (`"1 day"` vs. `"3 days"`).
/// Shared by every term that reports a day-count in its trace.
func dayNoun(_ count: Int) -> String { count == 1 ? "day" : "days" }

/// Formats a coefficient with an explicit sign, e.g. `"+3.0"` / `"-1.0"` —
/// shared by every term that surfaces an entity- or user-sourced coefficient
/// in its trace (``InheritanceTerm``'s "(+3.0)", ``TagCoefficientTerm``'s
/// per-tag "+1.5", ``BlockingTerm``'s "(+5.0)"). Locale-pinned to
/// `en_US_POSIX`: `FloatingPointFormatStyle` otherwise defaults to
/// `Locale.autoupdatingCurrent`, which would render a comma decimal separator
/// ("+3,0") on a comma-locale device — this text is a stable wire-adjacent
/// trace fixtures assert on, not locale-facing UI prose.
func formattedSigned(_ value: Double) -> String {
  let magnitude = abs(value).formatted(
    .number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX"))
  )
  return value < 0 ? "-\(magnitude)" : "+\(magnitude)"
}

/// The priority coefficient term (PRD §8.2 "Priority — configurable
/// coefficient"). Priority itself carries no weight (see ``Priority``); the
/// weight lives here, keyed by level, and is user-configurable.
public struct PriorityTerm: UrgencyTermProviding, Sendable, Equatable {
  public var coefficients: [Priority: Double]

  /// Default weights: a monotonically increasing coefficient by level. Tuning
  /// is a design-time concern (PRD §12 T-* open items); these are reasonable
  /// starting values, not locked constants.
  public static let defaultCoefficients: [Priority: Double] = [
    .none: 0, .low: 1, .medium: 3, .high: 6,
  ]

  public init(coefficients: [Priority: Double] = Self.defaultCoefficients) {
    self.coefficients = coefficients
  }

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    let priority = context.action.priority
    return UrgencyTerm(
      name: "priority",
      coefficient: coefficients[priority] ?? 0,
      magnitude: 1,
      detail: "priority: \(priority.rawValue)"
    )
  }
}

/// The age-from-available time term (PRD §8.3, resolves Q-AGE).
///
/// Age accrues from the action's available date (its defer date if set, else
/// its creation date). A future-deferred action accrues **zero** age until it
/// becomes available — it does not arrive pre-aged.
public struct AgeTerm: UrgencyTermProviding, Sendable, Equatable {
  /// Weight applied per day of age.
  public var coefficientPerDay: Double

  public static let defaultCoefficientPerDay: Double = 0.1

  public init(coefficientPerDay: Double = Self.defaultCoefficientPerDay) {
    self.coefficientPerDay = coefficientPerDay
  }

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    let action = context.action
    let availableDate = action.deferDate ?? action.createdAt
    let ageInDays = max(0, now.timeIntervalSince(availableDate)) / 86400
    let roundedDays = Int(ageInDays.rounded())
    // "available N days ago," never "created N days ago" (PRD §8.3) — the
    // trace must read from the available date even when a defer date pushed
    // it later than creation.
    return UrgencyTerm(
      name: "age",
      coefficient: coefficientPerDay,
      magnitude: ageInDays,
      detail: "available \(roundedDays) \(dayNoun(roundedDays)) ago"
    )
  }
}

/// The due-date proximity term (PRD §8.3, DO-49).
///
/// `Action.dueDate` is a hard deadline; this term converts "how close is it"
/// into urgency. The curve is deliberately simple and monotonic: magnitude is
/// flat zero while the due date sits more than `horizonDays` out, then rises
/// linearly as `now` approaches it, reaching `horizonDays` worth of magnitude
/// exactly on the due date, and keeps rising — uncapped, unlike the
/// planned-date term — the longer it sits overdue, so a badly overdue action
/// never quietly plateaus.
///
/// `defaultCoefficient` and `defaultHorizonDays` are placeholder tuning
/// constants (PRD §11 T-DUE open item): reasonable starting values, not
/// locked ones — DO-104 tunes them against real usage.
public struct DueDateTerm: UrgencyTermProviding, Sendable, Equatable {
  /// The user-configurable weight applied to the proximity curve.
  public var coefficient: Double

  /// How many days out the ramp begins; flat zero beyond this.
  public var horizonDays: Double

  /// T-DUE placeholder.
  public static let defaultCoefficient: Double = 0.5

  /// T-DUE placeholder: the ramp begins two weeks before the due date.
  public static let defaultHorizonDays: Double = 14

  public init(
    coefficient: Double = Self.defaultCoefficient,
    horizonDays: Double = Self.defaultHorizonDays
  ) {
    self.coefficient = coefficient
    self.horizonDays = horizonDays
  }

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    guard let dueDate = context.action.dueDate else {
      return UrgencyTerm(name: "due", coefficient: coefficient, magnitude: 0, detail: "no due date")
    }

    let daysUntilDue = dueDate.timeIntervalSince(now) / 86400
    // Zero beyond the horizon; ramps up to `horizonDays` at the due date
    // itself, then keeps climbing 1-for-1 with every day overdue.
    let magnitude = max(0, horizonDays - daysUntilDue)

    let roundedDays = Int(daysUntilDue.rounded())
    let detail: String
    if roundedDays > 0 {
      detail = "due in \(roundedDays) \(dayNoun(roundedDays))"
    } else if roundedDays == 0 {
      detail = "due today"
    } else {
      let overdueDays = -roundedDays
      detail = "overdue by \(overdueDays) \(dayNoun(overdueDays))"
    }

    return UrgencyTerm(name: "due", coefficient: coefficient, magnitude: magnitude, detail: detail)
  }
}

/// The planned-date term (PRD §8.3, resolves Q-PD, DO-48).
///
/// A **locked three-phase shape** (only the constants are open, T-PD):
/// **silent** while `now`'s calendar day is before the planned day —
/// planning's job is to keep work out of the way until its day, so this term
/// must not leak urgency early — then a flat **base boost** for the entirety
/// of the planned day however far into it `now` lands, then **monotonic,
/// capped growth** for every day it recedes into the past unfulfilled, so a
/// perpetually-reslipped plan doesn't runaway to infinity the way an overdue
/// due date deliberately does.
///
/// Planned date **never gates availability** (unlike defer) — this term is
/// its entire effect on the engine; an action with a past planned date stays
/// exactly as available as one with none.
///
/// Day membership is computed on a fixed UTC Gregorian calendar rather than
/// the host's local time zone, so "on the day" is a deterministic function of
/// the stored `Date` alone — independent of which device/timezone evaluates
/// it. Notable for anyone building fixtures against this term: a
/// `plannedDate` at 23:00 UTC and one at 01:00 UTC the same UTC day are both
/// "on the day," even though they might read as different local calendar
/// days somewhere with a large offset.
public struct PlannedDateTerm: UrgencyTermProviding, Sendable, Equatable {
  /// The user-configurable weight applied to the phase magnitude.
  public var coefficient: Double

  /// Magnitude for the entire planned day (phase 2).
  public var baseBoost: Double

  /// Magnitude added per day the plan recedes unfulfilled past its day
  /// (phase 3), before the cap is applied.
  public var growthPerDayReceded: Double

  /// The ceiling phase-3 magnitude can never exceed, however long the plan
  /// goes unfulfilled — the "capped" half of "monotonic, capped growth."
  public var cap: Double

  /// T-PD placeholders — the three-phase shape itself is locked by the PRD;
  /// only these values are design-time tuning, DO-104 to follow.
  public static let defaultCoefficient: Double = 1
  public static let defaultBaseBoost: Double = 3
  public static let defaultGrowthPerDayReceded: Double = 0.5
  public static let defaultCap: Double = 10

  public init(
    coefficient: Double = Self.defaultCoefficient,
    baseBoost: Double = Self.defaultBaseBoost,
    growthPerDayReceded: Double = Self.defaultGrowthPerDayReceded,
    cap: Double = Self.defaultCap
  ) {
    self.coefficient = coefficient
    self.baseBoost = baseBoost
    self.growthPerDayReceded = growthPerDayReceded
    self.cap = cap
  }

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    guard let plannedDate = context.action.plannedDate else {
      return UrgencyTerm(
        name: "planned",
        coefficient: coefficient,
        magnitude: 0,
        detail: "no planned date"
      )
    }

    let dayOffset = Self.calendarDayOffset(from: plannedDate, to: now)
    let magnitude: Double
    let detail: String
    if dayOffset < 0 {
      // Phase 1: silent. Still reports a trace (at zero magnitude) so the
      // breakdown can show the plan is queued rather than absent.
      magnitude = 0
      let daysAway = -dayOffset
      detail = "planned in \(daysAway) \(dayNoun(daysAway))"
    } else if dayOffset == 0 {
      // Phase 2: the base boost, flat for the whole day.
      magnitude = baseBoost
      detail = "planned today"
    } else {
      // Phase 3: monotonic growth from the base boost, capped.
      magnitude = min(cap, baseBoost + growthPerDayReceded * Double(dayOffset))
      detail = "planned \(dayOffset) \(dayNoun(dayOffset)) ago"
    }

    return UrgencyTerm(
      name: "planned",
      coefficient: coefficient,
      magnitude: magnitude,
      detail: detail
    )
  }

  /// A fixed UTC Gregorian calendar, deliberately independent of the host's
  /// local time zone — see the type's doc comment.
  private static let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current
    return calendar
  }()

  /// Whole calendar days between `date`'s day and `now`'s day (UTC),
  /// positive when `now` is later. Both ends are truncated to their day's
  /// start first, so this answers "how many day-boundaries apart," not "how
  /// many 24-hour periods apart" — the distinction that makes "on the day"
  /// span the full day regardless of what time `date` carries.
  static func calendarDayOffset(from date: Date, to now: Date) -> Int {
    let day = utcCalendar.startOfDay(for: date)
    let today = utcCalendar.startOfDay(for: now)
    return utcCalendar.dateComponents([.day], from: day, to: today).day ?? 0
  }
}

/// The inbox/Triage urgency modifier (PRD §8.3, DO-44).
///
/// Status does not feed urgency directly (PRD §8.4) — the engine's entire
/// status-driven effect is visibility gating elsewhere, never a term. This
/// modifier is the **one deliberate exception's mechanism**, and it is
/// narrowly scoped: it fires only on the `.triage` category, never on any
/// other status, so a captured-but-unprocessed item surfaces prominently
/// rather than silently dying in the inbox, without smuggling status in as a
/// general-purpose urgency signal for To Do/Backlog/Done/Cancelled.
public struct TriageModifierTerm: UrgencyTermProviding, Sendable, Equatable {
  /// The user-configurable modifier applied while `status == .triage`.
  public var coefficient: Double

  /// T-INB placeholder: comfortably above ``PriorityTerm/defaultCoefficients``'s
  /// `.high` (6), so a bare, unprocessed capture outranks even a filed
  /// high-priority item of similar age until it's clarified — the "surfaces
  /// prominently" requirement. Exact value is design-time tuning (DO-104).
  public static let defaultCoefficient: Double = 8

  public init(coefficient: Double = Self.defaultCoefficient) { self.coefficient = coefficient }

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    let inTriage = context.action.status == .triage
    return UrgencyTerm(
      name: "triage",
      coefficient: coefficient,
      magnitude: inTriage ? 1 : 0,
      detail: inTriage ? "in Triage — needs processing" : "not in Triage"
    )
  }
}

/// One ancestor's specific-node coefficient (PRD §8.3), as resolved by
/// ``InheritanceTerm``'s chain walk. Internal: nothing outside this term
/// needs to see the intermediate per-ancestor list, only the combined
/// winner it produces.
struct InheritedCoefficientSource: Sendable, Equatable {
  /// Human-readable identity of the source node, already naming its kind and
  /// title — e.g. `"area Health"`, `"project Launch"` — so the term itself
  /// need not re-derive "area" vs. "project" prose from an enum case.
  var label: String

  /// The node's own `urgencyCoefficient`.
  var coefficient: Double

  /// Steps from the scored action up to this node (1 = immediate parent).
  /// Used only to break coefficient ties deterministically — see
  /// ``InheritanceTerm/combine(_:)``.
  var distance: Int
}

/// The specific-node coefficient inheritance term (PRD §8.3, DO-45).
///
/// A particular Area or Project may carry its own `urgencyCoefficient`
/// (fields landed in DO-85). This term walks the scored action's single
/// containment chain to root — Model B has exactly one parent per node, so
/// this is a linear ascent, never a DAG search — collecting every ancestor
/// that has one set, and combines them with **max**: the highest applicable
/// ancestor coefficient wins (PRD §12; sum/override are deferred, user-
/// configurable combine rules are a later feature). The breakdown names the
/// winning source node, e.g. `"inherited from area Health (+3.0)"`.
///
/// The walk reads only ``UrgencyContext/areasByID``/``projectsByID`` — maps
/// the caller resolves once from synced state and hands in. Left empty (the
/// ``UrgencyContext/init(action:areasByID:projectsByID:)`` default), the
/// term finds no ancestors and contributes nothing; it never crashes or
/// throws for missing chain data, since an unwired caller is a normal,
/// expected state (e.g. every call site before this ticket's integration
/// lands).
public struct InheritanceTerm: UrgencyTermProviding, Sendable, Equatable {
  public init() {}

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    guard let winner = Self.combine(Self.ancestorCoefficients(for: context)) else {
      return UrgencyTerm(
        name: "inheritance",
        coefficient: 0,
        magnitude: 0,
        detail: "no inherited coefficient"
      )
    }
    return UrgencyTerm(
      name: "inheritance",
      coefficient: winner.coefficient,
      magnitude: 1,
      detail: "inherited from \(winner.label) (\(formattedSigned(winner.coefficient)))"
    )
  }

  /// Ascend `context.action`'s containment chain to root, collecting every
  /// ancestor's `urgencyCoefficient` where set. A cursor that can point at
  /// either an area or a project unifies the two legs of the walk — an
  /// action's parent may be either kind, and from a project the chain can
  /// keep climbing through more projects before reaching an area, while an
  /// area's chain only ever climbs through more areas (PRD §8.1 containment
  /// rules).
  ///
  /// A visited-id guard stops (returning whatever was collected so far)
  /// rather than looping forever if the chain is corrupt — this should be
  /// structurally impossible under the mutation layer's cycle-prevention
  /// invariants, but a derived, recomputed-every-tick engine must never hang
  /// on bad input (Ousterhout: define errors out of existence).
  static func ancestorCoefficients(for context: UrgencyContext) -> [InheritedCoefficientSource] {
    enum Cursor {
      case area(EntityID<Area>)
      case project(EntityID<Project>)
    }

    var cursor: Cursor?
    switch context.action.parent {
    case .area(let id): cursor = .area(id)
    case .project(let id): cursor = .project(id)
    case nil: cursor = nil
    }

    var sources: [InheritedCoefficientSource] = []
    var visited: Set<UUID> = []
    var distance = 1
    while let current = cursor {
      switch current {
      case .area(let id):
        guard visited.insert(id.rawValue).inserted, let area = context.areasByID[id] else {
          return sources
        }
        if let coefficient = area.urgencyCoefficient {
          sources.append(
            InheritedCoefficientSource(
              label: "area \(area.title)",
              coefficient: coefficient,
              distance: distance
            )
          )
        }
        cursor = area.parent.map(Cursor.area)

      case .project(let id):
        guard visited.insert(id.rawValue).inserted, let project = context.projectsByID[id] else {
          return sources
        }
        if let coefficient = project.urgencyCoefficient {
          sources.append(
            InheritedCoefficientSource(
              label: "project \(project.title)",
              coefficient: coefficient,
              distance: distance
            )
          )
        }
        switch project.parent {
        case .area(let parentID): cursor = .area(parentID)
        case .project(let parentID): cursor = .project(parentID)
        case nil: cursor = nil
        }
      }
      distance += 1
    }
    return sources
  }

  /// Max-combine (PRD §8.3/§12): the highest coefficient wins. Ties break by
  /// **nearest ancestor** (smallest distance) — the most specific override
  /// applies, the same intuition as last-writer-wins at the closest scope —
  /// so the winner is deterministic regardless of the chain's traversal
  /// order.
  static func combine(_ sources: [InheritedCoefficientSource]) -> InheritedCoefficientSource? {
    sources.max { lhs, rhs in
      if lhs.coefficient != rhs.coefficient { return lhs.coefficient < rhs.coefficient }
      return lhs.distance > rhs.distance
    }
  }

}

/// The per-tag coefficient term (PRD §8.3 "per-tag coefficients", DO-47).
///
/// Unlike every other term, the weight here is not one term-level
/// coefficient — it is user-configurable **per tag** (``Tag/coefficient``),
/// resolved fresh from the action's live tag memberships on every score, then
/// **summed** across every contributing tag (§8.3 lists tags as one flat
/// coefficient source, not a combine-rule like inheritance's max). The shape
/// mirrors ``InheritanceTerm`` rather than ``PriorityTerm``: the
/// entity-sourced weight lives in ``UrgencyTerm/coefficient`` (the sum),
/// ``UrgencyTerm/magnitude`` stays fixed at 1, so `contribution` is exactly
/// that sum.
///
/// Reads only ``UrgencyContext/tagsByID``/``UrgencyContext/tagMemberships`` —
/// left at their empty defaults, an unwired caller sees no tags and this term
/// contributes nothing, the same "unwired caller is a normal state"
/// discipline every ancestor-map consumer in this file already documents.
public struct TagCoefficientTerm: UrgencyTermProviding, Sendable, Equatable {
  public init() {}

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    let tags = Self.contributingTags(for: context)
    guard !tags.isEmpty else {
      return UrgencyTerm(name: "tags", coefficient: 0, magnitude: 0, detail: "no tags")
    }
    let total = tags.reduce(0) { $0 + $1.coefficient }
    let detail = tags.map { "\($0.name) \(formattedSigned($0.coefficient))" }.joined(
      separator: ", "
    )
    return UrgencyTerm(name: "tags", coefficient: total, magnitude: 1, detail: detail)
  }

  /// Every live tag `context.action` carries whose own coefficient is
  /// nonzero — "contributing" in the ticket's own language, since a
  /// zero-coefficient tag is (per ``Tag/coefficient``'s doc) a meaningful
  /// "off" state, not worth naming in the trace even though it's harmlessly
  /// summed in either case. Resolved by filtering ``UrgencyContext/tagMemberships``
  /// down to `context.action.id` — an action carries no inline tag reference
  /// (see ``TagMembership``'s doc for why), so this filter, not a field walk,
  /// is the only way to find them.
  ///
  /// Sorted by name (ties broken by id) for a deterministic breakdown string
  /// regardless of fetch/iteration order — plain `String <`, never a
  /// locale-aware compare, since this text is asserted on by fixtures
  /// (DO-96), not shown as locale-facing UI prose.
  static func contributingTags(for context: UrgencyContext) -> [Tag] {
    let carriedTagIDs = Set(
      context.tagMemberships.filter { $0.actionID == context.action.id }.map(\.tagID)
    )
    return carriedTagIDs.compactMap { context.tagsByID[$0] }.filter { $0.coefficient != 0 }.sorted {
      lhs,
      rhs in
      if lhs.name != rhs.name { return lhs.name < rhs.name }
      return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
    }
  }
}

/// The blocking-status coefficient term (PRD §8.3, DO-46).
///
/// The **blocking** node gets the boost, not the blocked one — "it is
/// preventing other work." Two distinct ways an action earns it:
///
/// - **Direct**: `context.action` itself has a live, non-terminal outgoing
///   ``SharedModels/BlocksLink`` (``SharedModels/blocking(from:)``) — it is
///   the literal blocker.
/// - **Propagated**: a Project never appears in engage (it is never the
///   `Action` being scored here), so §8.3 routes a *project's* block onto
///   "the project's available actions" instead — the work that, once done,
///   actually resolves the block. This walks `context.action`'s ancestor
///   **project** chain (areas can never be a ``SharedModels/BlocksEndpoint``
///   — DO-51 makes that unrepresentable — so the walk stops the instant it
///   reaches one, exactly like ``InheritanceTerm``'s and ``Availability``'s
///   own ancestor walks) for the *nearest* project with a live, non-terminal
///   outgoing block.
///
///   Unlike the direct case, propagation additionally requires
///   `context.action` to itself currently be
///   ``Availability/isAvailable(for:now:actionsByID:blocksLinks:)`` — a
///   deliberate reading of the ticket's literal wording, "the project's
///   **available** actions": boosting a deferred or otherwise-unavailable
///   descendant would surface a "do this to unblock" trace for something the
///   user cannot actually act on yet. This does **not** fork
///   urgency/availability independence (``Availability``'s own doc comment):
///   every *other* term here still scores in full regardless of this gate, so
///   the action's total urgency stays well-defined whether or not it is
///   currently available — only this one propagated *reason* is conditioned
///   on it. Nor is it circular: availability reads *incoming* blocks on the
///   scored action itself (``SharedModels/blockedBy(_:)``); this reads
///   *outgoing* blocks from the ancestor project
///   (``SharedModels/blocking(from:)``) — the blocking project is never
///   itself the blocked party in this walk.
///
/// Direct wins over propagated when both apply — the nearest, most specific
/// reason, matching every other tie-break in this file. The boost is
/// **binary**, "gets *a* configurable boost" (§8.3), not one that stacks per
/// additional thing blocked: `magnitude` is always 0 or 1, and the entire
/// configurable weight lives in `coefficient` (T-BLOCK).
public struct BlockingTerm: UrgencyTermProviding, Sendable, Equatable {
  public var coefficient: Double

  /// T-BLOCK placeholder: comfortably above ``PriorityTerm/defaultCoefficients``'s
  /// `.medium` (3), so a blocking action reliably outranks a similar
  /// non-blocker (PRD §8.3's acceptance) without single-handedly dwarfing
  /// every other term the way ``TriageModifierTerm``'s much larger default
  /// deliberately does. Exact value is design-time tuning (DO-104).
  public static let defaultCoefficient: Double = 5

  public init(coefficient: Double = Self.defaultCoefficient) { self.coefficient = coefficient }

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    if let detail = Self.directBlockDetail(for: context) {
      return UrgencyTerm(name: "blocking", coefficient: coefficient, magnitude: 1, detail: detail)
    }
    if let detail = Self.propagatedBlockDetail(for: context, now: now, coefficient: coefficient) {
      return UrgencyTerm(name: "blocking", coefficient: coefficient, magnitude: 1, detail: detail)
    }
    return UrgencyTerm(
      name: "blocking",
      coefficient: coefficient,
      magnitude: 0,
      detail: "not blocking anything"
    )
  }

  /// The direct case: `context.action` blocking ≥1 live, non-terminal other
  /// entity. `nil` when it blocks nothing live/non-terminal (including
  /// blocking nothing at all).
  private static func directBlockDetail(for context: UrgencyContext) -> String? {
    let targets = context.blocksLinks.blocking(from: .action(context.action.id)).filter {
      Availability.countsAsActiveBlocker(
        $0,
        actionsByID: context.actionsByID,
        projectsByID: context.projectsByID
      )
    }
    guard !targets.isEmpty else { return nil }
    // Sorted for a deterministic breakdown string regardless of
    // `blocksLinks` fetch/iteration order — same rationale as
    // `TagCoefficientTerm.contributingTags`, since this text is asserted
    // on by fixtures (DO-96).
    let names = targets.map { label(for: $0, context: context) }.sorted().joined(separator: ", ")
    return "blocking \(names)"
  }

  /// The propagated case: the nearest ancestor project with a live,
  /// non-terminal outgoing block, gated on `context.action` currently being
  /// available (see the type doc). `nil` when no qualifying ancestor exists,
  /// or `context.action` isn't currently available to receive the propagated
  /// boost.
  private static func propagatedBlockDetail(
    for context: UrgencyContext,
    now: Date,
    coefficient: Double
  ) -> String? {
    guard
      Availability.isAvailable(
        for: context,
        now: now,
        actionsByID: context.actionsByID,
        blocksLinks: context.blocksLinks
      )
    else { return nil }

    var cursor: EntityID<Project>?
    if case .project(let id) = context.action.parent { cursor = id }

    var visited: Set<UUID> = []
    while let id = cursor {
      guard visited.insert(id.rawValue).inserted, let project = context.projectsByID[id] else {
        return nil
      }
      let targets = context.blocksLinks.blocking(from: .project(id)).filter {
        Availability.countsAsActiveBlocker(
          $0,
          actionsByID: context.actionsByID,
          projectsByID: context.projectsByID
        )
      }
      if !targets.isEmpty {
        // Sorted for the same determinism reason as the direct case above.
        let names = targets.map { label(for: $0, context: context) }.sorted().joined(
          separator: ", "
        )
        return
          "blocking Project \(project.title), which blocks \(names) (\(formattedSigned(coefficient)))"
      }
      switch project.parent {
      case .project(let parentID): cursor = parentID
      case .area, nil: cursor = nil
      }
    }
    return nil
  }

  /// A human-readable, kind-prefixed label for a block endpoint — "Action Y"
  /// / "Project X" — matching the capitalization PRD §8.3's own worked
  /// example quotes verbatim ("blocking Project X, which blocks Action Y
  /// (+N)"), unlike ``InheritanceTerm``'s lowercase "area"/"project" (this
  /// codebase's own invention, not a PRD quote). The "?" fallback is
  /// defensive only — every target reaching this point already passed
  /// ``Availability/countsAsActiveBlocker(_:actionsByID:projectsByID:)``,
  /// which requires the endpoint to resolve, so it is never actually hit.
  private static func label(for endpoint: BlocksEndpoint, context: UrgencyContext) -> String {
    switch endpoint {
    case .action(let id): return "Action \(context.actionsByID[id]?.title ?? "?")"
    case .project(let id): return "Project \(context.projectsByID[id]?.title ?? "?")"
    }
  }
}

/// The urgency scorer: an ordered list of term providers, summed into a total
/// score. The default configuration is
/// ``standard(priority:age:due:planned:triage:inheritance:tags:blocking:)``
/// — later issues grow its parameter list rather than replacing the type.
public struct UrgencyScorer: Sendable {
  public var termProviders: [any UrgencyTermProviding]

  public init(termProviders: [any UrgencyTermProviding]) { self.termProviders = termProviders }

  /// The full landed term set: priority, age-from-available, due-date
  /// proximity (DO-49), planned-date (DO-48), the inbox/Triage modifier
  /// (DO-44), specific-node coefficient inheritance (DO-45), per-tag
  /// coefficients (DO-47), and the blocking-status boost (DO-46). Each
  /// parameter defaults to that term's own defaults, so callers only
  /// override the coefficients they're tuning.
  public static func standard(
    priority: PriorityTerm = PriorityTerm(),
    age: AgeTerm = AgeTerm(),
    due: DueDateTerm = DueDateTerm(),
    planned: PlannedDateTerm = PlannedDateTerm(),
    triage: TriageModifierTerm = TriageModifierTerm(),
    inheritance: InheritanceTerm = InheritanceTerm(),
    tags: TagCoefficientTerm = TagCoefficientTerm(),
    blocking: BlockingTerm = BlockingTerm()
  ) -> UrgencyScorer {
    UrgencyScorer(termProviders: [priority, age, due, planned, triage, inheritance, tags, blocking])
  }

  /// The full, per-term breakdown for `context` at `now` — the trace the
  /// engage detail view will eventually surface (PRD §8.3 "show its work").
  public func terms(for context: UrgencyContext, now: Date) -> [UrgencyTerm] {
    termProviders.map { $0.term(for: context, now: now) }
  }

  /// Convenience for callers with only an `Action` in hand (no resolved
  /// ancestor chain) — see ``UrgencyContext``.
  public func terms(for action: Action, now: Date) -> [UrgencyTerm] {
    terms(for: UrgencyContext(action: action), now: now)
  }

  /// The total urgency score for `context` at `now`: the sum of every term's
  /// weighted contribution. Pure — no I/O, no stored/synced state.
  public func score(for context: UrgencyContext, now: Date) -> Double {
    terms(for: context, now: now).reduce(0) { $0 + $1.contribution }
  }

  /// Convenience for callers with only an `Action` in hand — see
  /// ``UrgencyContext``.
  public func score(for action: Action, now: Date) -> Double {
    score(for: UrgencyContext(action: action), now: now)
  }
}

/// Convenience entry point using the slice's default (standard) scorer.
///
/// Pure function of its inputs: `urgency(action, now) -> Double`.
public func urgency(for action: Action, now: Date, scorer: UrgencyScorer = .standard()) -> Double {
  scorer.score(for: action, now: now)
}

/// ``urgency(for:now:scorer:)`` for callers that have a resolved
/// ``UrgencyContext`` (e.g. once inheritance chain resolution is wired up).
public func urgency(
  for context: UrgencyContext,
  now: Date,
  scorer: UrgencyScorer = .standard()
) -> Double { scorer.score(for: context, now: now) }

extension Sequence where Element == Action {
  /// Actions sorted by descending urgency (highest first), recomputed fresh
  /// from `now` — never a stored order. Ties break by `id` for a stable,
  /// deterministic sort.
  public func sortedByUrgency(now: Date, scorer: UrgencyScorer = .standard()) -> [Action] {
    map { action in (action, scorer.score(for: action, now: now)) }.sorted { lhs, rhs in
      if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
      return lhs.0.id < rhs.0.id
    }.map(\.0)
  }
}
