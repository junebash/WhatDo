// Phantom tags for entities whose full shape is deferred past the first
// vertical slice (PRD §8.1). They carry no members and are never instantiated;
// they exist only so a typed identifier like `ID<Area>` is distinct from
// `ID<Project>` and `ID<Action>` at compile time. When the Area entity lands
// in a later issue, this becomes a real value type and every existing
// `ID<Area>` keeps its meaning unchanged. (Project has already been promoted;
// see Project.swift.)

/// Phantom tag for the Area entity (full entity deferred; see PRD §8.1).
public enum Area {}
