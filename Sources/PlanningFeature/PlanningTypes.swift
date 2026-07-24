// The value types the Planning outline is built from — kept separate from the
// model's construction logic (`PlanningModel.swift`) and the SwiftUI layer
// (`PlanningView.swift`) so the tree's *shape* is pure, `Equatable`, and
// testable without a store or a view. Nothing here imports SwiftUI.

import Foundation
import SharedModels
import SharedUtilities

// MARK: - Filter lens

/// The design handoff's "All / Available" SegmentedControl (README §3): show
/// the whole containment outline, or only its engage-available slice.
public enum PlanningFilter: String, CaseIterable, Sendable, Equatable, Hashable {
  /// Every planning node, including the deferred/blocked/on-hold-ancestor
  /// actions Engage hides — Planning's default and its reason for existing.
  case all
  /// Only engage-visible actions (``UrgencyEngine/EngageVisibility``) and the
  /// containers that still hold at least one — the same predicate Engage
  /// defaults to, applied as a tree prune.
  case available

  /// The segment's sentence-case label (README's content rule).
  public var label: String {
    switch self {
    case .all: return "All"
    case .available: return "Available"
    }
  }
}

// MARK: - Node identity

/// A stable identity for one row of the outline, across all three node kinds —
/// the `List`/`ForEach` id, the collapse-map key, and the selection target.
/// One enum rather than a bare `UUID` so a caret tap or a selection can never
/// confuse an area, a project, and an action that happen to share a raw id
/// (they can't today, but the typed case makes that unrepresentable rather than
/// merely unlikely).
public enum PlanningNodeID: Hashable, Sendable {
  case area(EntityID<Area>)
  case project(EntityID<Project>)
  case action(EntityID<Action>)
}

// MARK: - Row

/// One flattened, depth-annotated row of the Planning outline — everything the
/// view needs to render an indented tree row without re-deriving anything.
public struct PlanningRow: Identifiable, Equatable, Sendable {
  public let id: PlanningNodeID
  /// Nesting depth from the forest roots (0 = a root area or top-level
  /// project), driving the row's leading indentation.
  public let depth: Int
  public let content: PlanningRowContent
  /// Whether this node has children at all under the *current* lens — drives
  /// whether a disclosure caret is shown. A container with children all pruned
  /// by ``PlanningFilter/available`` reports `false` here.
  public let hasChildren: Bool
  /// Whether the node is currently expanded (meaningful only when
  /// ``hasChildren``). A collapsed container still emits its own row; its
  /// descendants are simply omitted from the flattened list.
  public let isExpanded: Bool

  public init(
    id: PlanningNodeID,
    depth: Int,
    content: PlanningRowContent,
    hasChildren: Bool,
    isExpanded: Bool
  ) {
    self.id = id
    self.depth = depth
    self.content = content
    self.hasChildren = hasChildren
    self.isExpanded = isExpanded
  }
}

/// A row's payload by node kind. Container rows carry their whole domain value
/// (the view reads title + status off it); action rows also carry the
/// engage-visibility verdict that decides between an urgency readout and an
/// exclusion caption.
public enum PlanningRowContent: Equatable, Sendable {
  case area(Area)
  case project(Project)
  case action(Action, ActionEngagement)
}

// MARK: - Action engagement verdict

/// Why an action row shows what it shows on its trailing edge (README §3): a
/// live urgency readout when the action would appear in Engage, or a muted pill
/// naming why it's excluded when it wouldn't.
public enum ActionEngagement: Equatable, Sendable {
  /// The action is engage-visible; render its total urgency (the same number
  /// Engage shows).
  case engageVisible(score: Double)
  /// The action is present in the plan but excluded from Engage for this
  /// reason.
  case excluded(PlanningExclusion)
}

/// The reason an otherwise-shown action is excluded from Engage — the caption
/// (and icon) of the muted pill on its trailing edge. Best-effort and
/// single-valued: the most local reason wins (see
/// `PlanningModel.ScoringContext.exclusion(for:)`), because a row has space for
/// one caption, not a full trace (that is the Inspector's job).
public enum PlanningExclusion: Equatable, Sendable {
  /// A To-do action whose defer date hasn't passed — "defers <date>".
  case deferred(until: Date)
  /// A To-do action held by a live blocker — "blocked by <title>" when the
  /// blocker resolves, a bare "blocked" when it doesn't.
  case blocked(by: String?)
  /// DO-116: a To-do action whose own defer has passed and which has no
  /// direct blocker, yet is unavailable because an *ancestor project* has a
  /// future ``SharedModels/Project/deferDate`` of its own (and is otherwise
  /// Active and unblocked). Distinguished from ``inactiveAncestor`` ("Paused")
  /// because a deferred-but-Active project reads misleadingly as paused
  /// otherwise — it isn't paused, it just hasn't started yet.
  case ancestorDeferred(until: Date)
  /// A To-do action whose defer has passed and which has no direct blocker, yet
  /// is still unavailable — an ancestor project/area is on hold, retired, or
  /// itself blocked. "Paused" — the on-hold structure Planning exists to show.
  case inactiveAncestor
  /// A non-To-do action that simply isn't promoted to Engage yet (Backlog).
  case notEngageStatus(ActionStatusCategory)
  /// An action whose parent container no longer resolves — tombstoned, or a
  /// mid-chain break where an ancestor is missing (representable during a
  /// mid-sync window before a cascade-delete's per-descendant tombstones have
  /// all applied). The top-down forest walk would otherwise never visit it, so
  /// Planning — the surface whose whole premise is to reveal the structure
  /// Engage hides — would silently drop exactly the broken structure it exists
  /// to show. Surfaced instead as a top-level "Orphaned" leaf.
  case parentMissing
}

// MARK: - Internal tree

/// The recursive containment tree the model builds before flattening it to
/// ``PlanningRow``s — internal to the module (the view consumes only the flat
/// rows). A separate shape from ``PlanningRow`` because pruning
/// (``PlanningFilter/available``) is naturally recursive over children, whereas
/// the view wants a pre-order flattened list.
enum PlanningTreeNode: Equatable {
  case container(id: PlanningNodeID, content: PlanningRowContent, children: [PlanningTreeNode])
  case leaf(id: PlanningNodeID, action: Action, engagement: ActionEngagement)

  var id: PlanningNodeID {
    switch self {
    case .container(let id, _, _): return id
    case .leaf(let id, _, _): return id
    }
  }

  var isContainer: Bool {
    if case .container = self { return true }
    return false
  }

  var hasChildren: Bool {
    if case .container(_, _, let children) = self { return !children.isEmpty }
    return false
  }

  /// The flattened row's payload for this node.
  var rowContent: PlanningRowContent {
    switch self {
    case .container(_, let content, _): return content
    case .leaf(_, let action, let engagement): return .action(action, engagement)
    }
  }

  /// This node under `filter`, or `nil` if the lens drops it. `.all` keeps
  /// everything; `.available` keeps only engage-visible leaves and the
  /// containers that (recursively) still hold one.
  func pruned(by filter: PlanningFilter) -> PlanningTreeNode? {
    switch filter {
    case .all: return self
    case .available:
      switch self {
      case .leaf(_, _, let engagement):
        if case .engageVisible = engagement { return self }
        return nil
      case .container(let id, let content, let children):
        let survivors = children.compactMap { $0.pruned(by: filter) }
        guard !survivors.isEmpty else { return nil }
        return .container(id: id, content: content, children: survivors)
      }
    }
  }
}

// MARK: - Deterministic sibling ordering

/// The two keys the model sorts siblings by (title, then id) — one protocol so
/// areas, projects, and actions share a single generic comparator rather than
/// three near-identical sorts.
protocol PlanningTitled {
  var planningTitle: String { get }
  var planningSortID: UUID { get }
}

extension Area: PlanningTitled {
  var planningTitle: String { title }
  var planningSortID: UUID { id.rawValue }
}

extension Project: PlanningTitled {
  var planningTitle: String { title }
  var planningSortID: UUID { id.rawValue }
}

extension Action: PlanningTitled {
  var planningTitle: String { title }
  var planningSortID: UUID { id.rawValue }
}
