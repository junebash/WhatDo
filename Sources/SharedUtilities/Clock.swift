import Foundation

/// The current wall-clock time, resolved through ``Context/date``.
///
/// Mutation timestamps, "planned date" urgency terms, and anything else that
/// needs "now" should go through this helper rather than calling `Date()`
/// directly, so tests can hold time fixed:
///
/// ```swift
/// var context = Context.current
/// context.date = { Date(timeIntervalSince1970: 0) }
/// Context.$current.withValue(context) {
///   currentDate() // always 1970-01-01T00:00:00Z
/// }
/// ```
public func currentDate() -> Date { Context.current.date() }
