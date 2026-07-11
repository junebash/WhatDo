import Testing

@testable import SharedMutations

@Suite("ConvertSemantics") struct ConvertSemanticsTests {
  @Test("live source, live destination converts the mapped snapshot")
  func liveSourceLiveDestination() {
    let outcome = convertOutcome(source: 3, destinationTombstoned: false) { "mapped-\($0)" }
    guard case .convert(let destination) = outcome else {
      Issue.record("expected .convert, got .skip")
      return
    }
    #expect(destination == "mapped-3")
  }

  @Test("missing source skips")
  func missingSourceSkips() {
    let outcome = convertOutcome(source: Int?.none, destinationTombstoned: false) { "mapped-\($0)" }
    guard case .skip = outcome else {
      Issue.record("expected .skip")
      return
    }
  }

  @Test("tombstoned destination is terminal: skips even with a live source")
  func tombstonedDestinationSkips() {
    let outcome = convertOutcome(source: 3, destinationTombstoned: true) { "mapped-\($0)" }
    guard case .skip = outcome else {
      Issue.record("expected .skip")
      return
    }
  }

  @Test("missing source and tombstoned destination skips")
  func missingSourceTombstonedDestinationSkips() {
    let outcome = convertOutcome(source: Int?.none, destinationTombstoned: true) { "mapped-\($0)" }
    guard case .skip = outcome else {
      Issue.record("expected .skip")
      return
    }
  }
}
