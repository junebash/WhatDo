// SharedModels
//
// The domain value types both the client and the server speak. Everything here
// is a pure, platform-free value type — `Codable`, `Sendable`, `Equatable` — so
// the same shapes cross the sync boundary (SharedMutations / SharedAPI) and
// persist identically on either side.
//
// This began as the first-vertical-slice subset of the PRD domain model
// (§8.1/§8.2): only `Action` and the fields the urgency sort needs. `Action`,
// `Project`, and `Area` are now all real entities; links (blocks/relates-to)
// and the tag-coefficient table remain deferred.
