import CoreGraphics
import Testing

@testable import handsfree_mac

struct PidTypingTests {
    @Test func test_typesByPid_onlyPlainTypedText() {
        #expect(typesByPid(text: "hello", paste: nil, pressKey: nil, activate: false))
        #expect(typesByPid(text: "hello", paste: nil, pressKey: "", activate: false))
        #expect(!typesByPid(text: "hello", paste: nil, pressKey: nil, activate: true))
        #expect(!typesByPid(text: "hello", paste: true, pressKey: nil, activate: false))
        #expect(!typesByPid(text: "hello", paste: nil, pressKey: "Return", activate: false))
        #expect(
            !typesByPid(
                text: String(repeating: "x", count: pasteThreshold + 1), paste: nil, pressKey: nil, activate: false))
        #expect(!typesByPid(text: "a\nb", paste: nil, pressKey: nil, activate: false))
        #expect(!typesByPid(text: "a\tb", paste: nil, pressKey: nil, activate: false))
    }

    @Test func test_keyEvents_downThenUpBothCarryTheFlags() {
        let events = keyEvents(code: 0, flags: .maskCommand, source: nil)
        #expect(events.map(\.type) == [.keyDown, .keyUp])
        #expect(events.allSatisfy { $0.flags.contains(.maskCommand) })
        #expect(events.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 0 })
    }

    @Test func test_typingEvents_downAndUpPerCharacterWithoutModifiers() {
        let events = typingEvents(for: "aé👍", source: nil)
        #expect(events.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp, .keyDown, .keyUp])
        #expect(
            events.allSatisfy {
                $0.flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift])
            })
        var units = [UniChar](repeating: 0, count: 4)
        var count = 0
        events[4].keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &count, unicodeString: &units)
        #expect(String(utf16CodeUnits: units, count: count) == "👍")
    }
}
