// The shell's top-level navigation cases (design handoff "Views" group). Pure
// data — no view code — so ``AppModel``'s `selectedView` and ``SidebarView``'s
// row list share one source of truth for the four destinations, their titles,
// and their SF Symbols.
//
// ``SidebarDestination/engage`` (DO-92 hosts ``ListFeature`` there unchanged)
// and ``SidebarDestination/inbox`` (DO-29 hosts ``InboxFeature`` there) route
// to real feature content, as do ``SidebarDestination/planning`` (DO-36's
// ``PlanningFeature``) and ``SidebarDestination/review`` (DO-25/DO-26's
// ``ReviewFeature``, whose needs-review badge count the shell reads from
// ``AppFeature/AppModel/review``).
//
// ``SidebarDestination/tags`` (DO-20) hosts the tag-management surface
// (`TagManagement.swift`) the identical way. It rides this same enum —
// rather than, say, a bespoke "which pane is the sidebar showing" flag —
// deliberately: DO-20's brief asks for a content-column swap driven "however
// the sidebar currently drives content," and this `Views` group is exactly
// that mechanism already, so a fifth full-content surface is one case, not a
// new selection concept. It is NOT part of the mutually-exclusive
// inspector-pane selection (``AppFeature/AppModel/selectedActionID``/
// ``AppFeature/AppModel/selectedContainerNode``) — those two answer "what is
// the inspector showing," a different axis than "what is the content column
// showing," and DO-20 was explicitly scoped to stay off that inspector axis
// so it doesn't collide with concurrent inspector work.
//
// ``SidebarDestination/settings`` (DO-21, `Settings.swift`) rides the
// identical mechanism, for the identical reason plus one more: macOS also
// gets a native `Settings` scene (⌘,, wired in `App/Sources/WhatDoApp.swift`)
// hosting the same `SettingsView`/`SettingsModel`, but iOS has no `Settings`
// scene concept at all (DO-15's iOS nav is still parked) — routing Settings
// through this same enum is what gives iOS a reachable entry point today
// without inventing a second, platform-specific navigation concept just for
// this one screen.
//
// That iOS entry point sat unbuilt from DO-21 through DO-122: `AppTabView`'s
// four-tab bar (DO-15) only ever routed to ``engage``/``planning``/``inbox``/
// ``review``, so ``tags`` and ``settings`` rendered correctly if reached but
// had no way to be reached on iOS. DO-122 closes that gap with a fifth
// "More" tab hosting every case ``iOSPrimaryTabs`` (below) excludes — see
// `AppTabView`'s doc comment for the tab-count reasoning (HIG's five-tab
// convention, and why a toolbar gear or folding Tags into Settings both lose
// to one more tab here).
public enum SidebarDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
  case engage
  case planning
  case inbox
  case review
  case tags
  case settings

  public var id: Self { self }

  /// The row's display title, sentence case per the design system's content
  /// guidelines.
  public var title: String {
    switch self {
    case .engage: return "Engage"
    case .planning: return "Planning"
    case .inbox: return "Inbox"
    case .review: return "Review"
    case .tags: return "Tags"
    case .settings: return "Settings"
    }
  }

  /// The SF Symbol standing in for the design handoff's Lucide glyph
  /// (`Zap`/`ListTree`/`Inbox`/`CircleCheck` respectively). ``tags`` and
  /// ``settings`` have no handoff glyph to translate (both postdate the
  /// design mock), so they use the conventional system glyph for their
  /// concept instead (``tags`` already matched the tag chips/pickers
  /// elsewhere; ``settings`` matches macOS's own gear glyph for its native
  /// `Settings` scene).
  public var systemImage: String {
    switch self {
    case .engage: return "bolt"
    case .planning: return "list.bullet.indent"
    case .inbox: return "tray"
    case .review: return "checkmark.circle"
    case .tags: return "tag"
    case .settings: return "gearshape"
    }
  }

  // MARK: - DO-122 iOS tab-bar placement

  /// The four destinations `AppTabView`'s bottom tab bar gives their own tab
  /// (DO-15 §13's primary surfaces, unchanged by DO-122). Kept as data here,
  /// not a hand-maintained array literal inside the `#if os(iOS)`-gated
  /// `AppTabView`, for two reasons: it lets ``iOSSecondaryDestinations``
  /// derive from it (below) rather than drift from it, and it lets
  /// `AppFeatureTests` — which builds on macOS and never sees
  /// `AppTabView`'s body — assert the partition covers every case without
  /// any UI-snapshot machinery.
  public static let iOSPrimaryTabs: [SidebarDestination] = [.engage, .planning, .inbox, .review]

  /// Every destination NOT in ``iOSPrimaryTabs`` — the fifth "More" tab's row
  /// list (DO-122: today `tags` and `settings`, both previously reachable on
  /// macOS's sidebar only). Derived as `allCases` minus ``iOSPrimaryTabs``,
  /// deliberately, rather than a second maintained literal: a destination
  /// added later and left out of ``iOSPrimaryTabs`` by omission still lands
  /// here automatically, so the tab bar can never go back to silently
  /// dropping a reachable destination the way `tags`/`settings` did before
  /// this ticket — the failure mode is defined out of existence rather than
  /// guarded against.
  public static let iOSSecondaryDestinations: [SidebarDestination] = allCases.filter {
    !iOSPrimaryTabs.contains($0)
  }
}
