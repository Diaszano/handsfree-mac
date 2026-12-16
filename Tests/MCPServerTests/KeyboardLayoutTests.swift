import CoreGraphics
import Testing

@testable import handsfree_mac

@MainActor
struct KeyboardLayoutTests {
    @Test func test_resolveKeyName_translatesSingleCharacters() {
        #expect(resolveKeyName("/", lookup: { $0 == "/" ? 81 : nil }) == "081")
        // "0" would be read by the SDK as the digit key
        #expect(resolveKeyName("a", lookup: { _ in 0 }) == "000")
        #expect(resolveKeyName("?", lookup: { _ in nil }) == "?")
    }

    @Test func test_resolveKeyName_leavesNamedKeysAlone() {
        #expect(resolveKeyName("Return", lookup: { _ in 1 }) == "Return")
        #expect(resolveKeyName("f5", lookup: { _ in 1 }) == "f5")
    }

    @Test func test_keyCodeForCharacter_findsALetterOnTheCurrentLayout() {
        #expect(keyCodeForCharacter("a") != nil)
    }
}
