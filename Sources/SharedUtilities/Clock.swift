import Dependencies
import Foundation

/// The current wall-clock time, resolved through the `swift-dependencies`
/// ``DependencyValues/date`` dependency.
///
/// Mutation timestamps, "planned date" urgency terms, and anything else that
/// needs "now" should go through this helper rather than calling `Date()`
/// directly, so tests can hold time fixed:
///
/// ```swift
/// withDependencies {
///   $0.date = .constant(Date(timeIntervalSince1970: 0))
/// } operation: {
///   currentDate() // always 1970-01-01T00:00:00Z
/// }
/// ```
public func currentDate() -> Date {
  @Dependency(\.date) var date
  return date()
}
