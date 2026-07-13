// The inspector pane's dispatcher: empty state, or the real content for the
// selected action. DO-94 supplies the first content section
// (``ActionFieldsView``); P10 adds the urgency ledger as a sibling section
// here, not a replacement — composing sections here, rather than folding
// everything into one monolith, is what makes P7/P8/P10 additive instead of
// rewrites. The type stays named `InspectorView` (the shell's identifier,
// reserved) but nothing it renders is named `Inspector*`.
import SharedModels
import SwiftUI

/// The inspector's dispatcher: an empty-state sentence when nothing is
/// selected, else the DO-94 field-grid content for ``action``.
struct InspectorView: View {
  let action: Action?
  @Bindable var fieldsModel: ActionFieldsModel

  var body: some View {
    if let action {
      // `.id(action.id)` gives the whole panel per-action identity so that
      // ActionFieldsView's `_titleDraft` (an @State, seeded only in `init`)
      // actually re-seeds on every row-to-row selection change. Without it,
      // ActionFieldsView keeps its identity across any non-nil A->B change
      // (its position in this dispatcher never changes) and titleDraft goes
      // stale, showing the previously-selected action's title.
      ActionFieldsView(action: action, model: fieldsModel).id(action.id)
    } else {
      ContentUnavailableView(
        "No action selected", systemImage: "info.circle",
        description: Text("Select an action to view and edit it here."))
    }
  }
}
