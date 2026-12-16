import CoreGraphics
import MCP
import Testing

@testable import handsfree_mac

struct WindowTests {
    private func message(_ body: () throws -> Void) -> String {
        do {
            try body()
            return "no error"
        } catch {
            return error.localizedDescription
        }
    }

    @Test func test_parse_validatesTheAction() throws {
        #expect(
            message { _ = try parseWindowRequest(from: ["action": "zoom"], pid: 7) }
                .contains("'action' must be one of: raise, move, resize, minimize, restore, close."))
        #expect(
            message { _ = try parseWindowRequest(from: ["action": "move", "x": 1], pid: 7) }
                .contains("'move' needs 'x' and 'y'."))
        #expect(
            message { _ = try parseWindowRequest(from: ["action": "resize", "width": 1], pid: 7) }
                .contains("'resize' needs 'width' and 'height'."))
        let move = try parseWindowRequest(from: ["action": "move", "x": 10, "y": 20, "ref": "#e5"], pid: 7)
        #expect(move.action == .move && move.point == CGPoint(x: 10, y: 20) && move.ref == "e5")
        let resize = try parseWindowRequest(
            from: ["action": "resize", "width": 300, "height": 200, "title": "T"], pid: 7)
        #expect(resize.size == CGSize(width: 300, height: 200) && resize.title == "T")
    }

    @Test func test_chooseWindow_byTitle() throws {
        #expect(try chooseWindow(title: "B", titles: ["A", "B"], mainIndex: 0, pid: 7) == 1)
        #expect(try chooseWindow(title: "sem título", titles: ["Sem Título"], mainIndex: nil, pid: 7) == 0)
        #expect(
            message { _ = try chooseWindow(title: "X", titles: ["A", ""], mainIndex: 0, pid: 7) }
                == "No window titled 'X'. Windows: A, (untitled)")
        #expect(
            message { _ = try chooseWindow(title: "A", titles: ["A", "A"], mainIndex: 0, pid: 7) }
                == "'A' matches more than one window: A, A. Use ref.")
    }

    @Test func test_chooseWindow_withoutATarget() throws {
        #expect(try chooseWindow(title: nil, titles: ["A", "B"], mainIndex: 1, pid: 7) == 1)
        #expect(try chooseWindow(title: nil, titles: ["A"], mainIndex: nil, pid: 7) == 0)
        #expect(
            message { _ = try chooseWindow(title: nil, titles: ["A", "B"], mainIndex: nil, pid: 7) }
                == "The application with PID 7 has 2 windows and no main one: A, B. Pass ref or title.")
        #expect(
            message { _ = try chooseWindow(title: nil, titles: [], mainIndex: nil, pid: 7) }
                == "The application with PID 7 has no windows.")
    }

    @Test func test_errorTexts() {
        #expect(WindowError.refOutside(ref: "e9").localizedDescription == "ref e9 is not inside a window.")
        #expect(
            WindowError.refused(title: "T", what: "a new position", code: -25200).localizedDescription
                == #"Window "T" did not accept a new position: AXError -25200."#)
        #expect(WindowError.noCloseButton(title: "T").localizedDescription == #"Window "T" has no close button."#)
        #expect(WindowError.notClosed(title: "T").localizedDescription == #"Window "T" did not accept being closed."#)
    }

    // Calculator quits with its last window: the read after the close has no app to read, and that is success
    @Test func test_closeThatQuitsTheAppIsNotAnError() {
        let quit = afterClose(readError: "No running application found with PID 7.", appIsRunning: false)
        #expect(quit.error == nil && quit.note == "The app quit when its window closed.")
        let failed = afterClose(readError: "The app did not answer.", appIsRunning: true)
        #expect(failed.error == "The app did not answer." && failed.note == nil)
        let fine = afterClose(readError: nil, appIsRunning: true)
        #expect(fine.error == nil && fine.note == nil)
    }

    // A close button the app already destroyed is a window that did not close, not a stale ref of the caller's
    @Test func test_closeNote() throws {
        #expect(try closeNote(.pressed, title: "T") == nil)
        #expect(throws: WindowError.notClosed(title: "T")) { try closeNote(.stale, title: "T") }
        #expect(throws: WindowError.notClosed(title: "T")) { try closeNote(.unsupported, title: "T") }
    }

    @Test func test_summary() {
        let frame = CGRect(x: 349, y: 133, width: 560, height: 482)
        func summary(_ action: WindowAction, title: String = "T") -> String {
            windowSummary(WindowOutcome(title: title, action: action, frame: frame, note: nil))
        }
        #expect(summary(.move) == #"Window "T": moved to (349,133)."#)
        #expect(summary(.resize) == #"Window "T": resized to 560×482."#)
        #expect(summary(.minimize) == #"Window "T": minimized."#)
        #expect(summary(.restore) == #"Window "T": restored."#)
        #expect(summary(.close) == #"Window "T": closed."#)
        #expect(summary(.raise) == #"Window "T": raised."#)
        #expect(summary(.raise, title: "") == "Window (untitled): raised.")
        // A frame that could not be read back is not reported as zero
        let blind = WindowOutcome(title: "T", action: .move, frame: nil, note: nil)
        #expect(windowSummary(blind) == #"Window "T": moved."#)
        #expect(
            windowSummary(WindowOutcome(title: "T", action: .resize, frame: nil, note: nil)) == #"Window "T": resized."#
        )
    }

    // An app can refuse part of a move or a resize (minimum size, screen edge): say what it did
    @Test func test_frameNote() throws {
        let resize = try parseWindowRequest(from: ["action": "resize", "width": 200, "height": 100], pid: 7)
        let kept = CGRect(x: 0, y: 0, width: 560, height: 482)
        #expect(windowFrameNote(asked: resize, got: kept) == "Asked for 200×100; the app kept 560×482.")
        #expect(windowFrameNote(asked: resize, got: CGRect(x: 5, y: 5, width: 200, height: 100)) == nil)
        let move = try parseWindowRequest(from: ["action": "move", "x": 10, "y": 10], pid: 7)
        #expect(
            windowFrameNote(asked: move, got: CGRect(x: 10, y: 25, width: 9, height: 9))
                == "Asked for (10,10); the app put it at (10,25).")
        #expect(windowFrameNote(asked: move, got: CGRect(x: 10, y: 10, width: 9, height: 9)) == nil)
        #expect(windowFrameNote(asked: move, got: nil) == nil)
    }
}
