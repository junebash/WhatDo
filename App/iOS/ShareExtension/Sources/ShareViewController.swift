// WhatDo Share Extension (DO-12)
//
// The iOS share-sheet entry point: accept shared text/URLs from any app and
// write a Triage action into the App-Group mutation log, offline-first. The
// main app syncs it up on its next launch/foreground pass — the extension
// itself never touches the network (see the DO-100 spike doc).
//
// Deliberately links only `CaptureFeature` (+ its transitive `SyncEngine`) and
// `DatabaseClient`, NOT `AppFeature`/`ListFeature`/`UrgencyEngine`: an
// extension runs under a tight jetsam ceiling, and the whole capture write is a
// single bounded `enqueue` (DO-100 §3). Reusing `CaptureModel`/`CaptureSheet`
// means the write path, validation, and UI are the exact same code the app's
// ⌘N / on-screen-button capture uses — not a parallel reimplementation.

import CaptureFeature
import DatabaseClient
import Dependencies
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The extension's principal view controller (`NSExtensionPrincipalClass`,
/// module-qualified in Info.plist). Bootstraps the shared store, seeds a
/// ``CaptureFeature/CaptureModel`` from whatever was shared, and hosts the
/// shared ``CaptureFeature/CaptureSheet`` — completing or cancelling the host's
/// extension request on the user's Capture / Cancel.
final class ShareViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()

    // Bootstrap the App-Group store BEFORE minting the model, so the model's
    // lazily-resolved `@Dependency(\.syncEngine)` sees the prepared, on-disk
    // stack when `capture()` first touches it (the app entry points bootstrap
    // in this same order for the same reason).
    let bootstrapFailure = bootstrapStore()

    let model = CaptureModel()
    // Prefill the title from the shared item asynchronously — the UI shows
    // immediately with an empty, auto-focused field and fills in when the
    // provider resolves, rather than blocking the extension's launch on I/O.
    loadSharedTitle { suggested in
      if let suggested, model.title.isEmpty { model.title = suggested }
    }

    installUI(model: model, bootstrapFailure: bootstrapFailure)
  }

  // MARK: - Store bootstrap

  /// Open the shared App-Group store the way the DO-100 spike requires, and
  /// apply the iOS Data Protection policy. Returns a human-readable message on
  /// failure (rather than throwing) so the UI can show a non-blocking error
  /// state instead of the extension crashing.
  ///
  /// `eraseDatabaseOnSchemaChangeInDebug: false` is non-negotiable here (DO-120,
  /// now reachable from a second process): this is the one shared, non-
  /// disposable store, and the DEBUG erase-on-schema-change convenience would
  /// let a schema-divergent extension build wipe June's real data. Matches
  /// ``AppFeature``'s `bootstrapLiveApp`, minus the `ApiClient` — the extension
  /// never syncs, so it needs no network stack.
  private func bootstrapStore() -> String? {
    do {
      let path = try WhatDoDatabase.appGroupDatabasePath()
      try prepareDependencies {
        try $0.bootstrapDatabase(path: path, eraseDatabaseOnSchemaChangeInDebug: false)
      }
      try WhatDoDatabase.protectAppGroupStore(at: path)
      return nil
    } catch {
      return "WhatDo's shared store is unavailable, so capture can't save right now."
    }
  }

  // MARK: - Shared-content extraction

  /// Resolve a suggested title from the first shared attachment — plain text if
  /// present (the shared selection/note), else a URL's string. Best-effort:
  /// calls back with `nil` if nothing usable is attached, leaving the field
  /// blank for the user to fill. Always dispatches the callback to the main
  /// actor, since `NSItemProvider` resolves on an arbitrary queue and the
  /// callback mutates observed model state.
  private func loadSharedTitle(_ completion: @escaping @MainActor (String?) -> Void) {
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
      .flatMap { $0.attachments ?? [] }

    let text = UTType.plainText.identifier
    if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(text) }) {
      provider.loadItem(forTypeIdentifier: text) { value, _ in
        let title = value as? String
        Task { @MainActor in completion(title?.trimmed) }
      }
      return
    }

    let url = UTType.url.identifier
    if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(url) }) {
      provider.loadItem(forTypeIdentifier: url) { value, _ in
        let title = (value as? URL)?.absoluteString ?? (value as? String)
        Task { @MainActor in completion(title?.trimmed) }
      }
      return
    }

    Task { @MainActor in completion(nil) }
  }

  // MARK: - UI hosting

  private func installUI(model: CaptureModel, bootstrapFailure: String?) {
    let root = ShareRootView(
      model: model,
      bootstrapFailure: bootstrapFailure,
      onCommit: { [weak self] in
        // `capture()` is the shared write; on failure it leaves its own inline
        // `errorMessage` on the sheet and the extension stays open for a retry.
        if model.capture() { self?.complete() }
      },
      onCancel: { [weak self] in self?.cancel() })

    let host = UIHostingController(rootView: root)
    addChild(host)
    host.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(host.view)
    NSLayoutConstraint.activate([
      host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      host.view.topAnchor.constraint(equalTo: view.topAnchor),
      host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    host.didMove(toParent: self)
  }

  // MARK: - Host request lifecycle

  /// Dismiss the extension reporting success — the write is already durable in
  /// the App-Group store's outbox, so nothing needs to be returned to the host.
  private func complete() {
    extensionContext?.completeRequest(returningItems: nil)
  }

  /// Dismiss the extension as a user cancel (the conventional error the host
  /// treats as "no-op, put my share sheet away").
  private func cancel() {
    extensionContext?.cancelRequest(
      withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
  }
}

// MARK: - SwiftUI root

/// The extension's SwiftUI content: the shared ``CaptureFeature/CaptureSheet``
/// verbatim (reuse over reimplementation — same title-only capture the app
/// shows), or a non-blocking error state if the store couldn't be opened.
private struct ShareRootView: View {
  let model: CaptureModel
  let bootstrapFailure: String?
  let onCommit: () -> Void
  let onCancel: () -> Void

  var body: some View {
    if let bootstrapFailure {
      ContentUnavailableView {
        Label("Can't capture", systemImage: "exclamationmark.triangle")
      } description: {
        Text(bootstrapFailure)
      } actions: {
        Button("Close", action: onCancel)
      }
    } else {
      CaptureSheet(model: model, onCommit: onCommit, onCancel: onCancel)
    }
  }
}

extension String {
  /// Whitespace-trimmed, or `nil` when nothing but whitespace remains — so a
  /// blank share doesn't prefill the title with empty padding.
  fileprivate var trimmed: String? {
    let value = trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }
}
