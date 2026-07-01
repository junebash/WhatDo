import Dependencies
import Foundation
import Tagged

/// A stable, client-generated entity identifier.
///
/// Every synced entity (actions, projects, areas, tags, links, ...) carries a
/// UUID assigned at creation, offline, per PRD §8.10. `ID<Tag>` phantom-types
/// that UUID so identifiers for different entities can't be mixed up at
/// compile time, e.g. `ID<Action>` vs. `ID<Tag>`.
public typealias ID<Entity> = Tagged<Entity, UUID>

extension Tagged where RawValue == UUID {
  /// Generates a new identifier using the current ``DependencyValues/uuid``
  /// dependency.
  ///
  /// This is the one true way to mint entity IDs in the app: it goes through
  /// `swift-dependencies`, so tests can override `\.uuid` (e.g. with
  /// `.incrementing` or `.constant(_:)`) to get deterministic identifiers
  /// instead of random ones.
  ///
  /// ```swift
  /// withDependencies {
  ///   $0.uuid = .incrementing
  /// } operation: {
  ///   ID<Action>.generate() // ID<Action>(00000000-0000-0000-0000-000000000000)
  /// }
  /// ```
  public static func generate() -> Self {
    @Dependency(\.uuid) var uuid
    return Self(rawValue: uuid())
  }
}
