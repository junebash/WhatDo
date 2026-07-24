// The review-config editor (DO-26): set a per-node review frequency and edit
// its flat checklist of prompted questions (PRD §8.8). This lives on the Review
// surface deliberately — it keeps the review feature self-contained and usable
// end-to-end (a node can be given a cadence and checklist, then reviewed) rather
// than depending on the separate project/area management surface (DO-22) having
// landed. DO-22 can later move or enrich these same controls; they write the
// same DO-27 synced fields either way.

import DesignSystem
import Foundation
import SharedModels
import SwiftUI

/// A sheet listing every reviewable container with controls to set its review
/// frequency and edit its checklist.
struct ReviewConfigView: View {
  let model: ReviewModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        if let errorMessage = model.errorMessage {
          Text(errorMessage).font(DesignTokens.Typography.sans(DesignTokens.Typography.textSm))
            .foregroundStyle(.red)
        }
        if model.configurableNodes.isEmpty {
          ContentUnavailableView(
            "No areas or projects",
            systemImage: LucideIcon.listTree.systemName,
            description: Text("Create an area or project first, then set up its review here.")
          )
        } else {
          ForEach(model.configurableNodes) { node in ReviewConfigRow(node: node, model: model) }
        }
      }.navigationTitle("Manage reviews").toolbar { ToolbarItem { Button("Done") { dismiss() } } }
    }.frame(minWidth: 420, minHeight: 480)
  }
}

/// One node's config: a frequency menu and a checklist editor.
private struct ReviewConfigRow: View {
  let node: ReviewNode
  let model: ReviewModel

  /// The in-progress "add a prompt" text — local, committed on Add.
  @State private var newPrompt = ""

  var body: some View {
    DisclosureGroup {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.space3) {
        frequencyMenu
        checklistEditor
      }.padding(.vertical, DesignTokens.Spacing.space1)
    } label: {
      HStack(spacing: DesignTokens.Spacing.space2) {
        Image(node.kind == .area ? .hexagon : .box).foregroundStyle(DesignTokens.Color.textTertiary)
        Text(node.title).font(
          DesignTokens.Typography.sans(DesignTokens.Typography.textSm, weight: .semibold)
        )
        Spacer()
        Text(node.reviewFrequency?.displayName ?? "No reviews").font(
          DesignTokens.Typography.sans(DesignTokens.Typography.text2xs)
        ).foregroundStyle(DesignTokens.Color.textTertiary)
      }
    }
  }

  private var frequencyMenu: some View {
    Menu {
      Button("No reviews") { model.setFrequency(nil, for: node) }
      Divider()
      ForEach(ReviewFrequency.allCases, id: \.self) { frequency in
        Button(frequency.displayName) { model.setFrequency(frequency, for: node) }
      }
    } label: {
      HStack {
        Text("Frequency").font(DesignTokens.Typography.sans(DesignTokens.Typography.textSm))
        Spacer()
        Text(node.reviewFrequency?.displayName ?? "No reviews").font(
          DesignTokens.Typography.sans(DesignTokens.Typography.textSm)
        ).foregroundStyle(DesignTokens.Color.textSecondary)
      }
    }
  }

  private var checklistEditor: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space1) {
      Text("Checklist").font(DesignTokens.Typography.sans(DesignTokens.Typography.text2xs))
        .foregroundStyle(DesignTokens.Color.textTertiary)

      ForEach(Array(node.reviewChecklist.enumerated()), id: \.offset) { index, prompt in
        HStack(spacing: DesignTokens.Spacing.space2) {
          Text(prompt).font(DesignTokens.Typography.sans(DesignTokens.Typography.textSm))
          Spacer(minLength: 0)
          Button {
            removePrompt(at: index)
          } label: {
            Image(systemName: "minus.circle").foregroundStyle(DesignTokens.Color.textTertiary)
          }.buttonStyle(.plain).help("Remove prompt")
        }
      }

      HStack(spacing: DesignTokens.Spacing.space2) {
        TextField("Add a prompt…", text: $newPrompt).textFieldStyle(.roundedBorder).onSubmit(
          addPrompt
        )
        Button("Add", action: addPrompt).disabled(
          newPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
      }
    }
  }

  private func addPrompt() {
    let trimmed = newPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    model.setChecklist(node.reviewChecklist + [trimmed], for: node)
    newPrompt = ""
  }

  private func removePrompt(at index: Int) {
    var items = node.reviewChecklist
    guard items.indices.contains(index) else { return }
    items.remove(at: index)
    model.setChecklist(items, for: node)
  }
}
