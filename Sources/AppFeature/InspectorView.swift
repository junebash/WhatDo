// The inspector pane's dispatcher: empty state, or the real content for
// whichever of an action or a container (DO-22) is selected. DO-94 supplies
// the action content section (``ActionFieldsView``); DO-22 adds the container
// section (``ContainerDetailView``) as a sibling, not a replacement — DO-33's
// urgency ledger (Ledger.swift's ``UrgencyLedgerView``) lands the same way,
// as a `Form` `Section` composed *inside* ``ActionFieldsView`` (it needs the
// selected action and nothing this dispatcher doesn't already hand that view)
// rather than a third branch here. Composing sections rather than folding
// everything into one monolith is what has kept P7/P8/P10 additive instead
// of rewrites. The type stays named `InspectorView` (the shell's identifier,
// reserved) but nothing it renders is named `Inspector*`.
import SharedModels
import SharedMutations
import SwiftUI

/// The inspector's dispatcher: an empty-state sentence when nothing is
/// selected, the DO-94 field-grid content for ``action``, or the DO-22
/// container-detail content for ``container`` — mutually exclusive by
/// construction (``AppFeature/AppModel``'s `selectedActionID`/
/// `selectedContainerNode` didSets clear one another), so at most one of
/// `action`/`container` is ever non-nil here.
struct InspectorView: View {
  let action: Action?
  let container: ContainerDetailTarget?
  let childCounts: ContainerChildCounts?

  /// ``container``'s live descendant count (DO-19), resolved lazily against
  /// ``AppFeature/AppModel/liveDescendantCount(of:)`` — `0` when nothing is
  /// selected, harmless since ``ContainerDetailView``'s delete affordance
  /// only renders while `container` is non-nil. Threaded straight through to
  /// ``ContainerDetailView/descendantCount`` unevaluated, so the cascade
  /// `WorldState` rebuild it triggers only ever runs on an actual delete
  /// confirmation, not on every inspector render.
  let containerDescendantCount: () -> Int

  @Bindable var fieldsModel: ActionFieldsModel
  @Bindable var containerDetailModel: ContainerDetailModel

  /// The DO-19 cascade-delete intent for ``container``, fired once the
  /// inspector's own confirmation dialog is accepted.
  let onDeleteContainer: (SharedMutations.ContainerNode) -> Void

  var body: some View {
    if let action {
      // `.id(action.id)` gives the whole panel per-action identity so that
      // ActionFieldsView's `_titleDraft` (an @State, seeded only in `init`)
      // actually re-seeds on every row-to-row selection change. Without it,
      // ActionFieldsView keeps its identity across any non-nil A->B change
      // (its position in this dispatcher never changes) and titleDraft goes
      // stale, showing the previously-selected action's title.
      ActionFieldsView(action: action, model: fieldsModel).id(action.id)
    } else if let container {
      // Same per-selection identity fix as above, keyed on the container's
      // graph identity (``SharedMutations/ContainerNode``) rather than a
      // domain id, since it's the one value stable across a Project-vs-Area
      // switch at the same selection.
      ContainerDetailView(
        container: container,
        childCounts: childCounts ?? ContainerChildCounts(areas: 0, projects: 0, actions: 0),
        descendantCount: containerDescendantCount,
        model: containerDetailModel,
        onDelete: { onDeleteContainer(container.node) }
      ).id(container.node)
    } else {
      ContentUnavailableView(
        "Nothing selected",
        systemImage: "info.circle",
        description: Text("Select an action, area, or project to view and edit it here.")
      )
    }
  }
}
