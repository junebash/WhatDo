import Foundation
import SharedModels

/// A single per-field write: one field key set to one new value.
///
/// This is the payload the ``Operation/setFields(_:)`` op kind carries. Modeling
/// each write as a typed case (rather than a stringly-typed `[String: Any]`) is
/// what makes per-field last-writer-wins both type-safe and replayable: the
/// server can track a winning writer per ``fieldKey`` without ever decoding a
/// value into `Any`, and the client can apply a change to a materialized value
/// with no casting.
///
/// The cases span the two entity kinds the slice touches
/// (PRD §8.11): the ``SharedModels/Action`` fields, plus the per-priority
/// coefficient that lives on the ``EntityKind/coefficientConfig`` entity. A
/// change is only meaningful against the matching ``EntityKind``; the
/// ``Mutation`` factory methods pair them correctly.
public enum FieldChange: Codable, Sendable, Equatable, Hashable {
  /// Set an action's title.
  case title(String)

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

  /// Set the urgency multiplier the user assigned to a priority level. Lives on
  /// the coefficient-config entity, keyed per priority so each level is its own
  /// independently last-written field.
  case coefficient(Priority, Double)

  /// A stable string key naming the field this change writes.
  ///
  /// This is the granularity at which last-writer-wins resolves: two mutations
  /// that write the *same* `fieldKey` conflict; two that write different keys
  /// commute. Per-priority coefficients get distinct keys so setting `.high`
  /// never clobbers `.low`. The strings are stable wire/storage identifiers.
  public var fieldKey: String {
    switch self {
    case .title: return "title"
    case .status: return "status"
    case .priority: return "priority"
    case .parent: return "parent"
    case .dueDate: return "dueDate"
    case .deferDate: return "deferDate"
    case .plannedDate: return "plannedDate"
    case .coefficient(let priority, _): return "coefficient.\(priority.rawValue)"
    }
  }
}
