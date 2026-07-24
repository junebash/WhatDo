import Foundation
import SharedModels
import SharedUtilities
import Testing

@testable import DesignSystem

#if canImport(AppKit)
  import AppKit
#endif

@Suite("DesignSystem") struct DesignSystemTests {
  // MARK: LucideIcon → SF Symbols

  // The one genuinely bug-prone artifact in this module: a typo'd SF Symbol
  // name silently renders as a blank/missing glyph at runtime with no
  // compiler signal. `NSImage(systemSymbolName:accessibilityDescription:)`
  // returns `nil` for an unresolvable name, so this test is a real check, not
  // a vacuous one (unlike e.g. asserting every `Color` token is non-nil,
  // which the type system already guarantees).
  @Test("Every LucideIcon resolves to a real SF Symbol", arguments: LucideIcon.allCases)
  func lucideIconResolvesToRealSymbol(icon: LucideIcon) {
    #if canImport(AppKit)
      let resolved = NSImage(systemSymbolName: icon.systemName, accessibilityDescription: nil)
      #expect(resolved != nil, "'\(icon.systemName)' (for .\(icon)) is not a real SF Symbol")
    #endif
  }

  @Test("LucideIcon.systemName is unique per case — no two icons collide on one glyph")
  func lucideIconNamesAreUnique() {
    let names = LucideIcon.allCases.map(\.systemName)
    #expect(Set(names).count == names.count)
  }

  // MARK: StatusStyle domain mappings

  // Each of the three domain lifecycle enums maps to `StatusStyle` in exactly
  // one place (this file's SUT); these tests pin every case of every enum so
  // an added/renamed case in `SharedModels` fails loudly here instead of
  // silently falling through to the wrong pill color.

  @Test(
    "ActionStatusCategory maps to its matching StatusStyle",
    arguments: [
      (ActionStatusCategory.triage, StatusStyle.triage), (.backlog, .backlog), (.toDo, .toDo),
      (.done, .done), (.cancelled, .cancelled),
    ]
  ) func actionStatusMapping(status: ActionStatusCategory, expected: StatusStyle) {
    #expect(StatusStyle(status) == expected)
  }

  @Test(
    "ProjectStatusCategory maps to its matching StatusStyle",
    arguments: [
      (ProjectStatusCategory.active, StatusStyle.active), (.onHold, .onHold), (.done, .done),
      (.cancelled, .cancelled),
    ]
  ) func projectStatusMapping(status: ProjectStatusCategory, expected: StatusStyle) {
    #expect(StatusStyle(status) == expected)
  }

  @Test(
    "AreaStatusCategory maps to its matching StatusStyle",
    arguments: [
      (AreaStatusCategory.active, StatusStyle.active), (.onHold, .onHold), (.retired, .retired),
    ]
  ) func areaStatusMapping(status: AreaStatusCategory, expected: StatusStyle) {
    #expect(StatusStyle(status) == expected)
  }

  // MARK: EnergyLevel filled-bar encoding

  @Test(
    "EnergyLevel's filled-bar count is monotonic with level",
    arguments: [(EnergyLevel.low, 1), (.medium, 2), (.high, 3)]
  ) func energyFilledBarCount(level: EnergyLevel, expectedCount: Int) {
    #expect(level.filledBarCount == expectedCount)
  }

  /// DO-52's provisional `EnergyOption` → `EnergyLevel` mapping (see the
  /// type's doc comment for why it can't be an exhaustive domain switch like
  /// `StatusStyle`'s): pins the documented name-matching behavior, including
  /// case-insensitivity/whitespace-tolerance and the fallback for a custom or
  /// renamed option.
  @Test(
    "EnergyLevel(EnergyOption:) matches the well-known default names, case/whitespace-insensitively, falling back to medium",
    arguments: [
      ("High", EnergyLevel.high), (" high ", .high), ("HIGH", .high), ("Low", .low), ("low", .low),
      ("Medium", .medium), ("Deep focus", .medium), ("", .medium),
    ]
  ) func energyLevelFromOption(name: String, expected: EnergyLevel) {
    let id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    let option = EnergyOption(
      id: SharedUtilities.EntityID(rawValue: id),
      name: name,
      sortIndex: 0,
      createdAt: Date(timeIntervalSince1970: 0)
    )
    #expect(EnergyLevel(option) == expected)
  }

  // MARK: UrgencyScore formatting

  // Pins the locale-independence promise in UrgencyScore's doc comment
  // ("never '24,4'"): `.grouping(.never)` alone only suppresses the
  // thousands separator, not the decimal point, so without an explicit
  // `.locale(en_US_POSIX)` this format style silently renders a
  // comma-decimal under fr_FR/de_DE-style ambient locales.
  @Test(
    "UrgencyScore's format style renders one decimal place with a literal '.', regardless of ambient locale",
    arguments: [(24.4, "24.4"), (1234.4, "1234.4")]
  ) func urgencyScoreFormatIsLocaleInvariant(score: Double, expected: String) {
    #expect(score.formatted(UrgencyScore.scoreFormat) == expected)
  }

  // MARK: UrgencyHeat provisional bucketing

  // Pins the boundary behavior of the provisional score→heat bucketer, so a
  // future edit that shifts a cutoff is a deliberate, visible diff here
  // rather than a silent drift.
  @Test(
    "UrgencyHeat.provisionalScore buckets at the documented boundaries",
    arguments: [
      (-1.0, UrgencyHeat.none), (0.0, .none), (0.999, .none), (1.0, .low), (4.999, .low),
      (5.0, .med), (14.999, .med), (15.0, .high), (29.999, .high), (30.0, .crit), (1000.0, .crit),
    ]
  ) func provisionalHeatBucketing(score: Double, expected: UrgencyHeat) {
    #expect(UrgencyHeat(provisionalScore: score) == expected)
  }
}
