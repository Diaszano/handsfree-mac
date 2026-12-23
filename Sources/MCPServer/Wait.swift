import Foundation
import MCP

/// True when some element's text contains `text`, ignoring case.
func containsElement(_ response: ResponseData, text: String) -> Bool {
    response.elements.contains { $0.text?.localizedCaseInsensitiveContains(text) == true }
}

/// Seconds to wait for `waitFor`: 5 by default, kept short enough to fit the input guard's 30 s watchdog.
func clampedWaitTimeout(_ requested: Double?) -> Double {
    clampedSeconds(requested, default: 5, in: 0.5...15)
}

/// `value` kept inside `range`; missing, NaN or infinite values (numbers can arrive as strings) give the default.
func clampedSeconds(_ value: Double?, default defaultValue: Double, in range: ClosedRange<Double>) -> Double {
    guard let value, value.isFinite else { return defaultValue }
    return min(max(value, range.lowerBound), range.upperBound)
}

/// False for a number no coordinate, size or delay can be (NaN, infinite, over a billion): converting it to an
/// integer would end the process. They come from arguments and from the frames apps report.
func isUsableNumber(_ value: Double) -> Bool {
    value.isFinite && abs(value) <= 1e9
}

/// Seconds to give the app after an action: the caller's `delayAfterAction`, else `seconds`.
func settleSeconds(_ options: ActionOptions, default seconds: Double = 0.2) -> Double {
    clampedSeconds(options.delayAfterAction, default: seconds, in: 0...10)
}

func settle(_ options: ActionOptions, default seconds: Double = 0.2) async {
    try? await Task.sleep(nanoseconds: UInt64(settleSeconds(options, default: seconds) * 1_000_000_000))
}

/// The wait that still fits before the input guard's watchdog releases it mid-call, leaving 3 s for the rest.
func waitBudget(requested: Double, elapsed: Double, watchdog: Double) -> Double {
    max(0.5, min(requested, watchdog - 3 - elapsed))
}

/// What to wait for, from `waitFor` (appear) or `waitForGone` (disappear); an empty text counts as absent.
func waitTarget(waitFor: String?, waitForGone: String?) throws -> (text: String, appear: Bool)? {
    switch (waitFor.flatMap { $0.isEmpty ? nil : $0 }, waitForGone.flatMap { $0.isEmpty ? nil : $0 }) {
    case (let text?, nil): return (text, true)
    case (nil, let text?): return (text, false)
    case (nil, nil): return nil
    default: throw MCPError.invalidParams("Pass waitFor or waitForGone, not both")
    }
}

/// The summary's `wait:` line.
func waitNote(text: String, appear: Bool, met: Bool, timeout: Double) -> String {
    let seconds = String(format: "%g", timeout)
    if appear { return met ? "'\(text)' appeared" : "timed out after \(seconds)s waiting for '\(text)'" }
    return met ? "'\(text)' disappeared" : "timed out after \(seconds)s waiting for '\(text)' to disappear"
}

/// Traverses until an element containing `text` shows up (or, with `appear: false`, until none does), the timeout
/// passes or `shouldStop` says so (Esc). Always hands back the last traversal, so a timeout still reports what is
/// on screen. `found` says the wait was met.
func waitForElement(
    text: String, appear: Bool = true, timeout: Double, pollNanoseconds: UInt64 = 250_000_000,
    shouldStop: () -> Bool = { false },
    traverse: () async -> ResponseData?
) async -> (found: Bool, last: ResponseData?) {
    let deadline = Date().addingTimeInterval(timeout)
    var last: ResponseData?
    while true {
        if let current = await traverse() {
            last = current
            if containsElement(current, text: text) == appear { return (true, last) }
        }
        if shouldStop() || Task.isCancelled || Date() >= deadline { return (false, last) }
        try? await Task.sleep(nanoseconds: pollNanoseconds)
    }
}
