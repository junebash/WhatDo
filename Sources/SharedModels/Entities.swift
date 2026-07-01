// Phantom tags for entities whose full shape is deferred past the first
// vertical slice (PRD §8.1). They carry no members and are never instantiated;
// they exist only so a typed identifier like `ID<Project>` is distinct from
// `ID<Area>` and `ID<Action>` at compile time. When the Project and Area
// entities land in a later issue, these become real value types and every
// existing `ID<Project>` / `ID<Area>` keeps its meaning unchanged.

/// Phantom tag for the Project entity (full entity deferred; see PRD §8.1).
public enum Project {}

/// Phantom tag for the Area entity (full entity deferred; see PRD §8.1).
public enum Area {}
