// The Planning outline's SwiftUI layer (design handoff README §3): an indented,
// expand/collapse containment tree with a header All/Available segmented control
// and a collapse-all control. Container rows show an icon (Area = hexagon,
// Project = box; dimmed when on hold) + name + status dot; action rows show a
// completion checkbox + title + either a live urgency readout (if engage-
// visible) or a muted pill naming why the item is excluded — the deliberate
// counterpart to Engage's flat list, showing the deferred/blocked/on-hold
// structure Engage hides.
//
// Selection is threaded out through one `onSelect` closure (the same decoupling
// `InboxFeature/InboxView`'s `onClarify` uses): this module never touches the
// shell's inspector state directly — the composition root routes a
// ``PlanningNodeID`` to the right selection property. `selectedID` comes back in
// for row highlighting only.

import DatabaseClient
import Dependencies
import DesignSystem
import SharedModels
import SharedUtilities
import SwiftUI

// MARK: - Root

/// The Planning surface: header controls (via the toolbar, composing with the
/// shell's shared capture/inspector toolbar) over an indented outline `List`.
public struct PlanningView: View {
  @State private var model: PlanningModel
  private let selectedID: PlanningNodeID?
  private let onSelect: (PlanningNodeID) -> Void

  /// `onSelect` defaults to a no-op and `selectedID` to `nil` so previews and
  /// bare-construction tests work unchanged; the live composition root passes a
  /// real router to the shell's inspector selection and the current selection
  /// back for highlighting.
  public init(
    model: PlanningModel = PlanningModel(),
    selectedID: PlanningNodeID? = nil,
    onSelect: @escaping (PlanningNodeID) -> Void = { _ in }
  ) {
    _model = State(wrappedValue: model)
    self.selectedID = selectedID
    self.onSelect = onSelect
  }

  public var body: some View {
    List {
      if model.rows.isEmpty {
        ContentUnavailableView(
          "Nothing to plan yet",
          systemImage: LucideIcon.listTree.systemName,
          description: Text("Areas and projects you create show up here as an outline.")
        )
      } else {
        ForEach(model.rows) { row in
          PlanningRowView(
            row: row,
            isSelected: row.id == selectedID,
            onSelect: { onSelect(row.id) },
            onToggleExpansion: { model.toggleExpansion(row.id) },
            onComplete: { action in model.complete(action) }
          )
        }
      }
    }.toolbar {
      ToolbarItem {
        // Derived from the model's own `@State`/`@Observable` binding — never a
        // closure `Binding(get:set:)` (house rule).
        Picker("Show", selection: $model.filter) {
          ForEach(PlanningFilter.allCases, id: \.self) { filter in Text(filter.label).tag(filter) }
        }.pickerStyle(.segmented).help("Show all items, or only engage-available ones")
      }
      ToolbarItem {
        Button {
          if model.isFullyCollapsed { model.expandAll() } else { model.collapseAll() }
        } label: {
          Image(model.isFullyCollapsed ? .chevronRight : .listTree)
        }.help(model.isFullyCollapsed ? "Expand all" : "Collapse all")
      }
    }
  }
}

// MARK: - Row

/// One outline row, dispatched by node kind. Indentation is a leading pad from
/// ``PlanningRow/depth``; the whole row is a plain button that reports its
/// selection, with the disclosure caret and completion checkbox as nested
/// buttons so tapping them toggles/completes without also selecting.
private struct PlanningRowView: View {
  let row: PlanningRow
  let isSelected: Bool
  let onSelect: () -> Void
  let onToggleExpansion: () -> Void
  let onComplete: (Action) -> Void

  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: DesignTokens.Spacing.space1Point5) {
        indent
        caret
        content
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).listRowBackground(isSelected ? DesignTokens.Color.bgSubtle : Color.clear)
  }

  /// Leading indentation proportional to nesting depth (README's indented
  /// `OutlineGroup` look).
  private var indent: some View {
    Color.clear.frame(width: CGFloat(row.depth) * DesignTokens.Spacing.space4, height: 0)
  }

  /// The disclosure caret for containers with children, rotating open when
  /// expanded; a fixed-width spacer otherwise so titles stay aligned across
  /// rows with and without carets.
  @ViewBuilder private var caret: some View {
    if row.hasChildren {
      Button(action: onToggleExpansion) {
        Image(.chevronRight).font(.system(size: DesignTokens.Typography.text2xs)).foregroundStyle(
          DesignTokens.Color.textTertiary
        ).rotationEffect(.degrees(row.isExpanded ? 90 : 0))
      }.buttonStyle(.plain).frame(width: DesignTokens.Spacing.space3).accessibilityLabel(
        row.isExpanded ? "Collapse" : "Expand"
      )
    } else {
      Color.clear.frame(width: DesignTokens.Spacing.space3, height: 0)
    }
  }

  @ViewBuilder private var content: some View {
    switch row.content {
    case .area(let area):
      ContainerRowBody(
        icon: .hexagon,
        title: area.title,
        style: StatusStyle(area.status),
        isOnHold: area.status == .onHold
      )
    case .project(let project):
      ContainerRowBody(
        icon: .box,
        title: project.title,
        style: StatusStyle(project.status),
        isOnHold: project.status == .onHold
      )
    case .action(let action, let engagement):
      ActionRowBody(action: action, engagement: engagement, onComplete: { onComplete(action) })
    }
  }
}

/// A container (Area/Project) row's inner content: kind icon, semibold name,
/// status dot, and a quiet "hidden" glyph when on hold. On-hold containers dim
/// to `--text-faint` (README: "status is conveyed by icon dimming").
private struct ContainerRowBody: View {
  let icon: LucideIcon
  let title: String
  let style: StatusStyle
  let isOnHold: Bool

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space1Point5) {
      Image(icon).foregroundStyle(
        isOnHold ? DesignTokens.Color.textFaint : DesignTokens.Color.textTertiary
      )
      Text(title).font(
        DesignTokens.Typography.sans(DesignTokens.Typography.textSm, weight: .semibold)
      ).foregroundStyle(isOnHold ? DesignTokens.Color.textFaint : DesignTokens.Color.textPrimary)
      StatusPill(style, variant: .dot)
      if isOnHold {
        Image(.eyeOff).font(.system(size: DesignTokens.Typography.text2xs)).foregroundStyle(
          DesignTokens.Color.textFaint
        ).accessibilityLabel("On hold")
      }
      Spacer(minLength: 0)
    }
  }
}

/// An action row's inner content: a completion checkbox, the title, and a
/// trailing readout that is either the live urgency score (engage-visible) or a
/// muted exclusion pill naming why the item is held back.
private struct ActionRowBody: View {
  let action: Action
  let engagement: ActionEngagement
  let onComplete: () -> Void

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space2) {
      Button(action: onComplete) {
        Image(systemName: "circle").foregroundStyle(DesignTokens.Color.textTertiary)
      }.buttonStyle(.plain).help("Complete").accessibilityLabel("Complete")
      Text(action.title).font(DesignTokens.Typography.sans(DesignTokens.Typography.textSm))
      Spacer(minLength: DesignTokens.Spacing.space2)
      trailing
    }
  }

  @ViewBuilder private var trailing: some View {
    switch engagement {
    case .engageVisible(let score): UrgencyScore(provisionalScore: score)
    case .excluded(let reason): ExclusionPill(reason: reason)
    }
  }
}

/// The muted pill on an excluded action row (README §3: `Ban` "blocked by …",
/// `Clock` "defers …"). One quiet capsule, icon + short caption, so the reason
/// reads at a glance without competing with the engage-visible rows' urgency
/// bars.
private struct ExclusionPill: View {
  let reason: PlanningExclusion

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space1) {
      Image(icon).font(.system(size: DesignTokens.Typography.text2xs))
      Text(caption).font(DesignTokens.Typography.sans(DesignTokens.Typography.text2xs))
    }.foregroundStyle(DesignTokens.Color.textTertiary).padding(
      .horizontal,
      DesignTokens.Spacing.space2
    ).padding(.vertical, DesignTokens.Spacing.space0Point5).background(
      DesignTokens.Color.textTertiary.opacity(0.1),
      in: Capsule()
    )
  }

  private var icon: LucideIcon {
    switch reason {
    case .deferred: return .clock
    case .ancestorDeferred: return .clock
    case .blocked: return .ban
    case .inactiveAncestor: return .eyeOff
    case .notEngageStatus: return .workflow
    case .parentMissing: return .triangleAlert
    }
  }

  private var caption: String {
    switch reason {
    case .deferred(let date): return "Defers \(date.formatted(.dateTime.month().day()))"
    case .ancestorDeferred(let date):
      // DO-116: distinct from `.deferred`'s bare "Defers <date>" so it never
      // reads as the action's own defer date — this one belongs to an
      // ancestor project.
      return "Defers \(date.formatted(.dateTime.month().day())) (project)"
    case .blocked(let title): return title.map { "Blocked by \($0)" } ?? "Blocked"
    case .inactiveAncestor: return "Paused"
    case .notEngageStatus(let status): return StatusStyle(status).label
    case .parentMissing: return "Orphaned"
    }
  }
}

// MARK: - Previews

#Preview("Planning") {
  let _ = prepareDependencies { try? $0.bootstrapDatabase() }
  PlanningView().frame(width: 560, height: 640)
}
