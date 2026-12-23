import CoreGraphics
import Foundation
import MCP

/// Everything a finished call has to say, before it is written.
struct CallReport {
    var response: ToolResponse
    var outcome: ActionOutcome
    var options: ActionOptions
    var waitNote: String?
    /// Where the call clicked, marked on the screenshot.
    var clickPoint: CGPoint?
    /// Nil leaves it to `shouldCaptureScreenshot`.
    var includeScreenshot: Bool?
    var inlineScreenshot = false
}

/// True when the action failed, a read the call asked for failed, or its wait timed out.
func isErrorReport(_ report: CallReport) -> Bool {
    let (outcome, options) = (report.outcome, report.options)
    return outcome.primaryActionError != nil
        || (options.traverseBefore && outcome.traversalBeforeError != nil)
        || (options.traverseAfter && outcome.traversalAfterError != nil)
        || report.waitNote?.hasPrefix("timed out") == true
}

/// Saves the dump, takes the screenshot when wanted, and answers with the summary.
func writeReport(_ report: CallReport, params: CallTool.Parameters, outputDir: String) -> CallTool.Result {
    let (response, outcome) = (report.response, report.outcome)
    let resultTextString = response.menuListing ?? buildFlatTextResponse(response)

    var isError = isErrorReport(report)
    if isError {
        fputs(
            "warning: handler(CallTool): Action resulted in an error state (primary: \(outcome.primaryActionError ?? "nil"), before: \(outcome.traversalBeforeError ?? "nil"), after: \(outcome.traversalAfterError ?? "nil")).\n",
            stderr)
    }

    // --- Write flat text to file, return compact summary ---
    let timestamp = Int(Date().timeIntervalSince1970 * 1000)  // ms precision to avoid collisions
    let safeName = params.name.replacingOccurrences(of: "handsfree_", with: "")
    let filename = "\(timestamp)_\(safeName).txt"
    let filepath = "\(outputDir)/\(filename)"
    var writtenPath: String?
    var writeError: String?
    do {
        try prepareOutputDirectory(outputDir)
        try resultTextString.write(toFile: filepath, atomically: true, encoding: .utf8)
        writtenPath = filepath
        pruneResponseFilesIfDue(in: outputDir)
    } catch {
        isError = true
        writeError =
            "Action result: \(outcome.primaryActionError ?? "completed"); failed to save tree: \(error.localizedDescription)"
    }

    // --- Capture window screenshot ---
    var screenshotPath: String?
    let screenshotFilename = "\(timestamp)_\(safeName).png"
    let screenshotFilepath = "\(outputDir)/\(screenshotFilename)"
    // Use the effective PID (could be app-switched)
    let screenshotPid = response.appSwitchPid ?? response.traversalPid ?? report.options.pidForTraversal
    let wantsScreenshot = shouldCaptureScreenshot(
        toolName: params.name, requested: report.includeScreenshot, isError: isError, inline: report.inlineScreenshot)
    // Without the permission macOS hands back an empty image: say so instead (never ask: that opens a dialog)
    let screenshotNote =
        wantsScreenshot
        ? screenRecordingNote(granted: CGPreflightScreenCaptureAccess(), app: hostApp()) : nil
    if wantsScreenshot, screenshotNote == nil, let pid = screenshotPid {
        screenshotPath = captureWindowScreenshot(
            pid: pid, outputPath: screenshotFilepath, clickPoint: report.clickPoint,
            traversalWindowBounds: response.windowBounds,
            maxWidth: report.inlineScreenshot ? inlineScreenshotMaxWidth : nil)
    }

    let summary = buildCompactSummary(
        toolName: params.name, params: params, toolResponse: response, filepath: writtenPath,
        fileSize: resultTextString.utf8.count, screenshotPath: screenshotPath, writeError: writeError,
        fileText: resultTextString, waitNote: report.waitNote, screenshotNote: screenshotNote)

    var content: [Tool.Content] = [.text(summary)]
    if report.inlineScreenshot, let screenshotPath, let image = inlineImageContent(savedPath: screenshotPath) {
        content.append(image)
    }
    return .init(content: content, isError: isError)
}
