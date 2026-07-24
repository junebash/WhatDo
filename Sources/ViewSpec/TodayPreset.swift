import Foundation
import SharedUtilities
import Tagged

/// The default Today preset (PRD §8.6, §13 workflow #4; DO-34): "planned-for-
/// today ∪ due-today ∪ top urgency," honoring the engage-visibility
/// predicate. Ships seeded, editable like any other preset (DO-99 §3.5).
extension ViewSpec {
  /// How many of the highest-scored engage-eligible candidates count as
  /// "top urgency" for the seeded Today preset. This is the DO-99 §3.3
  /// mockup's example value, not a tuned constant — a placeholder in the
  /// same spirit as ``UrgencyEngine``'s T-* coefficients, pending design
  /// review (flag for June alongside DO-99's open questions).
  public static let defaultTodayTopUrgencyCount = 12

  /// Today's `ViewSpec`: a match-**any** union of three rows (DO-99 §3.3's
  /// worked example) — a bare AND-only `[Condition]` list cannot express
  /// this, which is exactly why ``ViewFilter`` has a top-level match-any/
  /// match-all combinator (DO-99 §4.2 call-out 2b).
  ///
  /// Both date conditions read `is on or before today` rather than `is
  /// exactly today` (DO-99 §4.2/O-6): PRD §8.6's prose says "due-today," but
  /// the design doc's worked example widens it to an inclusive range that
  /// also surfaces overdue items — more useful for an engage-and-go view.
  /// This is a reinterpretation flagged for June's confirmation in DO-99's
  /// open questions, not a settled spec reading.
  ///
  /// Both anchors are `.today` — a **relative** anchor resolved fresh at
  /// every evaluation (see ``DateAnchor/resolvedDay(now:calendar:)``), never
  /// an absolute `Date` baked in at seed time. Storing an absolute date here
  /// would make Today silently stop matching "today" the moment the clock
  /// crossed midnight — the exact rot DO-38's comment thread calls out.
  public static let today = ViewSpec(
    filter: ViewFilter(
      match: .any,
      conditions: [
        .planned(.isOnOrBefore(.today)), .due(.isOnOrBefore(.today)),
        .topUrgency(count: defaultTodayTopUrgencyCount),
      ]
    ),
    sort: .urgencyDescending,
    grouping: .none,
    displayMode: .rankedList,
    includeInbox: true,
    limit: .all
  )
}

extension Preset {
  /// Today's stable, well-known id (DO-99 §3.5/§4.2 call-out 6). Seeding is
  /// "insert a `Preset` at this id if none already exists at this id" —
  /// never re-derived from content — so two clients that each seed
  /// independently (e.g. a fresh install syncing against an existing
  /// account) converge on the exact same row instead of minting duplicate
  /// "Today" presets. The literal is a fixed, well-formed UUID string; the
  /// `?? UUID()` fallback exists only to keep initialization non-throwing
  /// and force-unwrap-free (mirrors
  /// ``SharedMutationsTests/FieldChangeWireTests``' fixture-id pattern) — it
  /// is never expected to actually trigger.
  public static let todayID = EntityID<Preset>(
    rawValue: UUID(uuidString: "00000000-0000-0000-0000-00000000700D") ?? UUID()
  )

  /// The Today preset as a value: seeded, not deletable, editable, at
  /// ``todayID``. Actually *seeding* it (insert-if-absent into synced
  /// storage) and enforcing non-deletability are DO-35's mutation-layer
  /// concerns; this is the value that seeding writes and "Reset to default"
  /// (DO-99 §3.5) restores.
  public static let today = Preset(
    id: todayID,
    name: "Today",
    view: .today,
    sortIndex: 0,
    isSeeded: true
  )

  /// Every shipped-default preset, at its well-known id (DO-110). Only Today
  /// exists today; a future seeded preset joins this array the same way it
  /// joins the `todayID`/`today` pair above — the `SeedDefaults` module (a
  /// separate, `DatabaseClient`-facing module — this one stays
  /// storage-agnostic) resets against this list without knowing how many
  /// entries it holds.
  public static let shippedDefaults: [Preset] = [.today]
}
