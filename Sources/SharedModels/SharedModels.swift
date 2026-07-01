// SharedModels
//
// The domain value types both the client and the server speak. Everything here
// is a pure, platform-free value type — `Codable`, `Sendable`, `Equatable` — so
// the same shapes cross the sync boundary (SharedMutations / SharedAPI) and
// persist identically on either side.
//
// This is the first-vertical-slice subset of the PRD domain model (§8.1/§8.2):
// only `Action` and the fields the urgency sort needs. The Area/Project
// entities, links (blocks/relates-to), and the tag-coefficient table are
// deferred; see `Entities.swift` for the phantom stubs that keep parent
// references well-typed until those entities land.
