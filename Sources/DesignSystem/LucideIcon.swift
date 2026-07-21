import SwiftUI

/// The handoff's icon set: Lucide (lucide.dev), 24×24 grid, 2px stroke, round
/// caps/joins, no fill (`design_handoff_whatdo_macos/README.md` §Iconography).
/// This enum names every Lucide glyph the handoff's screen descriptions call
/// out by name and maps each to its nearest SF Symbol, so a SwiftUI view
/// writes `Image(.hexagon)` instead of a bare, unchecked
/// `Image(systemName: "hexagon")` string literal scattered across call sites.
///
/// Membership is deliberately the handoff's *named* icons, not a speculative
/// full Lucide catalog — extend this enum (one case + one `systemName` arm)
/// the next time a screen names a new Lucide glyph, following the same
/// pattern, rather than pre-guessing icons no screen has specified yet.
public enum LucideIcon: String, CaseIterable, Sendable {
  /// Blocked-reason pill on a Planning action row ("blocked by …").
  case ban
  /// Project container rows (Sidebar tree, Planning, Review card type icon).
  case box
  /// Example mapping the handoff gives for a date-and-time glyph.
  case calendarClock
  /// Review view icon; the sidebar's Review nav item.
  case circleCheck
  /// Defer-reason pill on a Planning action row ("defers tomorrow").
  case clock
  /// Inbox's "file into…" clarify affordance.
  case cornerDownRight
  /// The engage filter row's "deferred & blocked are hidden" chip; on-hold
  /// container rows in Planning.
  case eyeOff
  /// Area container rows (Sidebar tree, Planning, Review card type icon).
  case hexagon
  /// Inbox's sidebar nav item.
  case inbox
  /// The Inspector's toolbar toggle button.
  case info
  /// Planning's sidebar nav item.
  case listTree
  /// Tag chips (inline fields, tag picker).
  case tag
  /// The Inspector field grid's Status row glyph — deliberately not a circle,
  /// so it doesn't read as another status dot.
  case workflow
  /// A "something is structurally wrong here" marker — Planning's orphaned
  /// (parent-missing) action pill.
  case triangleAlert
  /// Engage's sidebar nav item.
  case zap
  /// Expand/collapse carets (Planning tree, Sidebar collapsible groups) — not
  /// itself named in the handoff's Lucide list, but its rotate-on-expand
  /// behavior is (README.md, Motion); `chevron.right` is the unambiguous SF
  /// Symbol for a caret that rotates open.
  case chevronRight
  /// Add-child / add-detail affordances ("+ icon" on Capture, trailing "+" on
  /// container rows, "+ tag") — not itself named in the handoff's Lucide
  /// list, but described repeatedly and unambiguous as a plain `+` glyph.
  case plus

  /// The nearest SF Symbol, per the handoff's own worked examples where given
  /// (`Hexagon`→`hexagon`, `Box`→`shippingbox`, `Zap`→`bolt`,
  /// `ListTree`→`list.bullet.indent`, `Inbox`→`tray`,
  /// `CircleCheck`→`checkmark.circle`, `Info`→`info.circle`,
  /// `EyeOff`→`eye.slash`, `CalendarClock`→`calendar.badge.clock`) and a
  /// reasonable nearest match for the remainder, which the handoff names but
  /// leaves unmapped.
  public var systemName: String {
    switch self {
    case .ban: "nosign"
    case .box: "shippingbox"
    case .calendarClock: "calendar.badge.clock"
    case .circleCheck: "checkmark.circle"
    case .clock: "clock"
    case .cornerDownRight: "arrow.turn.down.right"
    case .eyeOff: "eye.slash"
    case .hexagon: "hexagon"
    case .inbox: "tray"
    case .info: "info.circle"
    case .listTree: "list.bullet.indent"
    case .tag: "tag"
    // "a lifecycle glyph" per the handoff — a cyclic-arrow reads as a
    // lifecycle/workflow indicator without doubling as another status dot.
    case .workflow: "arrow.triangle.2.circlepath"
    case .triangleAlert: "exclamationmark.triangle"
    case .zap: "bolt"
    case .chevronRight: "chevron.right"
    case .plus: "plus"
    }
  }
}

extension Image {
  /// A `SwiftUI.Image` for a ``LucideIcon``, so call sites read
  /// `Image(.hexagon)` and can't typo the underlying SF Symbol name.
  public init(_ icon: LucideIcon) { self.init(systemName: icon.systemName) }
}
