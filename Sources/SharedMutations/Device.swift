import Foundation
import Tagged

/// Phantom tag for a device/author identifier (see ``DeviceID``).
public enum Device {}

/// Identifies the author of a ``Mutation`` — the device (and, transitively, the
/// user) that minted it.
///
/// v0.5 has a **single hardcoded user and no auth** (PRD §8.10): the server
/// hosts exactly one user, so every mutation is stamped with ``DeviceID/local``.
/// Real per-device identity arrives at v1.0; carrying the field now means that
/// upgrade adds no shape to the envelope.
public typealias DeviceID = Tagged<Device, UUID>

extension DeviceID {
  /// The one hardcoded device/author for v0.5.
  ///
  /// A fixed, well-known UUID (`…0001`) rather than a random one, so replaying
  /// the same log on any machine yields byte-identical mutations.
  public static let local = DeviceID(
    rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
  )
}
