// The Review surface's SwiftUI layer (PRD §8.8). DO-25 ships the passive
// "needs review" list: the nodes whose next-review date has arrived, most
// overdue first, with a calm empty state when nothing is due. It is deliberately
// quiet — review is a tool you pick up, so this surface informs without nagging,
// and the shell shows an unobtrusive badge (``ReviewModel/dueCount``) beside it
// rather than a notification. The step-through review *session* (DO-26) layers
// onto this same model.

import Dependencies
import DesignSystem
import Foundation
import SharedModels
import SwiftUI

/// The Review surface: a list of the containers due for review, or a calm
/// caught-up state when none are.
public struct ReviewView: View {
  @State private var model: ReviewModel

  public init(model: ReviewModel = ReviewModel()) { _model = State(wrappedValue: model) }

  public var body: some View {
    List {
      if model.dueNodes.isEmpty {
        ContentUnavailableView(
          "Nothing to review", systemImage: LucideIcon.circleCheck.systemName,
          description: Text("Areas and projects show up here when their review date arrives."))
      } else {
        ForEach(model.dueNodes) { node in ReviewNodeRow(node: node) }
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
          DesignTokens.Typography.sans(DesignTokens.Typography.textSm, weight: .semibold))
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
    }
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
