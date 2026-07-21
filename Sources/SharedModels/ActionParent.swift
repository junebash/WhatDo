import SharedUtilities
import Tagged

/// The container an ``Action`` is filed under (PRD §8.1).
///
/// An action's parent is exactly one of a Project or an Area — never a floating
/// action and never another Area-only relationship. Encoding the choice as an
/// enum makes "which kind of container?" unrepresentable-when-wrong rather than
/// a runtime check, and it stays extensible if the set of legal parents grows.
///
/// A `nil` parent on an ``Action`` is legal **only while the action is in
/// Triage** (PRD §8.4); that invariant is enforced by the mutation/validation
/// layer, not by this type.
public enum ActionParent: Codable, Sendable, Equatable, Hashable {
  case project(EntityID<Project>)
  case area(EntityID<Area>)
}
