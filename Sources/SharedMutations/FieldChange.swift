import Foundation
import SharedModels
import SharedUtilities
import Tagged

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
/// not an area's ``SharedModels/Area/parent`` `ID<Area>?`), so a single case
/// couldn't stay fully typed; and a distinct case lets each fold's `switch`
/// route a write to the one projection that owns it with no ambiguity.
///
/// Note this is orthogonal to ``fieldKey``: the *keys* can safely collide
/// across kinds today (both `.title` and `.projectTitle` key `"title"`)
/// simply because nothing yet resolves last-writer-wins *by* `fieldKey` —
/// only `Mutation`'s own fold (keyed by full `FieldChange` case, not by the
/// string) and this repo's tests read it. It is **not** true that different
/// kinds have disjoint ids: `Mutation.convertToProject`/`.convertToAction`
/// (see `Mutation.swift`) convert an entity in place under its existing id,
/// so one UUID can carry an action-era `.title` write and a project-era
/// `.projectTitle` write, both keyed `"title"`. That's harmless *now*
/// because `fieldKey` isn't consumed by any fold. If per-`fieldKey`
/// last-writer-wins is ever implemented, the keys must be namespaced per
/// kind (e.g. `"title"` vs `"project.title"` vs `"area.title"`) so a
/// same-id convert can't let a stale action-era write clobber, or be
/// clobbered by, a project-era one.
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

  /// Set a project's title.
  case projectTitle(String)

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

  /// Set an area's title.
  case areaTitle(String)

  /// Set an area's lifecycle category.
  case areaStatus(AreaStatusCategory)

  /// Set (or clear) an area's parent area. Areas nest only under other areas
  /// (PRD §8.1), so the payload is a plain `ID<Area>?` rather than a parent enum.
  case areaParent(ID<Area>?)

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
    case .projectTitle: return "title"
    case .projectStatus: return "status"
    case .projectParent: return "parent"
    case .projectDueDate: return "dueDate"
    case .projectDeferDate: return "deferDate"
    case .projectPlannedDate: return "plannedDate"
    case .areaTitle: return "title"
    case .areaStatus: return "status"
    case .areaParent: return "parent"
    }
  }
}
