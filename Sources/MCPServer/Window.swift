import AppKit
import ApplicationServices
import MCP
import MacosUseSDK

enum WindowAction: String, CaseIterable, Sendable {
    case raise, move, resize, minimize, restore, close
}

struct WindowRequest: Sendable {
    let pid: pid_t
    let action: WindowAction
    let ref: String?
    let title: String?
    let point: CGPoint?
    let size: CGSize?
}

func parseWindowRequest(from args: [String: Value]?, pid: pid_t) throws -> WindowRequest {
    let names = WindowAction.allCases.map(\.rawValue).joined(separator: ", ")
    guard let action = (args?["action"]?.stringValue).flatMap(WindowAction.init(rawValue:)) else {
        throw MCPError.invalidParams("'action' must be one of: \(names).")
    }
    func pair(_ first: String, _ second: String) throws -> (Double, Double) {
        guard let one = try getOptionalDouble(from: args, key: first),
            let two = try getOptionalDouble(from: args, key: second)
        else { throw MCPError.invalidParams("'\(action.rawValue)' needs '\(first)' and '\(second)'.") }
        return (one, two)
    }
    var point: CGPoint?
    var size: CGSize?
    if action == .move {
        let (x, y) = try pair("x", "y")
        point = CGPoint(x: x, y: y)
    }
    if action == .resize {
        let (width, height) = try pair("width", "height")
        size = CGSize(width: width, height: height)
    }
    return WindowRequest(
        pid: pid, action: action, ref: (args?["ref"]?.stringValue).map(normalizeRef),
        title: args?["title"]?.stringValue, point: point, size: size)
}

enum WindowError: Error, LocalizedError, Equatable {
    case noWindows(pid: pid_t)
    case noMain(pid: pid_t, titles: [String])
    case missing(title: String, titles: [String])
    case ambiguous(title: String, titles: [String])
    case refOutside(ref: String)
    case refused(title: String, what: String, code: Int32)
    case noCloseButton(title: String)
    case notClosed(title: String)

    var errorDescription: String? {
        func list(_ titles: [String]) -> String {
            titles.map { $0.isEmpty ? "(untitled)" : $0 }.joined(separator: ", ")
        }
        switch self {
        case .noWindows(let pid): return "The application with PID \(pid) has no windows."
        case .noMain(let pid, let titles):
            return
                "The application with PID \(pid) has \(titles.count) windows and no main one: \(list(titles)). Pass ref or title."
        case .missing(let title, let titles): return "No window titled '\(title)'. Windows: \(list(titles))"
        case .ambiguous(let title, let titles):
            return "'\(title)' matches more than one window: \(list(titles)). Use ref."
        case .refOutside(let ref): return "ref \(ref) is not inside a window."
        case .refused(let title, let what, let code):
            return "\(windowName(title)) did not accept \(what): AXError \(code)."
        case .noCloseButton(let title): return "\(windowName(title)) has no close button."
        case .notClosed(let title): return "\(windowName(title)) did not accept being closed."
        }
    }
}

private func windowName(_ title: String) -> String {
    title.isEmpty ? "Window (untitled)" : "Window \"\(title)\""
}

/// The index of the window a request names: by title (matched as menu titles are, never by substring), else
/// the app's main window, else its only one.
func chooseWindow(title: String?, titles: [String], mainIndex: Int?, pid: pid_t) throws -> Int {
    guard !titles.isEmpty else { throw WindowError.noWindows(pid: pid) }
    guard let title else {
        if let mainIndex { return mainIndex }
        guard titles.count == 1 else { throw WindowError.noMain(pid: pid, titles: titles) }
        return 0
    }
    switch matchMenuTitle(title, in: titles) {
    case .found(let index): return index
    case .missing: throw WindowError.missing(title: title, titles: titles)
    case .ambiguous(let hits): throw WindowError.ambiguous(title: title, titles: hits.map { titles[$0] })
    }
}

struct WindowOutcome: Sendable {
    let title: String
    let action: WindowAction
    let frame: CGRect?
    let note: String?
}

func windowSummary(_ outcome: WindowOutcome) -> String {
    let done: String
    switch outcome.action {
    case .move: done = "moved" + (outcome.frame.map { " to (\(Int($0.minX)),\(Int($0.minY)))" } ?? "")
    case .resize: done = "resized" + (outcome.frame.map { " to \(Int($0.width))×\(Int($0.height))" } ?? "")
    case .minimize: done = "minimized"
    case .restore: done = "restored"
    case .close: done = "closed"
    case .raise: done = "raised"
    }
    return "\(windowName(outcome.title)): \(done)."
}

/// What to tell the caller when the app did not move or size the window as asked (minimum size, screen edge).
func windowFrameNote(asked: WindowRequest, got: CGRect?) -> String? {
    guard let got else { return nil }
    if let point = asked.point, abs(point.x - got.minX) >= 1 || abs(point.y - got.minY) >= 1 {
        return "Asked for (\(Int(point.x)),\(Int(point.y))); the app put it at (\(Int(got.minX)),\(Int(got.minY)))."
    }
    if let size = asked.size, abs(size.width - got.width) >= 1 || abs(size.height - got.height) >= 1 {
        return
            "Asked for \(Int(size.width))×\(Int(size.height)); the app kept \(Int(got.width))×\(Int(got.height))."
    }
    return nil
}

/// A close can end the app (Calculator quits with its last window): then the read after it has nothing to
/// read, which is the close working, not the call failing.
func afterClose(readError: String?, appIsRunning: Bool) -> (error: String?, note: String?) {
    readError != nil && !appIsRunning ? (nil, "The app quit when its window closed.") : (readError, nil)
}

/// The note of a close-button press that went through. A button the app already destroyed is a window that
/// did not close, not a stale ref of the caller's.
func closeNote(_ press: PressOutcome, title: String) throws -> String? {
    guard let note = try? clickAfterPress(press, ref: "", pid: 0) else { throw WindowError.notClosed(title: title) }
    return note
}

private func windowAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

/// The window a request targets, with its title as the app writes it.
@MainActor
private func targetWindow(_ request: WindowRequest) throws -> (AXUIElement, String) {
    func titled(_ window: AXUIElement) -> (AXUIElement, String) {
        (window, windowAttribute(window, kAXTitleAttribute) as? String ?? "")
    }
    if let ref = request.ref {
        let element = try resolveRef(pid: request.pid, ref: ref)
        if windowAttribute(element, kAXRoleAttribute) as? String == kAXWindowRole { return titled(element) }
        guard let owner = windowAttribute(element, kAXWindowAttribute), CFGetTypeID(owner) == AXUIElementGetTypeID()
        else { throw WindowError.refOutside(ref: ref) }
        return titled(owner as! AXUIElement)  // swiftlint:disable:this force_cast
    }
    let app = AXUIElementCreateApplication(request.pid)
    AXUIElementSetMessagingTimeout(app, 5.0)
    let windows = windowAttribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    let main = windowAttribute(app, kAXMainWindowAttribute)
    let index = try chooseWindow(
        title: request.title, titles: windows.map { titled($0).1 },
        mainIndex: main.flatMap { main in windows.firstIndex { CFEqual($0, main) } }, pid: request.pid)
    return titled(windows[index])
}

@MainActor
private func set(_ window: AXUIElement, _ attribute: String, _ value: CFTypeRef, title: String, what: String) throws {
    let error = AXUIElementSetAttributeValue(window, attribute as CFString, value)
    guard error == .success else { throw WindowError.refused(title: title, what: what, code: error.rawValue) }
}

/// Acts on one window between two reads of the tree. Accessibility only: nothing is posted as input, and only
/// `raise` changes which app is in front.
@MainActor
func runWindowRequest(_ request: WindowRequest, options: ActionOptions) async throws -> (ActionOutcome, WindowOutcome) {
    let (window, title) = try targetWindow(request)  // before any read: a read can renumber nothing, but fail early
    var outcome = ActionOutcome(traversalPid: request.pid)
    func read() -> (ResponseData?, String?) {
        do {
            return (try traverseApp(pid: request.pid, onlyVisibleElements: options.onlyVisibleElements), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }
    (outcome.traversalBefore, outcome.traversalBeforeError) = read()
    var note: String?
    var settle = 0.2
    switch request.action {
    case .move:
        var point = request.point ?? .zero
        try set(window, kAXPositionAttribute, AXValueCreate(.cgPoint, &point)!, title: title, what: "a new position")
    case .resize:
        var size = request.size ?? .zero
        try set(window, kAXSizeAttribute, AXValueCreate(.cgSize, &size)!, title: title, what: "a new size")
    case .minimize:
        try set(window, kAXMinimizedAttribute, kCFBooleanTrue, title: title, what: "being minimized")
        settle = 0.6  // the Dock animation
    case .restore:
        try set(window, kAXMinimizedAttribute, kCFBooleanFalse, title: title, what: "being restored")
        settle = 0.6
    case .close:
        guard let button = windowAttribute(window, kAXCloseButtonAttribute),
            CFGetTypeID(button) == AXUIElementGetTypeID()
        else { throw WindowError.noCloseButton(title: title) }
        // swiftlint:disable:next force_cast
        note = try closeNote(axPress(button as! AXUIElement), title: title)
    case .raise:
        if windowAttribute(window, kAXMinimizedAttribute) as? Bool == true {
            try set(window, kAXMinimizedAttribute, kCFBooleanFalse, title: title, what: "being restored")
            settle = 0.6
        }
        let error = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        guard error == .success else {
            throw WindowError.refused(title: title, what: "being raised", code: error.rawValue)
        }
        // AXRaise only reorders the window inside its app: the app has to come to the front too
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        await activateApp(pid: request.pid)
    }
    settle = clampedSeconds(options.delayAfterAction, default: settle, in: 0...10)
    try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
    let frame = currentFrame(window)
    (outcome.traversalAfter, outcome.traversalAfterError) = read()
    if request.action == .close {
        let running = NSRunningApplication(processIdentifier: request.pid).map { !$0.isTerminated } ?? false
        let quit = afterClose(readError: outcome.traversalAfterError, appIsRunning: running)
        (outcome.traversalAfterError, note) = (quit.error, quit.note ?? note)
    }
    return (
        outcome,
        WindowOutcome(
            title: title, action: request.action, frame: frame,
            note: note ?? windowFrameNote(asked: request, got: frame))
    )
}
