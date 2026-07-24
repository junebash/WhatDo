import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// The engage-visibility predicate (PRD §8.5, DO-41): the default filter for
/// what shows up in an engage list, one axis beyond ``Availability``'s
/// derived per-action gate.
///
/// ```
/// visible ⟺
///     action.category = To Do
///   ∧ defer/available date has passed (or none)
///   ∧ action is not blocked
///   ∧ every ancestor project = Active
///   ∧ every ancestor area    = Active
/// ```
///
/// The last three conjuncts are exactly ``Availability/isAvailable(for:now:actionsByID:blocksLinks:)``;
/// this type adds only the status axis on top, plus DO-41's `includeInbox`
/// escape hatch for Triage.
///
/// This wholesale-replaces the ``ListFeature`` gate that shipped with DO-95,
/// which had a live bug (DO-112): its ancestor walk returned eligible the
/// instant it reached an **area**, without checking that area's own status —
/// so an Active project filed under an On Hold or Retired area still showed
/// in engage, contrary to PRD §8.5's "every ancestor area = Active"
/// conjunct. ``Availability``'s ancestor walk checks every node's status,
/// area or project alike, closing that gap.
///
/// **Triage / `includeInbox`.** PRD §8.6 makes "include Triage items" a
/// per-View axis (`View = (filter, sort, grouping, display mode,
/// include-inbox flag)`, defaulted **on** for new presets) — not a global
/// admit baked into the predicate. The code this replaces baked one in
/// anyway: a parentless Triage action fell through its ancestor walk
/// untouched and was unconditionally visible. Modeling that correctly means
/// the predicate itself must NOT admit Triage by default (`includeInbox`
/// defaults to `false` — the literal §8.5 predicate above, which names only
/// `To Do`) while still giving a caller a documented, explicit way to admit
/// it. ``ListFeature`` has no View/preset infrastructure yet — that lands
/// with DO-38 — so its one hardcoded engage list passes `includeInbox: true`
/// today, preserving the pre-existing user-visible behavior (Triage items
/// show up in the only list surface that exists) rather than regressing it;
/// once DO-38's per-preset flag lands, that call site threads the real flag
/// through instead of a hardcoded `true`.
public enum EngageVisibility {
  /// Whether `context.action` is visible in an engage list at `now`.
  public static func isVisible(
    for context: UrgencyContext,
    now: Date,
    includeInbox: Bool = false,
    actionsByID: [EntityID<Action>: Action] = [:],
    blocksLinks: [BlocksLink] = []
  ) -> Bool {
    let status = context.action.status
    guard status == .toDo || (includeInbox && status == .triage) else { return false }
    return Availability.isAvailable(
      for: context,
      now: now,
      actionsByID: actionsByID,
      blocksLinks: blocksLinks
    )
  }

  /// Convenience for callers with only an `Action` in hand — mirrors
  /// ``Availability/isAvailable(for:now:)``.
  public static func isVisible(for action: Action, now: Date, includeInbox: Bool = false) -> Bool {
    isVisible(for: UrgencyContext(action: action), now: now, includeInbox: includeInbox)
  }
}

extension Sequence where Element == UrgencyContext {
  /// The ``UrgencyContext``-keyed analogue of
  /// ``Sequence/sortedByUrgency(now:scorer:)`` (`Element == Action`):
  /// descending urgency, ties broken by `id`, but scored with each context's
  /// own resolved ancestor maps so ``InheritanceTerm``'s contribution is
  /// live in the sort, not silently zero. A caller with ancestor chains to
  /// hand (e.g. ``ListFeature``, once it resolves `areasByID`/`projectsByID`
  /// per action) should sort contexts through this rather than mapping down
  /// to bare `Action`s first and losing the chain data the sort needs.
  public func sortedByUrgency(now: Date, scorer: UrgencyScorer = .standard()) -> [UrgencyContext] {
    map { context in (context, scorer.score(for: context, now: now)) }.sorted { lhs, rhs in
      if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
      return lhs.0.action.id < rhs.0.action.id
    }.map(\.0)
  }
}
