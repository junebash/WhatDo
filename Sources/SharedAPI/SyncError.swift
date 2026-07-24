import Foundation
import SharedMutations
import SharedUtilities
import Tagged

/// Why the server refused to order a single pushed ``SharedMutations/Mutation``.
///
/// Sync is optimistic: the client applies a write locally, then pushes it. If the
/// server rejects it the client must roll that write back — never silently
/// (PRD §8.10). This enum is the *reason* carried on the reject path so the
/// client can explain (and, later, react to) each rejection rather than just
/// dropping it.
///
/// It is `Codable` (it crosses the wire inside ``RejectedMutation``) and its raw
/// wire form is a tagged string, so adding a case is a non-breaking extension and
/// unknown future reasons still round-trip through ``other(_:)``.
public enum SyncRejectionReason: Sendable, Equatable, Hashable {
  /// Applying the mutation would introduce a parent/child cycle (e.g. an action
  /// made its own ancestor). Cycles are rejected, not silently broken.
  case cycle

  /// The mutation references an entity the server has already tombstoned; a
  /// deleted entity ignores all later writes and cannot be recreated
  /// (PRD §8.10).
  case tombstonedReference

  /// The mutation targets an entity the server has never seen — e.g. a
  /// `setFields` against an action that was never `create`d.
  case unknownEntity

  /// The operation is invalid for the target's ``SharedMutations/EntityKind``
  /// (e.g. a `createAction` op against the coefficient config).
  case malformedOperation

  /// The mutation would leave an action with no parent while its resulting
  /// status is non-Triage (PRD §8.1/§8.4). There are no floating actions:
  /// Triage is the only category in which an action may be parentless.
  case missingParent

  /// A live entity of a different kind already occupies this id (FU-08) — a
  /// convert whose destination kind is already live, or a create at an id a
  /// foreign kind already occupies.
  case kindConflict

  /// A `convertToAction` would orphan the live children still filed under the
  /// project it strips away (FU-03). Refused rather than silently dangling them
  /// until §8.10's cascade-delete lands.
  case wouldOrphanChildren

  /// A project/area status write would move it into a terminal category while
  /// it still has a live, non-terminal descendant (PRD §8.4, DO-39). The client
  /// pairs this with a "Cancel remaining N" bulk-resolve offer, not a dead end.
  case terminalRequiresResolvedDescendants

  /// A rejection reason not covered by the cases above. Carries a
  /// human-readable detail and lets an older client decode a newer server's
  /// reason without failing.
  case other(String)
}

extension SyncRejectionReason: Codable {
  /// A `CodingKey` with an arbitrary string value, used in place of a
  /// fixed-rawValue `CodingKeys` enum so decoding can inspect the wire's key
  /// name even when it isn't one of our known cases.
  ///
  /// A fixed-rawValue enum silently drops any key not in its case list from
  /// `container.allKeys`, which would make the unknown-reason fallback below
  /// unreachable.
  private struct WireKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }

    init?(intValue: Int) { nil }
  }

  /// An empty payload for the no-associated-value cases, so they encode as
  /// `{"caseName": {}}` — matching what synthesized `Codable` produced.
  private struct EmptyPayload: Encodable {}

  /// Decodes the tagged-string wire form, degrading any case-name key this
  /// build doesn't recognize to ``other(_:)`` instead of throwing — the wire
  /// contract this type's doc comment promises.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: WireKey.self)
    guard let key = container.allKeys.first else {
      throw DecodingError.dataCorruptedError(
        forKey: WireKey(stringValue: ""),
        in: container,
        debugDescription: "SyncRejectionReason payload has no case key."
      )
    }

    switch key.stringValue {
    case "cycle": self = .cycle
    case "tombstonedReference": self = .tombstonedReference
    case "unknownEntity": self = .unknownEntity
    case "malformedOperation": self = .malformedOperation
    case "missingParent": self = .missingParent
    case "kindConflict": self = .kindConflict
    case "wouldOrphanChildren": self = .wouldOrphanChildren
    case "terminalRequiresResolvedDescendants": self = .terminalRequiresResolvedDescendants
    case "other":
      let nested = try container.nestedContainer(keyedBy: WireKey.self, forKey: key)
      let detail = try nested.decode(String.self, forKey: WireKey(stringValue: "_0"))
      self = .other(detail)
    default:
      // An unknown future case name: try to recover a human-readable detail
      // from a nested `_0` string, then a bare string value, then fall back
      // to the key's own name.
      if let nested = try? container.nestedContainer(keyedBy: WireKey.self, forKey: key),
        let detail = try? nested.decode(String.self, forKey: WireKey(stringValue: "_0"))
      {
        self = .other(detail)
      } else if let detail = try? container.decode(String.self, forKey: key) {
        self = .other(detail)
      } else {
        self = .other(key.stringValue)
      }
    }
  }

  /// Encodes the tagged-string wire form. Mirrors the shape synthesized
  /// `Codable` would have produced, so already-serialized payloads for the
  /// known cases are unchanged.
  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: WireKey.self)
    switch self {
    case .cycle: try container.encode(EmptyPayload(), forKey: WireKey(stringValue: "cycle"))
    case .tombstonedReference:
      try container.encode(EmptyPayload(), forKey: WireKey(stringValue: "tombstonedReference"))
    case .unknownEntity:
      try container.encode(EmptyPayload(), forKey: WireKey(stringValue: "unknownEntity"))
    case .malformedOperation:
      try container.encode(EmptyPayload(), forKey: WireKey(stringValue: "malformedOperation"))
    case .missingParent:
      try container.encode(EmptyPayload(), forKey: WireKey(stringValue: "missingParent"))
    case .kindConflict:
      try container.encode(EmptyPayload(), forKey: WireKey(stringValue: "kindConflict"))
    case .wouldOrphanChildren:
      try container.encode(EmptyPayload(), forKey: WireKey(stringValue: "wouldOrphanChildren"))
    case .terminalRequiresResolvedDescendants:
      try container.encode(
        EmptyPayload(),
        forKey: WireKey(stringValue: "terminalRequiresResolvedDescendants")
      )
    case .other(let detail):
      var nested = container.nestedContainer(
        keyedBy: WireKey.self,
        forKey: WireKey(stringValue: "other")
      )
      try nested.encode(detail, forKey: WireKey(stringValue: "_0"))
    }
  }
}

extension SyncRejectionReason {
  /// Lift a ``SharedMutations/MutationRejectionReason`` — the
  /// ``ServerDatabase/MutationStore``'s pure, storage-layer verdict (JB-260) —
  /// into the wire reason a ``RejectedMutation`` carries.
  public init(_ reason: MutationRejectionReason) {
    switch reason {
    case .tombstonedReference: self = .tombstonedReference
    case .unknownEntity: self = .unknownEntity
    case .malformedOperation: self = .malformedOperation
    case .missingParent: self = .missingParent
    case .cycle: self = .cycle
    case .kindConflict: self = .kindConflict
    case .wouldOrphanChildren: self = .wouldOrphanChildren
    case .terminalRequiresResolvedDescendants: self = .terminalRequiresResolvedDescendants
    }
  }
}

/// A single mutation the server refused, paired with the reason.
///
/// The push response returns these alongside the accepted ids so the client can
/// match each rejection back to the local write it must roll back (keyed by
/// ``SharedMutations/Mutation/id``).
public struct RejectedMutation: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// The id of the pushed ``SharedMutations/Mutation`` that was rejected.
  public var id: EntityID<Mutation>

  /// Why it was rejected.
  public var reason: SyncRejectionReason

  public init(id: EntityID<Mutation>, reason: SyncRejectionReason) {
    self.id = id
    self.reason = reason
  }
}
