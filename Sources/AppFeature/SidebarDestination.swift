// The shell's top-level navigation cases (design handoff "Views" group). Pure
// data — no view code — so ``AppModel``'s `selectedView` and ``SidebarView``'s
// row list share one source of truth for the four destinations, their titles,
// and their SF Symbols.
//
// ``SidebarDestination/engage`` (DO-92 hosts ``ListFeature`` there unchanged)
// and ``SidebarDestination/inbox`` (DO-29 hosts ``InboxFeature`` there) route
// to real feature content; ``SidebarDestination/planning``/
// ``SidebarDestination/review`` remain navigation stubs — their content and
// any review-due counts are later, not-yet-filed Linear items, not shell
// scaffolding.
public enum SidebarDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
  case engage
  case planning
  case inbox
  case review

  public var id: Self { self }

  /// The row's display title, sentence case per the design system's content
  /// guidelines.
  public var title: String {
    switch self {
    case .engage: return "Engage"
    case .planning: return "Planning"
    case .inbox: return "Inbox"
    case .review: return "Review"
    }
  }

  /// The SF Symbol standing in for the design handoff's Lucide glyph
  /// (`Zap`/`ListTree`/`Inbox`/`CircleCheck` respectively).
  public var systemImage: String {
    switch self {
    case .engage: return "bolt"
    case .planning: return "list.bullet.indent"
    case .inbox: return "tray"
    case .review: return "checkmark.circle"
    }
  }
}
