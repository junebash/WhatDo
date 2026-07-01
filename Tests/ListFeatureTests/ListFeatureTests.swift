import Dependencies
import DependenciesTestSupport
import Foundation
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import DatabaseClient
@testable import ListFeature

@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }) struct ListFeatureTests
{
  // MARK: Done-when acceptance

  @Test("adding tasks then tuning a coefficient reorders the engage list by urgency")
  func addAndReorderByCoefficient() async throws {
    let model = ListModel()

    // Add two tasks through the model's intents (optimistic writes via SyncEngine).
    model.newActionTitle = "Low priority"
    model.addAction()
    model.newActionTitle = "High priority"
    model.addAction()
    try await model.load()

    // Both are listed; the field was cleared.
    #expect(model.engageActions.map(\.title).sorted() == ["High priority", "Low priority"])
    #expect(model.newActionTitle.isEmpty)

    // Give them distinct priorities. Ages are equal (constant clock), so with the
    // default coefficients (high = 6 > low = 1) the high-priority task ranks first.
    let low = try #require(model.engageActions.first { $0.title == "Low priority" })
    let high = try #require(model.engageActions.first { $0.title == "High priority" })
    model.setPriority(.low, for: low)
    model.setPriority(.high, for: high)
    try await model.load()

    #expect(model.engageActions.map(\.title) == ["High priority", "Low priority"])

    // The user bumps the low-priority coefficient above high's — the order flips.
    model.setCoefficient(.low, to: 10)
    try await model.load()

    #expect(model.engageActions.map(\.title) == ["Low priority", "High priority"])
    #expect(model.coefficient(for: .low) == 10)
  }

  @Test("completing an action drops it out of the engage list") func completeRemovesFromList()
    async throws
  {
    let model = ListModel()
    model.newActionTitle = "Ephemeral"
    model.addAction()
    try await model.load()
    #expect(model.engageActions.count == 1)

    let action = try #require(model.engageActions.first)
    model.complete(action)
    try await model.load()

    #expect(model.engageActions.isEmpty)
  }
}
