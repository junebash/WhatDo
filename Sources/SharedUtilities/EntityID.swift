import Foundation
import Tagged

/// A stable, client-generated entity identifier.
///
/// Every synced entity (actions, projects, areas, tags, links, ...) carries a
/// UUID assigned at creation, offline, per PRD §8.10. `EntityID<Tag>` phantom-types
/// that UUID so identifiers for different entities can't be mixed up at
/// compile time, e.g. `EntityID<Action>` vs. `EntityID<Tag>`.
public typealias EntityID<Entity> = Tagged<Entity, UUID>

extension Tagged where RawValue == UUID {
  /// Generates a new identifier using the current ``Context/uuid`` generator.
  ///
  /// This is the one true way to mint entity IDs in the app: it goes through
  /// ``Context``, so tests can supply a deterministic UUID generator instead
  /// of using random identifiers.
  ///
  /// ```swift
  /// var context = Context.current
  /// context.uuid = { UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) }
  /// Context.$current.withValue(context) {
  ///   EntityID<Action>.generate() // EntityID<Action>(00000000-0000-0000-0000-000000000000)
  /// }
  /// ```
  public static func generate() -> Self { Self(rawValue: Context.current.uuid()) }
}
