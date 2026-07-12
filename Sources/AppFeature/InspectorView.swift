// The inspector's placeholder content for this issue. DO-92 is shell
// scaffolding only: the real urgency ledger, field grid, and breadcrumb that
// the design mock shows for an open action are out of scope until
// action-open wiring exists (a later, not-yet-filed issue) — this view
// renders only the empty-state sentence, regardless of what's selected
// elsewhere in the shell.
import SwiftUI

/// The inspector's empty state: shown whenever the (i) toolbar toggle opens
/// the pane, since no "open action" concept exists yet for it to describe.
struct InspectorView: View {
  var body: some View {
    ContentUnavailableView(
      "No action selected", systemImage: "info.circle",
      description: Text("Open an action to see its full urgency breakdown here."))
  }
}
