import Foundation
import MCP
import Testing

@testable import handsfree_mac

struct CallResponseTests {
    private func report(_ outcome: ActionOutcome = ActionOutcome(), waitNote: String? = nil) -> CallReport {
        CallReport(
            response: ToolResponse(), outcome: outcome, options: ActionOptions(traverseAfter: true),
            waitNote: waitNote, includeScreenshot: false)
    }

    private func text(_ result: CallTool.Result) -> String {
        if case .text(let text, _, _) = result.content.first { return text }
        return ""
    }

    @Test func test_isErrorReport_actionReadOrTimedOutWait() {
        #expect(!isErrorReport(report()))
        #expect(!isErrorReport(report(waitNote: "found 'x'")))
        #expect(isErrorReport(report(ActionOutcome(primaryActionError: "no"))))
        #expect(isErrorReport(report(ActionOutcome(traversalAfterError: "no"))))
        #expect(isErrorReport(report(waitNote: "timed out after 1s")))
        // A read nobody asked for does not count
        #expect(!isErrorReport(report(ActionOutcome(traversalBeforeError: "no"))))
    }

    @Test func test_writeReport_savesTheTreeAndNamesTheFile() throws {
        let dir = NSTemporaryDirectory() + "handsfree-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let params = CallTool.Parameters(name: "handsfree_refresh_traversal", arguments: nil)
        let result = writeReport(report(), params: params, outputDir: dir)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir)
        #expect(files.count == 1 && files[0].hasSuffix("_refresh_traversal.txt"))
        #expect(result.isError == false && text(result).contains("file: \(dir)/\(files[0])"))
    }

    // The action was done: the answer must say so even when the file cannot be saved
    @Test func test_writeReport_unwritableFolderIsAnErrorWithTheReason() {
        let params = CallTool.Parameters(name: "handsfree_refresh_traversal", arguments: nil)
        let result = writeReport(report(), params: params, outputDir: "/dev/null/x")
        #expect(result.isError == true && text(result).contains("file_error"))
    }
}
