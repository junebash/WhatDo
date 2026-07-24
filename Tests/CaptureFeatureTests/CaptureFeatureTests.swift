import Dependencies
import DependenciesTestSupport
import Foundation
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Testing

@testable import CaptureFeature
@testable import DatabaseClient

@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }
) struct CaptureFeatureTests {
  @Test("a blank or whitespace-only title cannot be captured") func blankTitleCannotCapture()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient
    let model = CaptureModel()
    model.title = "   "

    #expect(model.canCapture == false)
    #expect(model.capture() == false)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("a bare title writes a parentless Triage action") func bareTitleWritesTriageAction()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient
    let model = CaptureModel()
    model.title = "Buy milk"

    #expect(model.capture() == true)

    let mutation = try #require(databaseClient.pendingMutations().first)
    guard case .createAction(let action) = mutation.operation else {
      Issue.record("expected a createAction mutation")
      return
    }
    #expect(action.title == "Buy milk")
    #expect(action.status == .triage)
    #expect(action.parent == nil)
    #expect(action.dueDate == nil)
    #expect(action.deferDate == nil)
  }

  @Test("optional defer/due dates round-trip through the single-shot create")
  func optionalDatesRoundTrip() async throws {
    @Dependency(\.databaseClient) var databaseClient
    let deferDate = Date(timeIntervalSince1970: 2_000_000)
    let dueDate = Date(timeIntervalSince1970: 3_000_000)

    let model = CaptureModel()
    model.title = "Plan trip"
    model.isExpanded = true
    model.deferDate = deferDate
    model.dueDate = dueDate

    #expect(model.capture() == true)

    let mutation = try #require(databaseClient.pendingMutations().first)
    guard case .createAction(let action) = mutation.operation else {
      Issue.record("expected a createAction mutation")
      return
    }
    #expect(action.deferDate == deferDate)
    #expect(action.dueDate == dueDate)
  }

  @Test("capture trims surrounding whitespace from the title") func captureTrimsWhitespace()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient
    let model = CaptureModel()
    model.title = "  Water plants  "

    #expect(model.capture() == true)

    let mutation = try #require(databaseClient.pendingMutations().first)
    guard case .createAction(let action) = mutation.operation else {
      Issue.record("expected a createAction mutation")
      return
    }
    #expect(action.title == "Water plants")
  }

  @Test("a write failure surfaces inline and preserves the draft") func writeFailurePreservesDraft()
    async throws
  {
    struct SomeError: Error {}

    try await withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = CaptureModel()
      model.title = "Doomed capture"

      #expect(model.capture() == false)
      #expect(model.errorMessage != nil)
      // The load-bearing §5 assertion: a failed write must not clear the
      // draft, or the user loses what they typed on a retry.
      #expect(model.title == "Doomed capture")
    }
  }

  @Test("a second capture after a successful one is a structural no-op") func doubleSubmitIsNoOp()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient
    let model = CaptureModel()
    model.title = "Ship it"

    #expect(model.capture() == true)
    // A successful capture clears the draft, so a stray second call fails the
    // blank-title guard before it can write again. This is CaptureModel's own
    // idempotency contract — defense in depth for direct consumers (the P15
    // Share Extension); the app's UI-level double-Return is absorbed one layer
    // up by ``AppModel/commitCapture()``'s nil-guard, tested in AppFeatureTests.
    #expect(model.title.isEmpty)
    #expect(model.canCapture == false)
    #expect(model.capture() == false)

    #expect(try databaseClient.pendingMutations().count == 1)
  }
}
