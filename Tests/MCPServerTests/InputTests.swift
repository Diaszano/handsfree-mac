import Testing

@testable import handsfree_mac

struct InputTests {
    @Test func test_keyCode_namedKeysIgnoreCase() {
        #expect(keyCode(named: "Return") == 36)
        #expect(keyCode(named: "ESC") == 53)
        #expect(keyCode(named: "PageDown") == 121)
        #expect(keyCode(named: "f5") == 96)
    }

    @Test func test_keyCode_digitIsTheDigitKeyAndPaddedNumberIsTheCode() {
        #expect(keyCode(named: "5") == 23)
        #expect(keyCode(named: "005") == 5)
        #expect(keyCode(named: "000") == 0)
    }

    @Test func test_keyCode_unknownNameIsNil() {
        #expect(keyCode(named: "NoSuchKey") == nil)
    }

    // A key left down would repeat in the user's app
    @Test func test_postKeys_stopsBetweenKeysNeverInsideOne() {
        var posted = 0
        #expect(throws: InputGuardCancelled.self) {
            try postKeys(
                typingEvents(for: "abc", source: nil), shouldStop: { posted >= 1 }, post: { _ in posted += 1 })
        }
        #expect(posted == 2)
    }

    @Test func test_postKeys_postsEverythingWhenNotStopped() throws {
        var posted = 0
        try postKeys(typingEvents(for: "abc", source: nil), shouldStop: { false }, post: { _ in posted += 1 })
        #expect(posted == 6)
    }
}
