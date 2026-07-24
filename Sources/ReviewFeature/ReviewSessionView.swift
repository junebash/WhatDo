// The step-through review session (PRD §8.8, DO-26): present one due node's
// checklist, let the user mark it reviewed (advancing its next-review date by
// its frequency) or skip it, and step through the whole due set in order. The
// checklist prompts are *questions to consider*, not mechanical field-checks —
// the tick beside each is a transient aid the user can use to track their own
// thinking, deliberately not persisted (PRD §8.8).

import DesignSystem
import Foundation
import SharedModels
import SwiftUI

/// The active review session over a ``ReviewModel``: the current node's
/// checklist plus mark-reviewed / skip / end controls, or a completion state
/// once the due set is exhausted.
struct ReviewSessionView: View {
  let model: ReviewModel

  /// Which prompts the user has ticked for the *current* node — transient, reset
  /// as the session steps to the next node (never written to the store).
  @State private var checkedPrompts: Set<Int> = []

  var body: some View {
    Group { if let node = model.currentSessionNode { session(for: node) } else { completion } }
      .onChange(of: model.session?.index) { checkedPrompts = [] }.toolbar {
        ToolbarItem { Button("Done") { model.endSession() }.help("End the review session") }
      }
  }

  /// One node's review screen: progress, title, its checklist prompts, and the
  /// step controls.
  private func session(for node: ReviewNode) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space4) {
      header(for: node)

      if node.reviewChecklist.isEmpty {
        Text("No checklist yet — review this \(node.kind == .area ? "area" : "project") freely.")
          .font(DesignTokens.Typography.sans(DesignTokens.Typography.textSm)).foregroundStyle(
            DesignTokens.Color.textTertiary
          )
      } else {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.space2) {
          ForEach(Array(node.reviewChecklist.enumerated()), id: \.offset) { index, prompt in
            promptRow(index: index, prompt: prompt)
          }
        }
      }

      Spacer()
      controls(for: node)
    }.padding(DesignTokens.Spacing.space4).frame(maxWidth: .infinity, alignment: .leading)
  }

  private func header(for node: ReviewNode) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space1) {
      if let session = model.session {
        Text("Reviewing \(session.position) of \(session.total)").font(
          DesignTokens.Typography.sans(DesignTokens.Typography.text2xs)
        ).foregroundStyle(DesignTokens.Color.textTertiary)
      }
      HStack(spacing: DesignTokens.Spacing.space2) {
        Image(node.kind == .area ? .hexagon : .box).foregroundStyle(DesignTokens.Color.textTertiary)
        Text(node.title).font(
          DesignTokens.Typography.sans(DesignTokens.Typography.textLg, weight: .semibold)
        )
      }
      Text(nextReviewCaption(for: node)).font(
        DesignTokens.Typography.sans(DesignTokens.Typography.text2xs)
      ).foregroundStyle(DesignTokens.Color.textTertiary)
    }
  }

  /// One checklist prompt with a transient tick.
  private func promptRow(index: Int, prompt: String) -> some View {
    Button {
      if checkedPrompts.contains(index) {
        checkedPrompts.remove(index)
      } else {
        checkedPrompts.insert(index)
      }
    } label: {
      HStack(spacing: DesignTokens.Spacing.space2) {
        Image(systemName: checkedPrompts.contains(index) ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(
            checkedPrompts.contains(index)
              ? DesignTokens.Color.textSecondary : DesignTokens.Color.textTertiary
          )
        Text(prompt).font(DesignTokens.Typography.sans(DesignTokens.Typography.textSm))
          .foregroundStyle(DesignTokens.Color.textPrimary)
        Spacer(minLength: 0)
      }.contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  private func controls(for node: ReviewNode) -> some View {
    HStack(spacing: DesignTokens.Spacing.space2) {
      Button("Skip") { model.skipCurrent() }.help("Leave this due and move on")
      Spacer()
      Button("Mark reviewed") { model.markCurrentReviewed() }.keyboardShortcut(.defaultAction).help(
        "Advance its next review and move on"
      )
    }
  }

  /// The completion state once the session steps past the last due node.
  private var completion: some View {
    ContentUnavailableView {
      Label("Review complete", systemImage: LucideIcon.circleCheck.systemName)
    } description: {
      Text("You've stepped through everything that was due.")
    } actions: {
      Button("Done") { model.endSession() }
    }
  }

  /// "Next review in a week" / "One-off — will stop being due once reviewed."
  private func nextReviewCaption(for node: ReviewNode) -> String {
    if let frequency = node.reviewFrequency {
      return "Next review: \(frequency.displayName.lowercased())"
    }
    return "One-off review — clears once reviewed"
  }
}
