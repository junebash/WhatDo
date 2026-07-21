import SharedModels
import SwiftUI

/// The eight lifecycle states the handoff's status pills distinguish
/// (README.md's fg/bg table), unified into one presentation-layer enum even
/// though three different domain types back it (``ActionStatusCategory``,
/// ``ProjectStatusCategory``, ``AreaStatusCategory``). ``StatusPill`` renders
/// against this type, not against any one domain enum, so it works
/// identically for an action row, a project row, and an area row — the
/// alternative (three near-identical `StatusPill` overloads, one per domain
/// type) would triple the color-mapping logic for no behavioral difference.
public enum StatusStyle: CaseIterable, Sendable, Equatable, Hashable {
  case triage
  case backlog
  case toDo
  case active
  case onHold
  case done
  case cancelled
  /// Areas' terminal state (they never "complete" — see
  /// ``AreaStatusCategory``); has no equivalent in the action/project
  /// lifecycles.
  case retired

  /// The muted foreground the handoff pairs with this status — used for the
  /// dot and, in the solid variant, the label text.
  public var foreground: Color {
    switch self {
    case .triage: DesignTokens.Color.triageFg
    case .backlog: DesignTokens.Color.backlogFg
    case .toDo: DesignTokens.Color.todoFg
    case .active: DesignTokens.Color.activeFg
    case .onHold: DesignTokens.Color.holdFg
    case .done: DesignTokens.Color.doneFg
    case .cancelled: DesignTokens.Color.cancelledFg
    case .retired: DesignTokens.Color.retiredFg
    }
  }

  /// The pale tint the handoff pairs with this status — the solid variant's
  /// pill background.
  public var background: Color {
    switch self {
    case .triage: DesignTokens.Color.triageBg
    case .backlog: DesignTokens.Color.backlogBg
    case .toDo: DesignTokens.Color.todoBg
    case .active: DesignTokens.Color.activeBg
    case .onHold: DesignTokens.Color.holdBg
    case .done: DesignTokens.Color.doneBg
    case .cancelled: DesignTokens.Color.cancelledBg
    case .retired: DesignTokens.Color.retiredBg
    }
  }

  /// Sentence-case label (README.md's content rule: "Sentence case
  /// everywhere" — no Title Case, even for a status name).
  public var label: String {
    switch self {
    case .triage: "Triage"
    case .backlog: "Backlog"
    case .toDo: "To do"
    case .active: "Active"
    case .onHold: "On hold"
    case .done: "Done"
    case .cancelled: "Cancelled"
    case .retired: "Retired"
    }
  }
}

// MARK: - Domain mappings

// One mapping per domain lifecycle enum, kept beside `StatusStyle` (not in
// SharedModels, which stays presentation-free) so a caller anywhere in the
// app can go straight from a synced status to a rendered pill:
// `StatusPill(StatusStyle(action.status))`.

extension StatusStyle {
  public init(_ status: ActionStatusCategory) {
    switch status {
    case .triage: self = .triage
    case .backlog: self = .backlog
    case .toDo: self = .toDo
    case .done: self = .done
    case .cancelled: self = .cancelled
    }
  }

  public init(_ status: ProjectStatusCategory) {
    switch status {
    case .active: self = .active
    case .onHold: self = .onHold
    case .done: self = .done
    case .cancelled: self = .cancelled
    }
  }

  public init(_ status: AreaStatusCategory) {
    switch status {
    case .active: self = .active
    case .onHold: self = .onHold
    case .retired: self = .retired
    }
  }
}
