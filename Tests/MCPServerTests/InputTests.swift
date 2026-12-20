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
}
