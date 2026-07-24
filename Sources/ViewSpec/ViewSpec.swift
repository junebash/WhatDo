// ViewSpec
//
// The one View concept that serves both planning and engage (PRD §8.6,
// Cornerstone 4; DO-38). A ``ViewSpec`` is a pure, serializable value —
// filter + sort + grouping + display mode + include-inbox + result limit —
// and ``evaluate(view:candidates:scores:now:visibility:)`` is the pure
// function that turns one, a candidate pool, and a clock reading into an
// ordered/grouped result. Nothing here touches storage, sync, or SwiftUI;
// callers (ListFeature, the eventual preset editor) own materializing
// candidates and wiring the real engage-visibility predicate.
//
// Module named `ViewSpec` (not the bare `View` the design doc uses in prose)
// deliberately: every client target in this package also imports SwiftUI,
// where a bare `View` protocol already owns that name. Spelling the type
// `ViewSpec` throughout avoids forcing every call site to write
// `ViewSpec.View` to disambiguate.
//
// See docs/design/preset-editor.md (DO-99) for the worked design that forced
// this shape — particularly §4's model mapping and §4.2's call-outs.

import Foundation
import SharedModels
import SharedUtilities

/// The serializable configuration of one list of actions — everything a
/// planning outline or an engage ranked-list needs to go from "every action
/// in the world" to "these rows, in this order, in these groups" (PRD §8.6).
///
/// A bare `ViewSpec` is unowned data — it doesn't know its own name or
/// whether it's a saved preset; ``Preset`` (DO-34/DO-35) wraps one with that
/// identity. The working-copy editor design (DO-99 §3.1) edits a `ViewSpec`
/// in place and only reifies a `Preset` on save, which is why the two types
/// are kept separate here.
public struct ViewSpec: Codable, Equatable, Sendable, Hashable {
  /// The composable predicate selecting which candidates appear at all. See
  /// ``ViewFilter``.
  public var filter: ViewFilter

  /// How matched candidates are ordered. Defaults to urgency-descending —
  /// the seed default for every new View (DO-99 §3.3).
  public var sort: SortSpec

  /// How matched, sorted candidates are partitioned into sections. `.none`
  /// means "one flat list."
  public var grouping: Grouping

  /// Ranked flat list vs. outline/tree (DO-99 §3.3's "the one thing §8.6
  /// says distinguishes planning from engage"). This module treats both
  /// modes identically during evaluation — a `ViewSpec` produces the same
  /// grouped/ordered candidate data either way; only presentation differs,
  /// which is a caller (UI-layer) concern, not this module's.
  public var displayMode: DisplayMode

  /// Whether Triage (inbox) items are eligible for this View at all,
  /// independent of every other condition (PRD §8.6 Q-INB). Defaults `true`
  /// for new Views. See ``evaluate(view:candidates:scores:now:visibility:)``
  /// for exactly how this interacts with the engage-visibility predicate.
  public var includeInbox: Bool

  /// Caps the *rendered* result of the whole View (DO-99 §4.2 call-out 1 —
  /// the axis DO-38's original five-tuple omitted). Distinct from the
  /// ``Condition/topUrgency(count:)`` *filter condition*, which is a
  /// membership rule feeding a union rather than a post-sort cap; see
  /// ``ResultLimit``.
  public var limit: ResultLimit

  public init(
    filter: ViewFilter = ViewFilter(),
    sort: SortSpec = .urgencyDescending,
    grouping: Grouping = .none,
    displayMode: DisplayMode = .rankedList,
    includeInbox: Bool = true,
    limit: ResultLimit = .all
  ) {
    self.filter = filter
    self.sort = sort
    self.grouping = grouping
    self.displayMode = displayMode
    self.includeInbox = includeInbox
    self.limit = limit
  }
}

/// The sort axis: which field, which direction. v0.5 is single-key sort
/// (DO-99 O-5 defers a secondary key); multi-key sort would grow this type
/// rather than replace it.
public struct SortSpec: Codable, Equatable, Sendable, Hashable {
  /// The fields a View may sort by (DO-99 §3.3). `.urgency` needs an
  /// externally supplied score per candidate — see
  /// ``evaluate(view:candidates:scores:now:visibility:)``'s `scores`
  /// parameter — since this module deliberately does not depend on
  /// UrgencyEngine (DO-38's "Done when" specifies evaluation as a function
  /// of `(View, candidates, scores, now)`, scores already computed).
  public enum Field: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case urgency
    case dueDate
    case plannedDate
    case title
    case dateAdded
  }

  public enum Direction: String, Codable, Sendable, Equatable, Hashable {
    case ascending
    case descending
  }

  public var field: Field
  public var direction: Direction

  public init(field: Field, direction: Direction) {
    self.field = field
    self.direction = direction
  }

  /// The seed default for every new View (DO-99 §3.3).
  public static let urgencyDescending = SortSpec(field: .urgency, direction: .descending)
}

/// How matched candidates are partitioned into sections (DO-99 §3.3). Grouping
/// is orthogonal to sort: within each group, ``SortSpec`` still orders rows.
public enum Grouping: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  case none
  case area
  case project
  case priority
  case energy
  case due
  case tag
}

/// Ranked flat list vs. outline/tree (DO-99 §3.3).
public enum DisplayMode: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  case rankedList
  case tree
}

/// Caps the rendered result of a View: show everything that matched, or only
/// the top `N` after sort (DO-99 §4.2 call-out 1 — the sixth axis DO-38's
/// original five-tuple was missing; PRD §8.6 "not opinionated about one vs.
/// N" implies a user-set count, so `.top` carries one rather than being a
/// fixed constant).
public enum ResultLimit: Codable, Sendable, Equatable, Hashable {
  case all
  case top(Int)
}
