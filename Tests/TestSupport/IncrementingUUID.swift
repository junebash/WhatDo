import Foundation
import Synchronization

public func incrementingUUID() -> @Sendable () -> UUID {
  let counter = Mutex<UInt64>(0)
  return {
    let value = counter.withLock { value in
      defer { value += 1 }
      return value
    }
    return UUID(
      uuid: (
        0, 0, 0, 0, 0, 0, 0, 0, UInt8(truncatingIfNeeded: value >> 56),
        UInt8(truncatingIfNeeded: value >> 48), UInt8(truncatingIfNeeded: value >> 40),
        UInt8(truncatingIfNeeded: value >> 32), UInt8(truncatingIfNeeded: value >> 24),
        UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8),
        UInt8(truncatingIfNeeded: value)
      )
    )
  }
}
