import ApiClient
import Clocks
import DatabaseClient
import Dependencies
import DependenciesTestSupport
import Foundation
import SharedAPI
import SharedMutations
import SharedUtilities
import Testing

@testable import AppFeature

/// Smoke tests proving the composition root wires up: swapping in a
/// test/in-memory dependency stack (rather than the live one) still yields a
/// fully working object graph — the "previewable app" half of the done-when.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  // A never-advanced clock parks the ListModel's debounced auto-sync; these
  // smoke tests drive sync explicitly via syncOnActivate() instead.
  .dependency(\.continuousClock, TestClock()), .dependencies { try $0.bootstrapDatabase() })
struct AppFeatureTests {
  @Test("AppModel defaults to the Engage view with the inspector closed")
  func defaultsToEngageWithInspectorClosed() {
    let model = AppModel()

    #expect(model.selectedView == .engage)
    #expect(model.isInspectorPresented == false)
  }

  @Test("constructing AppModel composes a working ListModel against the test stack")
  func constructsGraph() async throws {
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
    } operation: {
      let model = AppModel()

      // The composed list model is a working ListModel: adding a task through
      // it round-trips through DatabaseClient/SyncEngine like ListFeature's own
      // tests exercise directly.
      model.list.newActionTitle = "Prove the graph"
      model.list.addAction()
      try await model.list.load()

      #expect(model.list.engageActions.map(\.title) == ["Prove the graph"])
      #expect(model.bannerMessage == nil)
    }
  }

  @Test("syncOnActivate runs a sync pass and surfaces its outcome as the banner message")
  func syncOnActivateSurfacesOutcome() async throws {
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
    } operation: {
      let model = AppModel()

      await model.syncOnActivate()

      let banner = try #require(model.bannerMessage)
      #expect(banner.contains("Synced"))
    }
  }

  @Test("a rejected sync surfaces non-blockingly through the banner, never thrown")
  func rejectionSurfacesThroughBanner() async throws {
    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [
          .success(
            PushResponse(
              accepted: [],
              rejected: [RejectedMutation(id: ID<Mutation>.generate(), reason: .unknownEntity)],
              cursor: .initial))
        ],
        pullResponses: [
          .success(PullResponse(mutations: [], cursor: .initial)),
          .success(PullResponse(mutations: [], cursor: .initial)),
        ])
    } operation: {
      let model = AppModel()
      model.list.newActionTitle = "Will be rejected"
      model.list.addAction()

      await model.syncOnActivate()

      let banner = try #require(model.bannerMessage)
      #expect(banner.contains("rolled back"))
    }
  }
}
