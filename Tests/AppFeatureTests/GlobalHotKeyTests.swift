import Carbon.HIToolbox
import Testing

@testable import AppFeature

/// The one automated check on DO-30: the fixed default chord matches what the
/// README/design document says (⌥Space). Everything else about
/// `GlobalHotKeyCenter` is a real OS-wide side effect with no test double worth
/// building (brief instruction) and is covered by the manual matrix in the
/// DO-30 design doc — never by `swift test`. Compares against
/// `kVK_Space`/`optionKey` (not raw numbers) so the test asserts *which* chord,
/// not merely "some chord."
@Suite struct GlobalHotKeyTests {
  @Test("default hotkey is Option-Space") func defaultIsOptionSpace() {
    #expect(GlobalHotKey.default.keyCode == UInt32(kVK_Space))
    #expect(GlobalHotKey.default.modifiers == UInt32(optionKey))
  }
}
