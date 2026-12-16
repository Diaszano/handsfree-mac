import Foundation
import MacosUseSDK

/// True when some element's text contains `text`, ignoring case.
func containsElement(_ response: ResponseData, text: String) -> Bool {
    response.elements.contains { $0.text?.localizedCaseInsensitiveContains(text) == true }
}

/// Seconds to wait for `waitFor`: 5 by default, kept short enough to fit the input guard's 30 s watchdog.
func clampedWaitTimeout(_ requested: Double?) -> Double {
    min(max(requested ?? 5, 0.5), 15)
}

/// Traverses until an element containing `text` shows up, the timeout passes or `shouldStop` says so (Esc).
/// Always hands back the last traversal, so a timeout still reports what is on screen.
func waitForElement(
    text: String, timeout: Double, pollNanoseconds: UInt64 = 250_000_000, shouldStop: () -> Bool = { false },
    traverse: () async -> ResponseData?
) async -> (found: Bool, last: ResponseData?) {
    let deadline = Date().addingTimeInterval(timeout)
    var last: ResponseData?
    while true {
        if let current = await traverse() {
            last = current
            if containsElement(current, text: text) { return (true, last) }
        }
        if shouldStop() || Date() >= deadline { return (false, last) }
        try? await Task.sleep(nanoseconds: pollNanoseconds)
    }
}
