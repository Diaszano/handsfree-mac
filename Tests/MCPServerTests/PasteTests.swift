import AppKit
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
        let (action, restore) = textInputAction("novo texto", requested: true, pasteboard: board)
        #expect(board.string(forType: .string) == "novo texto")
        // clipboard managers skip entries marked concealed/transient: the text may be a password
        #expect(board.types?.contains(concealedPasteboardType) == true)
        if case .press(_, let flags) = action {
            #expect(flags == .maskCommand)
        } else {
            Issue.record("expected a key press")
        }
        if let restore { restorePasteboard(restore, to: board) } else { Issue.record("expected a restore") }
        #expect(board.string(forType: .string) == "original")
        board.releaseGlobally()
    }

    @Test func test_restore_leavesAlonesWhatWasCopiedMeanwhile() {
        let board = NSPasteboard(name: NSPasteboard.Name("handsfree-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("original", forType: .string)
        let restore = textInputAction("novo texto", requested: true, pasteboard: board).restore
        board.clearContents()
        board.setString("copiado pelo usuário", forType: .string)
        if let restore { restorePasteboard(restore, to: board) }
        #expect(board.string(forType: .string) == "copiado pelo usuário")
        board.releaseGlobally()
    }

    // A second paste that starts before the first one's clipboard was restored must still restore the user's content
    @Test func test_overlappingPastes_restoreTheUsersClipboard() {
        let board = NSPasteboard(name: NSPasteboard.Name("handsfree-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("original", forType: .string)
        let first = textInputAction("um", requested: true, pasteboard: board).restore
        let second = textInputAction("dois", requested: true, pasteboard: board).restore
        if let first { restorePasteboard(first, to: board) }
        #expect(board.string(forType: .string) == "dois")  // the second paste still needs its text
        if let second { restorePasteboard(second, to: board) }
        #expect(board.string(forType: .string) == "original")
        board.releaseGlobally()
    }

    @Test func test_textInputAction_typesShortText() {
        let (action, restore) = textInputAction("oi", requested: nil)
        if case .type(let text) = action { #expect(text == "oi") } else { Issue.record("expected typing") }
        #expect(restore == nil)
    }

    // The server is closing: the timer that would give the clipboard back will not run
    @Test func test_restorePendingPaste_givesTheUsersContentBackOnce() {
        let board = NSPasteboard(name: NSPasteboard.Name("handsfree-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("do usuário", forType: .string)
        restorePendingPaste(board)
        #expect(board.string(forType: .string) == "do usuário")  // nothing pending, nothing changed
        _ = textInputAction("da IA", requested: true, pasteboard: board)
        restorePendingPaste(board)
        #expect(board.string(forType: .string) == "do usuário")
        #expect(!hasPendingPaste(board))
        board.releaseGlobally()
    }

    @Test func test_restorePendingPaste_keepsWhatWasCopiedSince() {
        let board = NSPasteboard(name: NSPasteboard.Name("handsfree-test-\(UUID().uuidString)"))
        _ = textInputAction("da IA", requested: true, pasteboard: board)
        board.clearContents()
        board.setString("mais novo", forType: .string)
        restorePendingPaste(board)
        #expect(board.string(forType: .string) == "mais novo")
        board.releaseGlobally()
    }

    // The client left while a call was still on its way to Command+V: giving the clipboard back before it would make
    // the app paste what the user had copied
    @Test func test_finishPendingPaste_waitsForTheRunningCall() async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("handsfree-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("do usuário", forType: .string)
        let queue = InputQueue()
        await queue.acquire()  // the running call
        _ = textInputAction("da IA", requested: true, pasteboard: board)
        let finish = Task { await finishPendingPaste(queue: queue, pasteboard: board, delay: 0.05) }
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(board.string(forType: .string) == "da IA")
        await queue.release()
        await finish.value
        #expect(board.string(forType: .string) == "do usuário")
        board.releaseGlobally()
    }
}
