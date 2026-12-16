import AppKit
import MacosUseSDK
import Testing

@testable import handsfree_mac

@MainActor
struct PasteTests {
    @Test func test_shouldPaste_thresholdAndOverride() {
        #expect(!shouldPaste(text: String(repeating: "a", count: 200), requested: nil))
        #expect(shouldPaste(text: String(repeating: "a", count: 201), requested: nil))
        #expect(shouldPaste(text: "hi", requested: true))
        #expect(!shouldPaste(text: String(repeating: "a", count: 5000), requested: false))
    }

    @Test func test_pasteboard_snapshotRoundTrip() {
        let board = NSPasteboard(name: NSPasteboard.Name("handsfree-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("original", forType: .string)
        let (action, snapshot) = textInputAction("novo texto", requested: true, pasteboard: board)
        #expect(board.string(forType: .string) == "novo texto")
        if case .press(_, let flags) = action {
            #expect(flags == .maskCommand)
        } else {
            Issue.record("expected a key press")
        }
        restorePasteboard(snapshot ?? [], to: board)
        #expect(board.string(forType: .string) == "original")
        board.releaseGlobally()
    }

    @Test func test_textInputAction_typesShortText() {
        let (action, snapshot) = textInputAction("oi", requested: nil)
        if case .type(let text) = action { #expect(text == "oi") } else { Issue.record("expected typing") }
        #expect(snapshot == nil)
    }
}
