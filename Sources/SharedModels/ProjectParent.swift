import SharedUtilities
import Tagged

/// The container a ``Project`` is filed under (PRD §8.1).
///
/// A project's parent is exactly one of another Project (sub-projects) or an
/// Area — mirroring ``ActionParent``. Encoding the choice as an enum makes
/// "which kind of container?" unrepresentable-when-wrong rather than a runtime
/// check, and it stays extensible if the set of legal parents grows.
///
/// A `nil` parent on a ``Project`` means it is a top-level project. Cycle
/// prevention for project-under-project nesting is enforced by the
/// mutation/validation layer, not by this type.
public enum ProjectParent: Codable, Sendable, Equatable, Hashable {
  case project(EntityID<Project>)
  case area(EntityID<Area>)
}
