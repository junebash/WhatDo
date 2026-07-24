// The Review surface's SwiftUI layer (PRD §8.8). The passive "needs review"
// list (DO-25) is the resting state: the nodes whose next-review date has
// arrived, most overdue first, with a calm empty state when none are due. It is
// deliberately quiet — review is a tool you pick up, so this informs without
// nagging, and the shell shows an unobtrusive badge (``ReviewModel/dueCount``)
// rather than a notification. Tapping a row (or "Review all") opens the
// step-through session (DO-26); the toolbar's "Manage" opens the review-config
// editor so a node can be given a checklist and cadence in the first place.

import Dependencies
import DesignSystem
import Foundation
import SharedModels
import SwiftUI

/// The Review surface: the needs-review list, the step-through session it opens,
/// and the config editor — all over one ``ReviewModel``.
public struct ReviewView: View {
  @State private var model: ReviewModel
  @State private var showingConfig = false

  public init(model: ReviewModel = ReviewModel()) { _model = State(wrappedValue: model) }

  public var body: some View {
    Group { if model.session != nil { ReviewSessionView(model: model) } else { reviewList } }.sheet(
      isPresented: $showingConfig
    ) { ReviewConfigView(model: model) }
  }

  /// The resting needs-review list plus the toolbar that opens a session or the
  /// config editor.
  private var reviewList: some View {
    List {
      if let errorMessage = model.errorMessage {
        Text(errorMessage).font(DesignTokens.Typography.sans(DesignTokens.Typography.textSm))
          .foregroundStyle(.red)
      }
      if model.dueNodes.isEmpty {
        ContentUnavailableView(
          "Nothing to review",
          systemImage: LucideIcon.circleCheck.systemName,
          description: Text("Areas and projects show up here when their review date arrives.")
        )
      } else {
        ForEach(model.dueNodes) { node in
          Button {
            model.beginSession(startingAt: node)
          } label: {
            ReviewNodeRow(node: node)
          }.buttonStyle(.plain)
        }
      }
    }.toolbar {
      ToolbarItem {
        Button {
          model.beginSession()
        } label: {
          Label("Review all", systemImage: LucideIcon.circleCheck.systemName)
        }.disabled(model.dueNodes.isEmpty).help("Step through everything due for review")
      }
      ToolbarItem {
        Button {
          showingConfig = true
        } label: {
          Label("Manage reviews", systemImage: "slider.horizontal.3")
        }.help("Set review checklists and frequency")
      }
    }
  }
}

/// One needs-review row: kind icon, title, how overdue it is, and the number of
/// checklist prompts waiting — enough to decide whether to pick it up now.
struct ReviewNodeRow: View {
  let node: ReviewNode
  @Dependency(\.date) private var date

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space2) {
      Image(node.kind == .area ? .hexagon : .box).foregroundStyle(DesignTokens.Color.textTertiary)
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space0Point5) {
        Text(node.title).font(
          DesignTokens.Typography.sans(DesignTokens.Typography.textSm, weight: .semibold)
        )
        if let caption = dueCaption {
          Text(caption).font(DesignTokens.Typography.sans(DesignTokens.Typography.text2xs))
            .foregroundStyle(DesignTokens.Color.textTertiary)
        }
      }
      Spacer(minLength: DesignTokens.Spacing.space2)
      if !node.reviewChecklist.isEmpty {
        let count = node.reviewChecklist.count
        Text(count == 1 ? "1 prompt" : "\(count) prompts").font(
          DesignTokens.Typography.sans(DesignTokens.Typography.text2xs)
        ).foregroundStyle(DesignTokens.Color.textTertiary)
      }
    }.contentShape(Rectangle())
  }

  /// "Due today" / "Due 3 days ago" — a soft, non-alarming phrasing of how long
  /// this node has been waiting. `nil` only if the node carries no review date,
  /// which a due node never does.
  private var dueCaption: String? {
    guard let reviewDate = node.reviewDate else { return nil }
    let days = Calendar.current.dateComponents([.day], from: reviewDate, to: date.now).day ?? 0
    switch days {
    case ..<1: return "Due today"
    case 1: return "Due yesterday"
    default: return "Due \(days) days ago"
    }
  }
}

// MARK: - Previews

#Preview("Review") {
  let _ = prepareDependencies { try? $0.bootstrapDatabase() }
  ReviewView().frame(width: 560, height: 640)
}
