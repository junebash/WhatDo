import Foundation

/// Values whose production implementations can be scoped for deterministic work.
///
/// Child tasks inherit the current context, while detached tasks do not. A context
/// scopes its generator closures; tasks that inherit the same closure also share
/// any state captured by that closure.
public struct Context: Sendable {
  public var date: @Sendable () -> Date
  public var uuid: @Sendable () -> UUID

  public init(
    date: @escaping @Sendable () -> Date = { Date() },
    uuid: @escaping @Sendable () -> UUID = { UUID() }
  ) {
    self.date = date
    self.uuid = uuid
  }

  @TaskLocal public static var current = Context()
}
