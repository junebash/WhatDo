import Foundation
import SharedUtilities
import Tagged

/// The shipped High/Medium/Low energy-option set (PRD §8.2; DO-114) — what a
/// fresh store seeds so ``EnergyOption``'s picker isn't empty on first launch
/// (see ``AppFeature/ActionFieldsModel``'s empty-state fallback, which shows
/// "No energy levels configured yet" until at least one option exists).
///
/// Unlike ``ViewSpec/Preset``, `EnergyOption` carries no `isSeeded` flag: the
/// type is fully user-managed (freely renamed, reordered, or deleted — see
/// its own doc comment), so "which rows are seeded" is answered entirely by
/// this static well-known-id list, not a per-row column. A deleted default
/// option tombstones like any other row and — per the seeding mechanism's own
/// "exists locally in any state" rule — is never resurrected.
extension EnergyOption {
  /// High's stable, well-known id. Mirrors ``ViewSpec/Preset/todayID``'s
  /// pattern exactly: a fixed, well-formed UUID literal; the `?? UUID()`
  /// fallback exists only to keep this non-throwing and force-unwrap-free,
  /// and is never expected to actually trigger.
  public static let highID = EntityID<EnergyOption>(
    rawValue: UUID(uuidString: "00000000-0000-0000-0000-00000000EE01") ?? UUID()
  )

  /// Medium's stable, well-known id.
  public static let mediumID = EntityID<EnergyOption>(
    rawValue: UUID(uuidString: "00000000-0000-0000-0000-00000000EE02") ?? UUID()
  )

  /// Low's stable, well-known id.
  public static let lowID = EntityID<EnergyOption>(
    rawValue: UUID(uuidString: "00000000-0000-0000-0000-00000000EE03") ?? UUID()
  )

  /// A fixed, non-"now" creation timestamp shared by every shipped default.
  /// Two devices that each independently seed before ever syncing must mint
  /// **byte-identical** `create` payloads at each well-known id — using
  /// ``SharedUtilities/currentDate()`` here would make the two devices' seeds
  /// merely same-id, not same-content, for no benefit (nothing reads a seeded
  /// option's creation moment). The literal is arbitrary but stable across
  /// builds/relaunches.
  public static let shippedCreatedAt = Date(timeIntervalSince1970: 0)

  /// The shipped default set, in shipped display order (ascending
  /// `sortIndex`). What DO-114's seeder creates when absent, and what DO-110's
  /// "reset to default" restores a given well-known id's fields back to.
  public static let shippedDefaults: [EnergyOption] = [
    EnergyOption(id: highID, name: "High", sortIndex: 0, createdAt: shippedCreatedAt),
    EnergyOption(id: mediumID, name: "Medium", sortIndex: 1, createdAt: shippedCreatedAt),
    EnergyOption(id: lowID, name: "Low", sortIndex: 2, createdAt: shippedCreatedAt),
  ]
}
