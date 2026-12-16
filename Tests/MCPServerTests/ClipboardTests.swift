import AppKit
import MCP
import Testing

@testable import handsfree_mac

@MainActor
struct ClipboardTests {
    private func board() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("handsfree-test-\(UUID().uuidString)"))
    }

    @Test func test_isConfidential() {
        #expect(isConfidential(types: [.string, concealedPasteboardType]))
        #expect(isConfidential(types: [transientPasteboardType]))
        #expect(!isConfidential(types: [.string]))
    }

    @Test func test_readResponse_text() {
        let response = clipboardReadResponse(text: "olá", types: ["public.utf8-plain-text"], confidential: false)
        #expect(response.text == "status: success\ncharacters: 3\ntext:\nolá" && !response.isError)
    }

    @Test func test_readResponse_truncatesLongText() {
        let response = clipboardReadResponse(
            text: String(repeating: "a", count: 100_001), types: [], confidential: false)
        #expect(response.text.contains("truncated: showing the first 100000 of 100001 characters"))
        #expect(response.text.hasSuffix("text:\n" + String(repeating: "a", count: 100_000)))
    }

    @Test func test_readResponse_noText() {
        let response = clipboardReadResponse(text: nil, types: ["public.png"], confidential: false)
        #expect(response.text == "status: success\ntext: none\ntypes: public.png")
    }

    @Test func test_readResponse_confidentialIsNotRead() {
        let response = clipboardReadResponse(text: "hunter2", types: [], confidential: true)
        #expect(response.isError && !response.text.contains("hunter2"))
        #expect(
            response.text.contains(
                "The clipboard holds content its source marked as confidential (a password manager does this); it was not read."
            ))
    }

    // "Not read" means the text is never fetched from the pasteboard, not only kept out of the answer
    @Test func test_readResponse_confidentialTextIsNeverFetched() {
        var fetched = false
        func fetch() -> String? {
            fetched = true
            return "hunter2"
        }
        _ = clipboardReadResponse(text: fetch(), types: [], confidential: true)
        #expect(!fetched)
    }

    @Test func test_writeThenRead() async {
        let pasteboard = board()
        let written = await runClipboard(arguments: ["action": "write", "text": "abc"], pasteboard: pasteboard)
        #expect(written.text.contains("Clipboard set (3 characters). The previous content was replaced."))
        #expect(pasteboard.string(forType: .string) == "abc" && !written.isError)
        let read = await runClipboard(arguments: ["action": "read"], pasteboard: pasteboard)
        #expect(read.text.hasSuffix("text:\nabc"))
        _ = await runClipboard(arguments: ["action": "write", "text": ""], pasteboard: pasteboard)
        #expect((pasteboard.string(forType: .string) ?? "").isEmpty)
    }

    @Test func test_badArguments() async {
        let pasteboard = board()
        let noText = await runClipboard(arguments: ["action": "write"], pasteboard: pasteboard)
        #expect(noText.isError && noText.text.contains("'write' needs 'text'."))
        let badAction = await runClipboard(arguments: ["action": "copy"], pasteboard: pasteboard)
        #expect(badAction.isError && badAction.text.contains("'action' must be 'read' or 'write'."))
    }

    @Test func test_read_refusesConcealedContent() async {
        let pasteboard = board()
        pasteboard.clearContents()
        pasteboard.setString("hunter2", forType: .string)
        pasteboard.setString("", forType: concealedPasteboardType)
        let read = await runClipboard(arguments: ["action": "read"], pasteboard: pasteboard)
        #expect(read.isError && !read.text.contains("hunter2"))
    }

    // The server's own paste marks the clipboard confidential until it puts the user's content back
    @Test func test_read_afterTheServersOwnPasteGivesTheUsersContent() async {
        let pasteboard = board()
        pasteboard.clearContents()
        pasteboard.setString("do usuário", forType: .string)
        let paste = textInputAction("texto colado", requested: true, pasteboard: pasteboard)
        #expect(hasPendingPaste(pasteboard))
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let restore = paste.restore { restorePasteboard(restore, to: pasteboard) }
        }
        let read = await runClipboard(arguments: ["action": "read"], pasteboard: pasteboard)
        #expect(read.text.hasSuffix("text:\ndo usuário"), "\(read.text)")
    }
}
