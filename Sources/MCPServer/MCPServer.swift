import AppKit  // For NSEvent.mouseLocation (cursor position save/restore)
import ApplicationServices  // For AXUIElement APIs (scroll-into-view, window bounds)
import CoreGraphics  // Still needed for CGPoint, CGEventFlags
import Foundation
import MCP
import MacosUseSDK  // <-- Import the SDK

// --- Function to get arguments from MCP Value ---
// Helper to extract typed values safely
func getRequiredString(from args: [String: Value]?, key: String) throws -> String {
    guard let val = args?[key]?.stringValue else {
        throw MCPError.invalidParams("Missing or invalid required string argument: '\(key)'")
    }
    return val
}

func getRequiredDouble(from args: [String: Value]?, key: String) throws -> Double {
    guard let value = try getOptionalDouble(from: args, key: key) else {
        throw MCPError.invalidParams("Missing required number argument: '\(key)'")
    }
    return value
}

func getRequiredInt(from args: [String: Value]?, key: String) throws -> Int {
    guard let value = try getOptionalInt(from: args, key: key) else {
        throw MCPError.invalidParams("Missing required integer argument: '\(key)'")
    }
    return value
}

// --- Get Optional arguments ---
// Helper for optional values
func getOptionalDouble(from args: [String: Value]?, key: String) throws -> Double? {
    guard let value = args?[key] else { return nil }  // Key not present is valid for optional
    if value.isNull { return nil }  // Explicit null is also valid
    switch value {
    case .int(let intValue):
        fputs("log: getOptionalDouble: converting int \(intValue) to double for key '\(key)'\n", stderr)
        return Double(intValue)
    case .double(let doubleValue):
        return doubleValue
    case .string(let stringValue):
        if let doubleValue = Double(stringValue) {
            fputs("log: getOptionalDouble: converting string \"\(stringValue)\" to double for key '\(key)'\n", stderr)
            return doubleValue
        }
        throw MCPError.invalidParams(
            "Invalid type for number argument: '\(key)', string \"\(stringValue)\" is not a valid number")
    default:
        throw MCPError.invalidParams(
            "Invalid type for number argument: '\(key)', expected Int, Double, or numeric String, got \(value)")
    }
}

func getOptionalInt(from args: [String: Value]?, key: String) throws -> Int? {
    guard let value = args?[key] else { return nil }  // Key not present is valid for optional
    if value.isNull { return nil }  // Explicit null is also valid

    if let doubleValue = value.doubleValue {
        if let intValue = Int(exactly: doubleValue) {
            fputs("log: getOptionalInt: converting exact double \(doubleValue) to int for key '\(key)'\n", stderr)
            return intValue
        } else {
            fputs(
                "warning: getOptionalInt: received non-exact double \(doubleValue) for key '\(key)', expecting integer.\n",
                stderr)
            throw MCPError.invalidParams(
                "Invalid type for integer argument: '\(key)', received non-exact Double \(doubleValue)")
        }
    }
    // Allow conversion from String (MCP clients may send numbers as strings)
    if let stringValue = value.stringValue, let intValue = Int(stringValue) {
        fputs("log: getOptionalInt: converting string \"\(stringValue)\" to int for key '\(key)'\n", stderr)
        return intValue
    }
    guard let intValue = value.intValue else {
        throw MCPError.invalidParams(
            "Invalid type for integer argument: '\(key)', expected Int, exact Double, or numeric String, got \(value)")
    }
    return intValue
}

func getOptionalBool(from args: [String: Value]?, key: String) throws -> Bool? {
    guard let value = args?[key] else { return nil }  // Key not present
    if value.isNull { return nil }  // Explicit null
    guard let boolValue = value.boolValue else {
        throw MCPError.invalidParams("Invalid type for boolean argument: '\(key)', expected Bool, got \(value)")
    }
    return boolValue
}

/// Click point from required x/y; centered on the element when width and height are given.
func hitPoint(from args: [String: Value]?) throws -> CGPoint {
    let x = try getRequiredDouble(from: args, key: "x")
    let y = try getRequiredDouble(from: args, key: "y")
    if let w = try getOptionalDouble(from: args, key: "width"),
        let h = try getOptionalDouble(from: args, key: "height")
    {
        return CGPoint(x: x + w / 2, y: y + h / 2)
    }
    return CGPoint(x: x, y: y)
}

/// "on #e42" when the call named its target by ref.
func refTarget(_ args: [String: Value]?) -> String? {
    (args?["ref"]?.stringValue).map { "on #\(normalizeRef($0))" }
}

/// x/y for summary text; missing or invalid values read as 0.
func optionalPoint(from args: [String: Value]?) -> (x: Int, y: Int) {
    let x = (try? getOptionalDouble(from: args, key: "x")) ?? nil
    let y = (try? getOptionalDouble(from: args, key: "y")) ?? nil
    return (Int(x ?? 0), Int(y ?? 0))
}

/// Polls `condition` until it holds (checked before the first wait) or `timeout` seconds pass.
func waitUntil(timeout: TimeInterval, pollNanoseconds: UInt64 = 20_000_000, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if condition() { return true }
        if Date() >= deadline { return false }
        try? await Task.sleep(nanoseconds: pollNanoseconds)
    }
}

/// True for actions whose payload is user text (it may be a password).
func carriesText(_ action: PrimaryAction) -> Bool {
    guard case .input(let input) = action else { return false }
    switch input {
    case .type, .axSetValue: return true
    default: return false
    }
}

/// Runs `body` with stderr pointed at /dev/null. The SDK logs typed text and AX values verbatim and MCP
/// clients keep the server's stderr on disk; without a spare descriptor `body` runs unsilenced.
private let stderrSilenceLock = NSLock()
private var stderrSilenceDepth = 0
private var stderrSavedDescriptor: Int32 = -1

/// Points stderr at /dev/null until the matching `restoreStderr()`. Counted, because tool calls can overlap:
/// a second call saving "the current stderr" would save /dev/null and later restore it for good.
func silenceStderr() {
    stderrSilenceLock.lock()
    defer { stderrSilenceLock.unlock() }
    stderrSilenceDepth += 1
    guard stderrSilenceDepth == 1 else { return }
    fflush(stderr)
    let saved = dup(STDERR_FILENO)
    let null = open("/dev/null", O_WRONLY)
    guard saved >= 0, null >= 0 else {
        if saved >= 0 { close(saved) }
        if null >= 0 { close(null) }
        return
    }
    dup2(null, STDERR_FILENO)
    close(null)
    stderrSavedDescriptor = saved
}

func restoreStderr() {
    stderrSilenceLock.lock()
    defer { stderrSilenceLock.unlock() }
    stderrSilenceDepth -= 1
    guard stderrSilenceDepth == 0, stderrSavedDescriptor >= 0 else { return }
    fflush(stderr)
    dup2(stderrSavedDescriptor, STDERR_FILENO)
    close(stderrSavedDescriptor)
    stderrSavedDescriptor = -1
}

func withStderrSilenced<T>(_ body: () async -> T) async -> T {
    silenceStderr()
    let result = await body()
    restoreStderr()
    return result
}

/// `performAction`, keeping the text of type and set-value actions out of the log.
@MainActor
func runAction(_ action: PrimaryAction, options: ActionOptions) async -> ActionResult {
    guard carriesText(action) else { return await performAction(action: action, optionsInput: options) }
    fputs("log: handler(CallTool): sending text (content not logged)\n", stderr)
    return await withStderrSilenced { await performAction(action: action, optionsInput: options) }
}

/// What one tool call produced: the reads before and after, and how the action went.
struct ActionOutcome: Sendable {
    var openResult: AppOpenerResult?
    var traversalPid: pid_t?
    var traversalBefore: ResponseData?
    var traversalAfter: ResponseData?
    var primaryActionError: String?
    var traversalBeforeError: String?
    var traversalAfterError: String?
}

/// Reads the tree (when asked), runs the action through the SDK, reads again (when asked). The SDK only opens
/// the app or posts the input: its own reads activate the app and keep no element references.
@MainActor
func runStep(_ action: PrimaryAction, options: ActionOptions, before: Bool, after: Bool) async -> ActionOutcome {
    var outcome = ActionOutcome()
    func read(_ pid: pid_t?) -> (ResponseData?, String?) {
        guard let pid else { return (nil, "PID unavailable") }
        do {
            return (try traverseApp(pid: pid, onlyVisibleElements: options.onlyVisibleElements), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }
    if before { (outcome.traversalBefore, outcome.traversalBeforeError) = read(options.pidForTraversal) }
    if case .traverseOnly = action {
    } else {
        var inputOptions = options
        inputOptions.traverseBefore = false
        inputOptions.traverseAfter = false
        inputOptions.showDiff = false
        let result = await runAction(action, options: inputOptions)
        outcome.openResult = result.openResult
        outcome.primaryActionError = result.primaryActionError
    }
    outcome.traversalPid = outcome.openResult?.pid ?? options.pidForTraversal
    // A failed open has no app to read: its own error is the whole story
    if after, outcome.traversalPid != nil || outcome.primaryActionError == nil {
        (outcome.traversalAfter, outcome.traversalAfterError) = read(outcome.traversalPid)
    }
    return outcome
}

/// How a click on a known element will go, decided (and, for a press, done) before the app is activated.
struct ClickPlan: Sendable {
    /// AXPress was performed: there is nothing left to click.
    var pressed = false
    /// The tree as it was before the press.
    var before: ResponseData?
    var note: String?
    /// Center of the element now, for a click with the mouse; nil when it has no frame.
    var point: CGPoint?
    /// `[AXButton] "Open"`, for the summary.
    var target = ""
}

/// Presses the element `id` names through accessibility when `allowPress` holds and it (or a near ancestor)
/// takes AXPress; otherwise says where to click. Falls back to the mouse only when the app says the press is
/// unsupported: any other error may come after the press took effect, and clicking again would act twice.
@MainActor
func pressOrLocate(pid: pid_t, id: String, allowPress: Bool, before: ResponseData?, onlyVisible: Bool) throws
    -> ClickPlan
{
    // Resolved before any read: a read replaces the set of elements the store holds
    let element = try resolveRef(pid: pid, ref: id)
    let attributes = ElementAttributes(element)
    var plan = ClickPlan()
    plan.target =
        (["[\(attributes.role)]"]
        + (combinedText(attributes.textParts).map { ["\"\(truncate($0, maxLen: 40))\""] } ?? []))
        .joined(separator: " ")
    if allowPress, let target = nearestAccepting(element, maxLevels: 2, parent: axParent, accepts: acceptsPress) {
        let beforeRead = try before ?? traverseApp(pid: pid, onlyVisibleElements: onlyVisible)
        if let note = try clickAfterPress(axPress(target), ref: id, pid: pid) {
            plan.pressed = true
            plan.before = beforeRead
            plan.note = note
            return plan
        }
    }
    if let frame = currentFrame(element) { plan.point = CGPoint(x: frame.midX, y: frame.midY) }
    return plan
}

/// What an accessibility tool does to its target.
enum AXOperation: Sendable {
    case press
    case setValue(String)
    case setSelected(Bool)
}

/// An action done through the accessibility API alone: no mouse, no keyboard, so no need to activate the app.
/// The target is `ref` (an id from the dump) or, without one, the element under `point`.
struct AXRequest: Sendable {
    let pid: pid_t
    let ref: String?
    let point: CGPoint?
    let operation: AXOperation
}

func makeAXRequest(from args: [String: Value]?, pid: pid_t, operation: AXOperation) throws -> AXRequest {
    if let ref = args?["ref"]?.stringValue, !ref.isEmpty {
        return AXRequest(pid: pid, ref: normalizeRef(ref), point: nil, operation: operation)
    }
    guard try getOptionalDouble(from: args, key: "x") != nil, try getOptionalDouble(from: args, key: "y") != nil
    else { throw MCPError.invalidParams("Either 'ref' or both 'x' and 'y' must be provided") }
    return AXRequest(pid: pid, ref: nil, point: try hitPoint(from: args), operation: operation)
}

/// Reads the tree, performs the request, waits for the app to settle, reads again. Throws before acting when
/// the ref is stale or its element does not take the operation.
@MainActor
func runAXRequest(_ request: AXRequest, options: ActionOptions) async throws -> ActionOutcome {
    // Resolved before any read: a read replaces the set of elements the store holds
    var target: AXUIElement?
    if let ref = request.ref {
        let element = try resolveRef(pid: request.pid, ref: ref)
        let (levels, what, accepts): (Int, String, (AXUIElement) -> Bool) =
            switch request.operation {
            case .press: (2, "AXPress", acceptsPress)
            case .setValue: (2, "AXValue", { isSettable($0, kAXValueAttribute) })
            case .setSelected: (5, "AXSelected", { isSettable($0, kAXSelectedAttribute) })
            }
        target = nearestAccepting(element, maxLevels: levels, parent: axParent, accepts: accepts)
        guard target != nil else { throw RefError.notAccepted(ref: ref, what: what) }
    }
    var outcome = ActionOutcome(traversalPid: request.pid)
    func read() -> (ResponseData?, String?) {
        do {
            return (try traverseApp(pid: request.pid, onlyVisibleElements: options.onlyVisibleElements), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }
    (outcome.traversalBefore, outcome.traversalBeforeError) = read()
    outcome.primaryActionError = performAX(request, on: target)
    let settle = clampedSeconds(options.delayAfterAction, default: 0.2, in: 0...10)
    try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
    (outcome.traversalAfter, outcome.traversalAfterError) = read()
    return outcome
}

/// The error message, or nil when the app accepted the operation.
@MainActor
private func performAX(_ request: AXRequest, on target: AXUIElement?) -> String? {
    if let target, let ref = request.ref {
        func failure(_ error: AXError, _ what: String) -> String? {
            error == .success ? nil : "\(what) failed on ref \(ref): AXError \(error.rawValue)"
        }
        switch request.operation {
        case .press:
            return pressFailureMessage(axPress(target), ref: ref, pid: request.pid)
        case .setValue(let value): return failure(axSetValue(target, value), "Setting AXValue")
        case .setSelected(let selected): return failure(axSetSelected(target, selected), "Setting AXSelected")
        }
    }
    guard let point = request.point else { return "No target" }
    // Straight to the SDK's AX functions: its performAction would activate the app first
    do {
        switch request.operation {
        case .press: try pressAccessibilityElement(pid: request.pid, at: point)
        case .setValue(let value):
            // The SDK logs the value it writes
            silenceStderr()
            defer { restoreStderr() }
            try setAccessibilityValue(pid: request.pid, at: point, value: value)
        case .setSelected(let selected): try setAccessibilitySelected(pid: request.pid, at: point, selected: selected)
        }
        return nil
    } catch {
        return error.localizedDescription
    }
}

/// A key posted with modifier flags leaves them held in the HID event state, so later typing would arrive as
/// shortcuts (text typed after Command+A becomes Command+<char>). An empty flagsChanged event releases them.
func releaseModifiers() {
    guard let event = CGEvent(source: CGEventSource(stateID: .hidSystemState)) else { return }
    event.type = .flagsChanged
    event.flags = []
    event.post(tap: .cghidEventTap)
}

/// Bring the target app to the front so input lands in it; returns as soon as it is active.
func activateApp(pid: pid_t) async {
    FrontLog.shared.note(pid: pid)
    guard let runningApp = NSRunningApplication(processIdentifier: pid), !runningApp.isActive else { return }
    runningApp.activate(options: [])
    _ = await waitUntil(timeout: 0.5) { runningApp.isActive }
}

// --- NEW Helper to parse modifier flags ---
func parseFlags(from value: Value?) throws -> CGEventFlags {
    guard let value, !value.isNull else { return [] }
    guard let arrayValue = value.arrayValue else {
        throw MCPError.invalidParams("Modifiers must be an array of strings, got \(value)")
    }

    var flags: CGEventFlags = []
    for flagValue in arrayValue {
        guard let flagString = flagValue.stringValue else {
            throw MCPError.invalidParams("Invalid modifierFlags array: contains non-string element \(flagValue)")
        }
        switch flagString.lowercased() {
        // Standard modifiers
        case "capslock", "caps": flags.insert(.maskAlphaShift)
        case "shift": flags.insert(.maskShift)
        case "control", "ctrl": flags.insert(.maskControl)
        case "option", "opt", "alt": flags.insert(.maskAlternate)
        case "command", "cmd": flags.insert(.maskCommand)
        // Other potentially useful flags
        case "help": flags.insert(.maskHelp)
        case "function", "fn": flags.insert(.maskSecondaryFn)
        case "numericpad", "numpad": flags.insert(.maskNumericPad)
        // Non-keyed state (less common for press simulation)
        // case "noncoalesced": flags.insert(.maskNonCoalesced)
        default:
            // Pressing the bare key instead (q for Command+q) would do something else entirely
            throw MCPError.invalidParams(
                "Unknown modifier '\(flagString)'. Valid: CapsLock, Shift, Control, Option, Command, Function, NumericPad, Help."
            )
        }
    }
    return flags
}

// --- Enriched Data Structures (adds in_viewport metadata) ---

// snake_case names are the JSON wire format.
// swift-format-ignore: AlwaysUseLowerCamelCase
// swiftlint:disable identifier_name
struct EnrichedElementData: Codable {
    var role: String
    var text: String?
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var in_viewport: Bool?
    var state: [String] = []
    /// The element's id in `ElementStore`: what a tool takes as `ref`.
    var id: String?
}
// swiftlint:enable identifier_name

// snake_case names are the JSON wire format.
// swift-format-ignore: AlwaysUseLowerCamelCase
// swiftlint:disable identifier_name
struct EnrichedResponseData: Codable {
    let app_name: String
    var elements: [EnrichedElementData]
    var stats: Statistics
    let processing_time_seconds: String
}
// swiftlint:enable identifier_name

// snake_case names are the JSON wire format.
// swift-format-ignore: AlwaysUseLowerCamelCase
// swiftlint:disable identifier_name
/// Diff element: role, text, viewport status, and coordinates for spatial targeting
struct DiffElementData: Codable {
    var role: String
    var text: String?
    var in_viewport: Bool?
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var state: [String] = []
    var id: String?
}
// swiftlint:enable identifier_name

struct DiffAttributeChange: Codable {
    let attributeName: String
    let addedText: String?
    let removedText: String?
    let oldValue: String?
    let newValue: String?
}

struct DiffModifiedElement: Codable {
    let before: DiffElementData
    let after: DiffElementData
    let changes: [DiffAttributeChange]
}

struct EnrichedTraversalDiff: Codable {
    let added: [DiffElementData]
    let removed: [DiffElementData]
    let modified: [DiffModifiedElement]
}

/// Simplified response: returns either a full traversal (open/refresh) or a diff (click/type/press)
struct ToolResponse: Codable {
    var openResult: AppOpenerResult?
    var traversalPid: pid_t?
    var traversal: EnrichedResponseData?  // for open/refresh: full current state
    var diff: EnrichedTraversalDiff?  // for click/type/press: what changed
    var primaryActionError: String?
    var traversalError: String?

    // Cross-app handoff: populated when a different app became frontmost after the action
    var appSwitchPid: pid_t?
    var appSwitchAppName: String?
    var appSwitchTraversal: EnrichedResponseData?

    // Sheet/dialog detection
    var sheetDetected: Bool?

    // A click by ref or element text: "ax-press" or "synthetic-click", what was clicked, and a caution if any
    var method: String?
    var actionTarget: String?
    var actionNote: String?

    // The menu tool: the path as the app titles it, and the items of a level when it listed instead of pressing
    var menuPath: [String]?
    var menuListing: String?

    // The window tool: what was done to which window
    var windowSummary: String?

    // Elements whose only change is their position, when there are too many to list (see `maxListedMoves`)
    var movedCount: Int?
    // State changes of elements without a frame (items of closed menus), when there were any: not listed
    var unlistedStateChanges: Int?

    // Window bounds from traversal (used to match correct CGWindow for screenshots)
    var windowBounds: CGRect?
}

// --- Sheet Detection ---

/// Frame of the sheet (file dialog, save sheet) open in the app, for viewport scoping.
func sheetBounds(in response: ResponseData?) -> CGRect? {
    for element in response?.elements ?? [] where element.role.hasPrefix("AXSheet") {
        if let x = element.x, let y = element.y, let width = element.width, let height = element.height {
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }
    return nil
}

// --- Viewport Detection Helpers ---

/// Extract window bounds from traversal data by finding the AXWindow element
func getWindowBoundsFromTraversal(_ responseData: ResponseData?) -> CGRect? {
    guard let response = responseData else { return nil }
    for element in response.elements {
        if element.role == "AXWindow",
            let x = element.x, let y = element.y,
            let w = element.width, let h = element.height
        {
            return CGRect(x: x, y: y, width: w, height: h)
        }
    }
    return nil
}

/// Extract bounds for ALL windows from traversal data.
/// Used for multi-window viewport detection (e.g. Sparkle update dialogs).
func getAllWindowBoundsFromTraversal(_ responseData: ResponseData?) -> [CGRect] {
    guard let response = responseData else { return [] }
    return response.elements.compactMap { element in
        guard element.role == "AXWindow",
            let x = element.x, let y = element.y,
            let w = element.width, let h = element.height
        else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// Get bounds for ALL windows of a PID from the accessibility API
func getAllWindowBoundsFromAPI(pid: pid_t) -> [CGRect] {
    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appElement, 5.0)
    var windowsRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appElement, "AXWindows" as CFString, &windowsRef) == .success,
        let windows = windowsRef as? [AXUIElement]
    else { return [] }
    return windows.compactMap { getAXElementFrame($0) }
}

/// Check if a point falls within any of the given window bounds
func isPointInAnyWindow(_ point: CGPoint, windows: [CGRect]) -> Bool {
    return windows.contains { $0.contains(point) }
}

/// Error text for a scroll point outside every window of the app (the wheel event would land on another app
/// and still report success); nil when it is inside one, or when the app exposes no window to judge by.
func scrollPointError(_ point: CGPoint, windows: [CGRect]) -> String? {
    guard !windows.isEmpty, !isPointInAnyWindow(point, windows: windows) else { return nil }
    let list = windows.map {
        "(\(Int($0.origin.x)),\(Int($0.origin.y)) \(Int($0.width))×\(Int($0.height)))"
    }
    return
        "Scroll point (\(Int(point.x)),\(Int(point.y))) is outside every window of the app. Windows: \(list.joined(separator: ", "))"
}

/// Find the window (element + frame) whose frame contains the given point.
/// Searches all AXWindows of the app; falls back to AXMainWindow if none matches.
func getWindowContainingPoint(appElement: AXUIElement, point: CGPoint) -> (element: AXUIElement, bounds: CGRect)? {
    var windowsRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(appElement, "AXWindows" as CFString, &windowsRef) == .success,
        let windows = windowsRef as? [AXUIElement]
    {
        for window in windows {
            AXUIElementSetMessagingTimeout(window, 5.0)
            guard let frame = getAXElementFrame(window) else { continue }
            if frame.contains(point) {
                fputs("log: getWindowContainingPoint: matched window \(frame) for point \(point)\n", stderr)
                return (window, frame)
            }
        }
    }
    // Fallback to main window
    var winRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appElement, "AXMainWindow" as CFString, &winRef) == .success else { return nil }
    let win = winRef as! AXUIElement
    AXUIElementSetMessagingTimeout(win, 5.0)
    guard let frame = getAXElementFrame(win) else { return nil }
    fputs("log: getWindowContainingPoint: no window contains \(point), falling back to main window \(frame)\n", stderr)
    return (win, frame)
}

/// Get window bounds directly from the accessibility API
func getWindowBoundsFromAPI(pid: pid_t) -> CGRect? {
    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appElement, 5.0)

    var windowValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appElement, "AXMainWindow" as CFString, &windowValue) == .success else {
        fputs("warning: getWindowBoundsFromAPI: could not get main window for pid \(pid)\n", stderr)
        return nil
    }
    let windowElement = windowValue as! AXUIElement

    var positionValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(windowElement, "AXPosition" as CFString, &positionValue) == .success else {
        fputs("warning: getWindowBoundsFromAPI: could not get window position\n", stderr)
        return nil
    }
    var position = CGPoint.zero
    AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)

    var sizeValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(windowElement, "AXSize" as CFString, &sizeValue) == .success else {
        fputs("warning: getWindowBoundsFromAPI: could not get window size\n", stderr)
        return nil
    }
    var size = CGSize.zero
    AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)

    return CGRect(origin: position, size: size)
}

/// Capture a screenshot of the window(s) belonging to a given PID and save as PNG.
/// If `clickPoint` is provided (screen coordinates), draws a red crosshair at that location.
/// Returns the file path on success, nil on failure.
///
/// IMPORTANT: The actual CGWindowListCreateImage call runs in a **subprocess**
/// (screenshot-helper) so that the ReplayKit framework — loaded as a side-effect
/// by macOS — dies with the subprocess instead of spinning at ~19% CPU forever
/// in the parent MCP server process.
func captureWindowScreenshot(
    pid: pid_t, outputPath: String, clickPoint: CGPoint? = nil, traversalWindowBounds: CGRect? = nil
) -> String? {
    // Get the list of windows for this PID
    guard
        let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]
    else {
        fputs("warning: captureWindowScreenshot: could not get window list\n", stderr)
        return nil
    }

    // Find the correct window for this PID.
    // Strategy: if we have traversal window bounds, match the CGWindow whose bounds
    // best overlap with the traversal window. Otherwise fall back to largest window.
    var targetWindowID: CGWindowID?
    var windowBoundsDict: CFDictionary?
    var bestScore: CGFloat = 0

    for window in windowList {
        guard let ownerPID = window[kCGWindowOwnerPID as String] as? pid_t,
            ownerPID == pid,
            let layer = window[kCGWindowLayer as String] as? Int,
            layer == 0,
            let windowID = window[kCGWindowNumber as String] as? CGWindowID
        else {
            continue
        }
        let bounds = window[kCGWindowBounds as String] as! CFDictionary
        var rect = CGRect.zero
        CGRectMakeWithDictionaryRepresentation(bounds, &rect)

        let score: CGFloat
        if let twb = traversalWindowBounds {
            let intersection = rect.intersection(twb)
            score = intersection.isNull ? 0 : intersection.width * intersection.height
        } else {
            score = rect.width * rect.height
        }

        if score > bestScore {
            bestScore = score
            targetWindowID = windowID
            windowBoundsDict = bounds
        }
    }
    if let windowID = targetWindowID {
        fputs("log: captureWindowScreenshot: selected window \(windowID) (score=\(Int(bestScore)))\n", stderr)
    }

    guard let windowID = targetWindowID else {
        fputs("warning: captureWindowScreenshot: no on-screen window found for PID \(pid)\n", stderr)
        return nil
    }

    // Find the screenshot-helper binary next to our own executable
    let myPath = CommandLine.arguments[0]
    let myDir = (myPath as NSString).deletingLastPathComponent
    let helperPath = (myDir as NSString).appendingPathComponent("screenshot-helper")

    guard FileManager.default.fileExists(atPath: helperPath) else {
        fputs("warning: captureWindowScreenshot: screenshot-helper not found at \(helperPath)\n", stderr)
        return nil
    }

    // Build arguments for the subprocess
    var helperArgs = [String(windowID), outputPath]

    if let clickPoint = clickPoint, let boundsDict = windowBoundsDict {
        var windowRect = CGRect.zero
        CGRectMakeWithDictionaryRepresentation(boundsDict, &windowRect)
        helperArgs += ["--click", "\(clickPoint.x),\(clickPoint.y)"]
        helperArgs += [
            "--bounds", "\(windowRect.origin.x),\(windowRect.origin.y),\(windowRect.width),\(windowRect.height)",
        ]
        fputs(
            "log: captureWindowScreenshot: invoking subprocess with click=\(clickPoint.x),\(clickPoint.y) bounds=\(windowRect)\n",
            stderr)
    }

    fputs("log: captureWindowScreenshot: launching screenshot-helper for window \(windowID)...\n", stderr)

    // Run screenshot-helper in a subprocess — ReplayKit dies when it exits
    let process = Process()
    process.executableURL = URL(fileURLWithPath: helperPath)
    process.arguments = helperArgs

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    do {
        try process.run()
    } catch {
        fputs("warning: captureWindowScreenshot: failed to launch screenshot-helper: \(error)\n", stderr)
        return nil
    }

    // Wait with timeout
    let timeoutSeconds = 5.0
    let deadline = DispatchTime.now() + timeoutSeconds
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async {
        process.waitUntilExit()
        group.leave()
    }

    if group.wait(timeout: deadline) == .timedOut {
        process.terminate()
        fputs("warning: captureWindowScreenshot: screenshot-helper timed out (\(timeoutSeconds)s)\n", stderr)
        return nil
    }

    // Forward stderr from the helper
    let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
    if !stderrData.isEmpty, let stderrStr = String(data: stderrData, encoding: .utf8) {
        fputs(stderrStr, stderr)
    }

    guard process.terminationStatus == 0 else {
        fputs(
            "warning: captureWindowScreenshot: screenshot-helper exited with status \(process.terminationStatus)\n",
            stderr)
        return nil
    }

    let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
    let result = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)

    if let path = result, !path.isEmpty {
        fputs("log: captureWindowScreenshot: screenshot saved via subprocess to \(path)\n", stderr)
        return path
    }

    return nil
}

/// Enrich a ResponseData with in_viewport metadata for each element
func enrichResponseData(_ response: ResponseData, windowBounds: CGRect?, allWindowBounds: [CGRect] = [])
    -> EnrichedResponseData
{
    // Use all window bounds if available; fall back to single windowBounds
    let boundsToCheck: [CGRect]
    if !allWindowBounds.isEmpty {
        boundsToCheck = allWindowBounds
    } else if let bounds = windowBounds {
        boundsToCheck = [bounds]
    } else {
        boundsToCheck = []
    }
    let enrichedElements = response.elements.map { element -> EnrichedElementData in
        let inViewport: Bool?
        if let x = element.x, let y = element.y, !boundsToCheck.isEmpty {
            inViewport = isPointInAnyWindow(CGPoint(x: x, y: y), windows: boundsToCheck)
        } else {
            inViewport = nil
        }
        return EnrichedElementData(
            role: element.role, text: element.text,
            x: element.x, y: element.y,
            width: element.width, height: element.height,
            in_viewport: inViewport, state: element.state, id: element.id
        )
    }
    return EnrichedResponseData(
        app_name: response.app_name,
        elements: enrichedElements,
        stats: response.stats,
        processing_time_seconds: response.processing_time_seconds
    )
}

/// Grid cell of `value` for cells of `size` points, clamped so odd coordinates cannot overflow Int.
func gridCell(_ value: Double, size: Double) -> Int {
    guard value.isFinite else { return 0 }
    return Int(max(-1e9, min(1e9, (value / size).rounded(.down))))
}

/// Text lookup for diff elements without scanning the whole traversal for each one.
/// Same results as the original linear scans: containment picks the first text element (in traversal
/// order) inside the frame; proximity picks the first same-role element within 2pt and reads the next entries.
struct TextIndex {
    private let elements: [ElementData]
    private let texted: [(index: Int, x: Double, y: Double)]  // elements with text and a position, sorted by y
    private let grid: [String: [Int]]  // role + 2pt cell -> ascending element indices

    init(_ traversal: ResponseData?) {
        elements = traversal?.elements ?? []
        var texted: [(index: Int, x: Double, y: Double)] = []
        var grid: [String: [Int]] = [:]
        for (i, el) in elements.enumerated() {
            guard let x = el.x, let y = el.y else { continue }
            if let text = el.text, !text.isEmpty { texted.append((i, x, y)) }
            grid[TextIndex.key(el.role, x, y), default: []].append(i)
        }
        self.texted = texted.sorted { ($0.y, $0.index) < ($1.y, $1.index) }
        self.grid = grid
    }

    private static func key(_ role: String, _ x: Double, _ y: Double) -> String {
        "\(role)|\(gridCell(x, size: 2))|\(gridCell(y, size: 2))"
    }

    func text(for element: ElementData) -> String? {
        if let text = element.text, !text.isEmpty { return text }
        if let x = element.x, let y = element.y, let w = element.width, let h = element.height {
            let bounds = CGRect(x: x, y: y, width: w, height: h)
            var low = 0
            var high = texted.count
            while low < high {  // first entry with y >= bounds.minY
                let mid = (low + high) / 2
                if texted[mid].y < bounds.minY { low = mid + 1 } else { high = mid }
            }
            var best: Int?
            var k = low
            while k < texted.count, texted[k].y <= bounds.maxY {
                let candidate = texted[k]
                if bounds.contains(CGPoint(x: candidate.x, y: candidate.y)), best == nil || candidate.index < best! {
                    best = candidate.index
                }
                k += 1
            }
            if let best { return elements[best].text }
        }
        if let x = element.x, let y = element.y {
            var first: Int?
            for dx in -1...1 {
                for dy in -1...1 {
                    let cell = TextIndex.key(element.role, x + 2 * Double(dx), y + 2 * Double(dy))
                    for i in grid[cell] ?? []
                    where abs((elements[i].x ?? .infinity) - x) < 2 && abs((elements[i].y ?? .infinity) - y) < 2 {
                        if first == nil || i < first! { first = i }
                        break
                    }
                }
            }
            if let i = first {
                for j in (i + 1)..<min(i + 6, elements.count) {
                    if let text = elements[j].text, !text.isEmpty { return text }
                    if elements[j].role.contains("AXRow") && j > i + 1 { break }
                }
            }
        }
        return nil
    }
}

/// Text for a container element (AXRow, AXCell): see `TextIndex`. Build the index once when looking up many.
func findTextForElement(_ element: ElementData, in traversal: ResponseData?) -> String? {
    TextIndex(traversal).text(for: element)
}

/// Returns true if the role represents a scroll-bar component (noise in diffs).
func isScrollBarNoise(_ role: String) -> Bool {
    let lower = role.lowercased()
    return lower.contains("scrollbar") || lower.contains("scroll bar") || lower.contains("value indicator")
        || lower.contains("page button") || lower.contains("arrow button")
}

/// Returns true if the role is a structural container that's noise without text.
func isStructuralNoise(_ role: String, text: String?) -> Bool {
    if let text = text, !text.isEmpty { return false }
    let lower = role.lowercased()
    return lower.contains("axrow") || lower.contains("outline row") || lower.contains("axcell")
        || lower.contains("cell") || lower.contains("axcolumn") || lower.contains("column") || lower.contains("axmenu")
        || lower.contains("menu")
}

/// Element pair matched across two traversals whose text differs.
struct ElementChange {
    let before: ElementData
    let after: ElementData
}

struct TraversalChanges {
    var added: [ElementData] = []
    var removed: [ElementData] = []
    var modified: [ElementChange] = []
    /// State changes of elements without a frame: not listed (see `diffTraversals`), but they did happen.
    var unlistedStateChanges = 0
}

/// True when the element sits more than `tolerance` points from where it was.
func movedBeyond(_ tolerance: Double, _ before: ElementData, _ after: ElementData) -> Bool {
    guard let bx = before.x, let by = before.y, let ax = after.x, let ay = after.y else { return false }
    return (bx - ax) * (bx - ax) + (by - ay) * (by - ay) > tolerance * tolerance
}

/// A diff lists up to this many elements that only moved; past it, it gives their count.
let maxListedMoves = 10

/// "x:10 y:20 w:30 h:40", the dump's notation; empty without a full frame.
func frameText(_ element: ElementData) -> String {
    guard let x = element.x, let y = element.y, let w = element.width, let h = element.height else { return "" }
    return "x:\(Int(x)) y:\(Int(y)) w:\(Int(w)) h:\(Int(h))"
}

/// Diff two traversals: elements match by id (the app still holds the same element), then by role and
/// position (within 5pt, nearest wins) or, when both lack a position, by equal text: apps that rebuild their
/// elements on every change give them new ids. A text or state change is `modified`, and so is a move of more
/// than 5pt (only an id match can find one): the caller's coordinates for that element are stale.
func diffTraversals(before: ResponseData, after: ResponseData) -> TraversalChanges {
    let tolerance = 5.0
    func cellKey(_ role: String, _ x: Double, _ y: Double) -> String {
        "\(role)|\(gridCell(x, size: tolerance))|\(gridCell(y, size: tolerance))"
    }
    // Candidates per role+cell (positioned) or role+text (no position at all), as ascending indices
    var positioned: [String: [Int]] = [:]
    var positionless: [String: [Int]] = [:]
    for (i, a) in after.elements.enumerated() {
        if let x = a.x, let y = a.y {
            positioned[cellKey(a.role, x, y), default: []].append(i)
        } else if a.x == nil, a.y == nil, let text = a.text {
            positionless["\(a.role)|\(text)", default: []].append(i)
        }
    }
    var matched = Set<Int>()
    var changes = TraversalChanges()
    func pair(_ b: ElementData, with match: Int) {
        matched.insert(match)
        let a = after.elements[match]
        // State counts only for an element that has a place: items of closed menus are enabled and disabled
        // by the hundred as focus moves
        if b.text != a.text || (b.state != a.state && a.x != nil) || movedBeyond(tolerance, b, a) {
            changes.modified.append(ElementChange(before: b, after: a))
        } else if b.state != a.state {
            changes.unlistedStateChanges += 1
        }
    }

    var byId: [String: Int] = [:]
    for (i, a) in after.elements.enumerated() { if let id = a.id { byId[id] = i } }
    var unmatchedBefore: [ElementData] = []
    for b in before.elements {
        // An element that gained or lost its place (a menu item when its menu opens) appeared or went away
        if let id = b.id, let match = byId[id], (b.x == nil) == (after.elements[match].x == nil) {
            pair(b, with: match)
        } else {
            unmatchedBefore.append(b)
        }
    }

    for b in unmatchedBefore {
        var best: Int?
        if let bx = b.x, let by = b.y {
            var bestDistance = Double.greatestFiniteMagnitude
            for dx in -1...1 {
                for dy in -1...1 {
                    let key = cellKey(b.role, bx + tolerance * Double(dx), by + tolerance * Double(dy))
                    for i in positioned[key] ?? [] where !matched.contains(i) {
                        let a = after.elements[i]
                        let distance = (bx - (a.x ?? 0)) * (bx - (a.x ?? 0)) + (by - (a.y ?? 0)) * (by - (a.y ?? 0))
                        guard distance <= tolerance * tolerance else { continue }
                        if distance < bestDistance || (distance == bestDistance && i < (best ?? Int.max)) {
                            best = i
                            bestDistance = distance
                        }
                    }
                }
            }
        } else if b.x == nil, b.y == nil, let text = b.text {
            best = positionless["\(b.role)|\(text)"]?.first { !matched.contains($0) }
        }
        guard let match = best else {
            changes.removed.append(b)
            continue
        }
        pair(b, with: match)
    }
    changes.added = after.elements.enumerated().filter { !matched.contains($0.offset) }.map(\.element)
    return changes
}

/// Build a ToolResponse from an ActionResult.
/// For actions with diff: returns only the diff (enriched with in_viewport on added elements).
/// For open/refresh: returns the full traversal (enriched with in_viewport).
/// Elements inside one of the app's windows, plus menus: the menu bar and open menus sit outside every window
/// but are clickable. Elements without a frame cannot be placed and are dropped. An app with no windows
/// (the Dock, menu bar extras) gives nothing to judge by, so its dump is returned whole.
func onScreenOnly<T: VisibleElement>(_ elements: [T]) -> [T] {
    guard elements.contains(where: { $0.in_viewport != nil }) else { return elements }
    return elements.filter { $0.in_viewport == true || $0.role.hasPrefix("AXMenu") }
}

/// What a scroll brought on screen: elements visible after it that were not visible before. Matched by role,
/// text and size as a multiset, because a scroll moves every element and a positional diff reports them all.
func newlyVisible(before: [EnrichedElementData], after: [EnrichedElementData]) -> [EnrichedElementData] {
    func key(_ element: EnrichedElementData) -> String? {
        guard element.in_viewport == true, let text = element.text, !text.isEmpty else { return nil }
        return "\(element.role)|\(text)|\(Int(element.width ?? 0))|\(Int(element.height ?? 0))"
    }
    var seen: [String: Int] = [:]
    for element in before { if let key = key(element) { seen[key, default: 0] += 1 } }
    return after.filter { element in
        guard let key = key(element) else { return false }
        if let count = seen[key], count > 0 {
            seen[key] = count - 1
            return false
        }
        return true
    }
}

func buildToolResponse(
    _ result: ActionOutcome, hasDiff: Bool, onlyVisible: Bool = false, scrollDiff: Bool = false
) -> ToolResponse {
    var windowBounds =
        getWindowBoundsFromTraversal(result.traversalAfter)
        ?? getWindowBoundsFromTraversal(result.traversalBefore)
    if windowBounds == nil {
        if let pid = result.traversalPid ?? result.openResult?.pid {
            windowBounds = getWindowBoundsFromAPI(pid: pid)
        }
    }

    // Collect ALL window bounds for multi-window viewport detection.
    // An element is "visible" if it falls within ANY window of the app.
    var allWindowBounds = getAllWindowBoundsFromTraversal(result.traversalAfter)
    if allWindowBounds.isEmpty {
        allWindowBounds = getAllWindowBoundsFromTraversal(result.traversalBefore)
    }
    if allWindowBounds.isEmpty, let pid = result.traversalPid ?? result.openResult?.pid {
        allWindowBounds = getAllWindowBoundsFromAPI(pid: pid)
    }

    // Check for AXSheet (file dialogs, save sheets) — use sheet bounds for viewport
    var sheetDetected = false
    if let sheet = sheetBounds(in: result.traversalAfter ?? result.traversalBefore) {
        windowBounds = sheet
        sheetDetected = true
    }

    var response = ToolResponse()
    response.openResult = result.openResult
    response.traversalPid = result.traversalPid
    response.primaryActionError = result.primaryActionError
    response.traversalError = result.traversalAfterError ?? result.traversalBeforeError
    response.windowBounds = windowBounds
    response.sheetDetected = sheetDetected ? true : nil

    if hasDiff, scrollDiff, let beforeTraversal = result.traversalBefore, let afterTraversal = result.traversalAfter {
        let before = enrichResponseData(beforeTraversal, windowBounds: windowBounds, allWindowBounds: allWindowBounds)
        let after = enrichResponseData(afterTraversal, windowBounds: windowBounds, allWindowBounds: allWindowBounds)
        let added = newlyVisible(before: before.elements, after: after.elements)
            .filter { !isScrollBarNoise($0.role) }
            .map {
                DiffElementData(
                    role: $0.role, text: $0.text, in_viewport: $0.in_viewport, x: $0.x, y: $0.y, width: $0.width,
                    height: $0.height, state: $0.state, id: $0.id)
            }
        response.diff = EnrichedTraversalDiff(added: added, removed: [], modified: [])
    } else if hasDiff, let beforeTraversal = result.traversalBefore, let afterTraversal = result.traversalAfter {
        let rawDiff = diffTraversals(before: beforeTraversal, after: afterTraversal)
        if rawDiff.unlistedStateChanges > 0 { response.unlistedStateChanges = rawDiff.unlistedStateChanges }
        let afterText = TextIndex(afterTraversal)
        let beforeText = TextIndex(beforeTraversal)

        // Filter noise, strip coordinates, add in_viewport, resolve text
        let filteredAdded = rawDiff.added
            .filter { !isScrollBarNoise($0.role) }
            .map { element -> DiffElementData in
                let inViewport: Bool?
                if let x = element.x, let y = element.y, !allWindowBounds.isEmpty {
                    inViewport = isPointInAnyWindow(CGPoint(x: x, y: y), windows: allWindowBounds)
                } else {
                    inViewport = nil
                }
                let text = afterText.text(for: element)
                return DiffElementData(
                    role: element.role, text: text, in_viewport: inViewport,
                    x: element.x, y: element.y, width: element.width, height: element.height, state: element.state,
                    id: element.id)
            }
            .filter { !isStructuralNoise($0.role, text: $0.text) }

        let filteredRemoved = rawDiff.removed
            .filter { !isScrollBarNoise($0.role) }
            .map { element -> DiffElementData in
                let text = beforeText.text(for: element)
                return DiffElementData(
                    role: element.role, text: text, in_viewport: nil,
                    x: element.x, y: element.y, width: element.width, height: element.height, state: element.state,
                    id: element.id)
            }
            .filter { !isStructuralNoise($0.role, text: $0.text) }

        // Filter modified: skip scroll-bar noise, drop coordinate-only changes
        var filteredModified: [DiffModifiedElement] = []
        for mod in rawDiff.modified {
            if isScrollBarNoise(mod.before.role) || isScrollBarNoise(mod.after.role) { continue }

            var diffChanges: [DiffAttributeChange] = []
            if mod.before.text != mod.after.text {
                diffChanges.append(
                    DiffAttributeChange(
                        attributeName: "text", addedText: nil, removedText: nil,
                        oldValue: mod.before.text, newValue: mod.after.text))
            }
            if mod.before.state != mod.after.state {
                diffChanges.append(
                    DiffAttributeChange(
                        attributeName: "state", addedText: nil, removedText: nil,
                        oldValue: mod.before.state.joined(separator: " "),
                        newValue: mod.after.state.joined(separator: " ")))
            }
            if movedBeyond(5, mod.before, mod.after) {
                diffChanges.append(
                    DiffAttributeChange(
                        attributeName: "frame", addedText: nil, removedText: nil,
                        oldValue: frameText(mod.before), newValue: frameText(mod.after)))
            }

            let beforeVP: Bool?
            if let x = mod.before.x, let y = mod.before.y, !allWindowBounds.isEmpty {
                beforeVP = isPointInAnyWindow(CGPoint(x: x, y: y), windows: allWindowBounds)
            } else {
                beforeVP = nil
            }

            let afterVP: Bool?
            if let x = mod.after.x, let y = mod.after.y, !allWindowBounds.isEmpty {
                afterVP = isPointInAnyWindow(CGPoint(x: x, y: y), windows: allWindowBounds)
            } else {
                afterVP = nil
            }

            let beforeElementText = beforeText.text(for: mod.before)
            let afterElementText = afterText.text(for: mod.after)

            filteredModified.append(
                DiffModifiedElement(
                    before: DiffElementData(role: mod.before.role, text: beforeElementText, in_viewport: beforeVP),
                    after: DiffElementData(
                        role: mod.after.role, text: afterElementText, in_viewport: afterVP, id: mod.after.id),
                    changes: diffChanges
                ))
        }

        // Content inserted above shifts a whole page: hundreds of `frame` lines would bury the real change.
        // The ids still name those elements; coordinates come from a fresh read.
        let moves = filteredModified.filter { $0.changes.allSatisfy { $0.attributeName == "frame" } }
        if moves.count > maxListedMoves {
            filteredModified.removeAll { $0.changes.allSatisfy { $0.attributeName == "frame" } }
            response.movedCount = moves.count
        }

        response.diff = EnrichedTraversalDiff(
            added: onlyVisible ? onScreenOnly(filteredAdded) : filteredAdded,
            removed: filteredRemoved,
            modified: filteredModified
        )
    } else if let after = result.traversalAfter {
        // Full traversal for open/refresh
        var enriched = enrichResponseData(after, windowBounds: windowBounds, allWindowBounds: allWindowBounds)
        if onlyVisible { enriched.elements = onScreenOnly(enriched.elements) }
        response.traversal = enriched
    }

    return response
}

/// Options for the chained type/press steps of a composed call: no traversal, but the caller's delay applies.
func composedStepOptions(from options: ActionOptions) -> ActionOptions {
    var step = ActionOptions(showAnimation: false)
    step.pidForTraversal = options.pidForTraversal
    step.delayAfterAction = options.delayAfterAction
    return step
}

/// Options for the final traversal of a composed call; it must see the same elements as the before-state.
func composedFinalOptions(from options: ActionOptions) -> ActionOptions {
    var final = ActionOptions(
        traverseAfter: true, onlyVisibleElements: options.onlyVisibleElements, showAnimation: false)
    final.pidForTraversal = options.pidForTraversal
    return final
}

/// The traversal taken to find an `element` is a valid before-state only if nothing scrolled. A scroll that
/// failed returns the raw point unchanged, so a point outside every window also counts as "may have scrolled".
func searchTraversalStillValid(rawPoint: CGPoint, adjustedPoint: CGPoint, windows: [CGRect]) -> Bool {
    adjustedPoint == rawPoint && isPointInAnyWindow(rawPoint, windows: windows)
}

/// Combine composed-mode results: before-state from the primary action, after-state from the
/// final traversal, and the first error from the primary or any chained action.
func mergeComposedResults(primary: ActionOutcome, additional: [ActionOutcome], final: ActionOutcome)
    -> ActionOutcome
{
    var combined = primary
    combined.traversalAfter = final.traversalAfter
    combined.traversalAfterError = final.traversalAfterError
    combined.primaryActionError = primary.primaryActionError ?? additional.lazy.compactMap(\.primaryActionError).first
    return combined
}

/// Elements whose text contains `search` (case-insensitive), with a frame and an optional role prefix,
/// ordered on-screen first, then exact text matches.
func rankElementMatches(_ elements: [EnrichedElementData], search: String, role: String?) -> [EnrichedElementData] {
    let searchLower = search.lowercased()
    let roleLower = role?.lowercased()
    let matches = elements.filter { elem in
        guard let text = elem.text, !text.isEmpty,
            elem.x != nil, elem.y != nil,
            let w = elem.width, let h = elem.height,
            w > 0, h > 0
        else { return false }
        return text.lowercased().contains(searchLower)
            && (roleLower == nil || elem.role.lowercased().hasPrefix(roleLower!))
    }
    func score(_ e: EnrichedElementData) -> Int {
        // on-screen outranks exact text: a hidden exact match must not beat a visible partial one
        (e.in_viewport == true ? 2 : 0) + (e.text?.lowercased() == searchLower ? 1 : 0)
    }
    // enumerated() keeps traversal order among equal scores (sort isn't guaranteed stable)
    return matches.enumerated()
        .sorted { (score($0.element), -$0.offset) > (score($1.element), -$1.offset) }
        .map(\.element)
}

// --- Compact Summary Builder (file-based MCP responses) ---

/// Build a concise text summary for the MCP response instead of returning the full JSON.
/// The full JSON is written to a file; this summary contains just the key info + file path.
func buildCompactSummary(
    toolName: String, params: CallTool.Parameters, toolResponse: ToolResponse, filepath: String?, fileSize: Int,
    screenshotPath: String? = nil, writeError: String? = nil, fileText: String = "", waitNote: String? = nil,
    screenshotNote: String? = nil
) -> String {
    var lines: [String] = []

    // Status line
    let waitTimedOut = waitNote?.hasPrefix("timed out") == true
    let status =
        (toolResponse.primaryActionError != nil || toolResponse.traversalError != nil || writeError != nil
            || waitTimedOut)
        ? "error" : "success"
    lines.append("status: \(status)")

    // PID and app
    if let pid = toolResponse.traversalPid {
        lines.append("pid: \(pid)")
    }
    if let appName = toolResponse.traversal?.app_name ?? toolResponse.openResult?.appName {
        lines.append("app: \(appName)")
    }
    if toolResponse.sheetDetected == true {
        lines.append("dialog: AXSheet detected (viewport scoped to sheet bounds)")
    }

    // File path + metadata
    var inline: [String] = []
    if let filepath = filepath {
        lines.append("file: \(filepath)")
        let elementCount: Int
        if let traversal = toolResponse.traversal {
            elementCount = traversal.elements.count
        } else {
            let added = toolResponse.diff?.added.count ?? 0
            let removed = toolResponse.diff?.removed.count ?? 0
            let modified = toolResponse.diff?.modified.count ?? 0
            elementCount = added + removed + modified
        }
        if toolResponse.menuListing == nil { lines.append("elements: \(elementCount)") }
        if toolResponse.traversal?.stats.truncated == true {
            lines.append("truncated: the dump is incomplete (traversal hit its element or time cap)")
        }
        inline = inlineContent(fileText)
        lines.append(contentsOf: inline)
    }
    if let writeError = writeError { lines.append("file_error: \(writeError)") }
    if let screenshot = screenshotPath ?? screenshotNote {
        lines.append("screenshot: \(screenshot)")
    }

    // Errors if any
    if let err = toolResponse.primaryActionError {
        lines.append("error: \(err)")
    }
    if let err = toolResponse.traversalError {
        lines.append("traversal_error: \(err)")
    }
    if let waitNote { lines.append("wait: \(waitNote)") }

    // Tool-specific summary line
    let summaryLine: String
    switch toolName {
    case "handsfree_open_application_and_traverse":
        let identifier = params.arguments?["identifier"]?.stringValue ?? "unknown"
        if let traversal = toolResponse.traversal {
            let total = traversal.elements.count
            let visible = traversal.elements.filter { $0.in_viewport == true }.count
            summaryLine =
                "Opened \(identifier) (PID:\(toolResponse.traversalPid ?? 0)). \(total) elements, \(visible) visible."
        } else {
            summaryLine = "Opened \(identifier) (PID:\(toolResponse.traversalPid ?? 0))."
        }

    case "handsfree_click_and_traverse":
        let isDoubleClick = params.arguments?["doubleClick"]?.boolValue ?? false
        let isRightClick = params.arguments?["rightClick"]?.boolValue ?? false
        let clickType = isDoubleClick ? "Double-clicked" : isRightClick ? "Right-clicked" : "Clicked"
        let diffSummary = buildDiffSummary(toolResponse.diff)
        if let ref = params.arguments?["ref"]?.stringValue, !ref.isEmpty {
            let target = toolResponse.actionTarget.map { " \($0)" } ?? ""
            summaryLine = "\(clickType) #\(normalizeRef(ref))\(target). \(diffSummary)"
        } else if let elemSearch = params.arguments?["element"]?.stringValue {
            let roleFilter = params.arguments?["role"]?.stringValue
            let roleDesc = roleFilter != nil ? " [\(roleFilter!)]" : ""
            summaryLine = "\(clickType) element '\(elemSearch)'\(roleDesc). \(diffSummary)"
        } else {
            let (x, y) = optionalPoint(from: params.arguments)
            summaryLine = "\(clickType) at (\(x),\(y)). \(diffSummary)"
        }

    case "handsfree_type_and_traverse":
        let text = params.arguments?["text"]?.stringValue ?? ""
        let truncatedText = truncate(text, maxLen: 40)
        let diffSummary = buildDiffSummary(toolResponse.diff)
        summaryLine = "Typed '\(truncatedText)'. \(diffSummary)"

    case "handsfree_press_key_and_traverse":
        let keyName = params.arguments?["keyName"]?.stringValue ?? "unknown"
        let mods = params.arguments?["modifierFlags"]?.arrayValue?.compactMap { $0.stringValue }.joined(separator: "+")
        let keyDesc = (mods != nil && !mods!.isEmpty) ? "\(mods!)+\(keyName)" : keyName
        let diffSummary = buildDiffSummary(toolResponse.diff)
        summaryLine = "Pressed \(keyDesc). \(diffSummary)"

    case "handsfree_scroll_and_traverse":
        let (x, y) = optionalPoint(from: params.arguments)
        let deltaY = ((try? getOptionalInt(from: params.arguments, key: "deltaY")) ?? nil) ?? 0
        // "Nothing new" is not "end of content": elements without text or already inside the window do not count
        let outcome: String
        switch toolResponse.diff?.added.count {
        case nil: outcome = "No diff."
        case 0: outcome = "Nothing new on screen."
        case let revealed?: outcome = "\(revealed) now on screen."
        }
        summaryLine = "Scrolled deltaY=\(deltaY) at (\(x),\(y)). \(outcome)"

    case "handsfree_hover_and_traverse":
        let (x, y) = optionalPoint(from: params.arguments)
        summaryLine = "Hovered at (\(x),\(y)). \(buildDiffSummary(toolResponse.diff))"

    case "handsfree_drag_and_traverse":
        func coordinate(_ key: String) -> Int {
            Int(((try? getOptionalDouble(from: params.arguments, key: key)) ?? nil) ?? 0)
        }
        summaryLine =
            "Dragged (\(coordinate("fromX")),\(coordinate("fromY"))) -> (\(coordinate("toX")),\(coordinate("toY"))). \(buildDiffSummary(toolResponse.diff))"

    case "handsfree_refresh_traversal":
        if let traversal = toolResponse.traversal {
            let total = traversal.elements.count
            let visible = traversal.elements.filter { $0.in_viewport == true }.count
            summaryLine =
                "Refreshed PID \(toolResponse.traversalPid ?? 0) (\(traversal.app_name)). \(total) elements, \(visible) visible."
        } else {
            summaryLine = "Refreshed PID \(toolResponse.traversalPid ?? 0)."
        }

    case "handsfree_set_value_and_traverse":
        let (x, y) = optionalPoint(from: params.arguments)
        let value = params.arguments?["value"]?.stringValue ?? ""
        let truncatedValue = truncate(value, maxLen: 40)
        let diffSummary = buildDiffSummary(toolResponse.diff)
        } else if method == "pid-event", unchanged, toolResponse.movedCount == nil,
            toolResponse.unlistedStateChanges == nil
        {
            lines.append(
                "note: No change after typing in the background. If the text did not arrive, repeat with activate: true."
            )
        summaryLine =
            "AX set value '\(truncatedValue)' \(refTarget(params.arguments) ?? "at (\(x),\(y))"). \(diffSummary)"

    case "handsfree_press_ax_and_traverse":
        let (x, y) = optionalPoint(from: params.arguments)
        let diffSummary = buildDiffSummary(toolResponse.diff)
        let target = (params.arguments?["ref"]?.stringValue).map { "#\(normalizeRef($0))" } ?? "element at (\(x),\(y))"
        summaryLine = "AX pressed \(target). \(diffSummary)"

    case "handsfree_window_and_traverse":
        summaryLine = "\(toolResponse.windowSummary ?? "Window action done.") \(buildDiffSummary(toolResponse.diff))"

    case "handsfree_menu_and_traverse":
        let path = toolResponse.menuPath ?? []
        if let listing = toolResponse.menuListing {
            let count = listing.isEmpty ? 0 : listing.split(separator: "\n").count
            summaryLine =
                path.isEmpty ? "Menu bar (\(count) items)" : "Menu: \(path.joined(separator: " > ")) (\(count) items)"
        } else {
            summaryLine = "Menu: \(path.joined(separator: " > ")). \(buildDiffSummary(toolResponse.diff))"
        }

    case "handsfree_set_selected_and_traverse":
        let (x, y) = optionalPoint(from: params.arguments)
        let sel = params.arguments?["selected"]?.boolValue ?? true
        let diffSummary = buildDiffSummary(toolResponse.diff)
        summaryLine = "AX set selected=\(sel) \(refTarget(params.arguments) ?? "at (\(x),\(y))"). \(diffSummary)"

    default:
        summaryLine = "Tool \(toolName) completed."
    }

    lines.append("summary: \(summaryLine)")
    if toolResponse.method == nil, let note = toolResponse.actionNote { lines.append("note: \(note)") }
    if let method = toolResponse.method {
        lines.append("method: \(method)")
        let diff = toolResponse.diff
        let unchanged = diff.map { $0.added.isEmpty && $0.removed.isEmpty && $0.modified.isEmpty } ?? true
        if let note = toolResponse.actionNote {
            lines.append("note: \(note)")
        } else if method == "ax-press", unchanged, toolResponse.movedCount == nil,
            toolResponse.unlistedStateChanges == nil
        {
            lines.append("note: No change after AXPress. If the click had no effect, repeat with synthetic: true.")
        }
    }

    // Append notable text changes from diff (up to 3, truncated)
    if let diff = toolResponse.diff {
        // Ranked: what is on screen first (activating an app alone renames a dozen items of closed menus), and
        // within that text before state (a focus that moved must not push a changed text out of the three lines)
        var ranked: [(rank: Int, line: String)] = []
        for mod in diff.modified {
            // A move ("frame") is in the dump with its new coordinates; the summary lists what changed meaning
            for change in mod.changes where change.attributeName != "frame" {
                let oldVal = truncate(change.oldValue ?? change.removedText ?? "", maxLen: 60)
                let newVal = truncate(change.newValue ?? change.addedText ?? "", maxLen: 60)
                guard !oldVal.isEmpty || !newVal.isEmpty else { continue }
                let isState = change.attributeName == "state"
                ranked.append(
                    (
                        (mod.after.in_viewport == true ? 0 : 2) + (isState ? 1 : 0),
                        "  \(isState ? "state: " : "")'\(oldVal)' -> '\(newVal)'"
                    ))
            }
        }
        let textChanges = (0...3).flatMap { rank in ranked.filter { $0.rank == rank }.map(\.line) }

        if !textChanges.isEmpty {
            lines.append("text_changes:")
            lines.append(contentsOf: textChanges.prefix(3))
        }
    }

    if let moved = toolResponse.movedCount {
        lines.append("moved: \(moved) more elements (not listed): their refs still work, coordinates need a new read")
    }

    // Inline visible interactive elements (skipped when the whole file is already inline)
    if inline.isEmpty, let traversal = toolResponse.traversal {
        // Full traversal (open/refresh): show all visible interactive elements
        let visLines = buildVisibleElementsSection(elements: traversal.elements, label: "visible_elements")
        lines.append(contentsOf: visLines)
    } else if inline.isEmpty, let diff = toolResponse.diff, !diff.added.isEmpty {
        // Diff (click/type/press/scroll): show newly added visible elements
        let visLines = buildVisibleElementsSection(
            elements: diff.added, label: "visible_elements", interactiveCap: 20, textCap: 10)
        lines.append(contentsOf: visLines)
    }

    // Cross-app handoff: a different app became frontmost after the action
    if let switchPid = toolResponse.appSwitchPid {
        let switchName = toolResponse.appSwitchAppName ?? "Unknown"
        lines.append("app_switch: \(switchName) (PID: \(switchPid)) is now frontmost")
        if let switchTraversal = toolResponse.appSwitchTraversal {
            let total = switchTraversal.elements.count
            let visible = switchTraversal.elements.filter { $0.in_viewport == true }.count
            lines.append("app_switch_elements: \(total) total, \(visible) visible")
            let visLines = buildVisibleElementsSection(
                elements: switchTraversal.elements, label: "app_switch_visible_elements")
            lines.append(contentsOf: visLines)
        }
    }

    return lines.joined(separator: "\n")
}

/// The dump itself, indented under "content:", when it has at most `maxLines` lines and `maxBytes` bytes; otherwise empty.
func inlineContent(_ fileText: String, maxLines: Int = 20, maxBytes: Int = 2000) -> [String] {
    guard !fileText.isEmpty, fileText.utf8.count <= maxBytes else { return [] }
    let fileLines = fileText.split(separator: "\n", omittingEmptySubsequences: false)
    guard fileLines.count <= maxLines else { return [] }
    return ["content:"] + fileLines.map { "  \($0)" }
}

/// Build a short diff summary string like "3 added, 2 removed, 1 modified."
func buildDiffSummary(_ diff: EnrichedTraversalDiff?) -> String {
    guard let diff = diff else { return "No diff." }
    var parts: [String] = []
    if !diff.added.isEmpty { parts.append("\(diff.added.count) added") }
    if !diff.removed.isEmpty { parts.append("\(diff.removed.count) removed") }
    if !diff.modified.isEmpty { parts.append("\(diff.modified.count) modified") }
    return parts.isEmpty ? "No changes." : parts.joined(separator: ", ") + "."
}

/// Truncate a string to maxLen characters
func truncate(_ s: String, maxLen: Int) -> String {
    // The dump is one element per line: a raw newline would separate the text from its coordinates
    let flat = s.components(separatedBy: .newlines).joined(separator: "\\n")
    return flat.count > maxLen ? String(flat.prefix(maxLen)) + "..." : flat
}

// snake_case names are the JSON wire format.
// swift-format-ignore: AlwaysUseLowerCamelCase
// swiftlint:disable identifier_name
/// Protocol for element types that can be displayed in visible elements section
protocol VisibleElement {
    var role: String { get }
    var text: String? { get }
    var in_viewport: Bool? { get }
    var x: Double? { get }
    var y: Double? { get }
    var width: Double? { get }
    var height: Double? { get }
    var state: [String] { get }
    var id: String? { get }
}
// swiftlint:enable identifier_name
extension EnrichedElementData: VisibleElement {}
extension DiffElementData: VisibleElement {}

/// Interactive role prefixes worth showing inline in the compact summary
private let interactiveRolePrefixes: [String] = [
    "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXCheckBox",
    "AXRadioButton", "AXPopUpButton", "AXComboBox", "AXSlider",
    "AXMenuItem", "AXMenuButton", "AXTab",
]

/// Check if a role string matches any interactive prefix
private func isInteractiveRole(_ role: String) -> Bool {
    interactiveRolePrefixes.contains { role.hasPrefix($0) }
}

/// Check if a role string is static text
private func isStaticTextRole(_ role: String) -> Bool {
    role.hasPrefix("AXStaticText")
}

/// Build a visible_elements section from a list of elements
func buildVisibleElementsSection<T: VisibleElement>(
    elements: [T], label: String, interactiveCap: Int = 30, textCap: Int = 10
) -> [String] {
    var interactive: [String] = []
    var staticText: [String] = []

    for el in elements {
        guard el.in_viewport == true else { continue }
        guard let text = el.text, !text.isEmpty else { continue }

        let truncatedText = truncate(text, maxLen: 50)
        let pos: String
        if let x = el.x, let y = el.y, let w = el.width, let h = el.height {
            pos = " (\(Int(x)),\(Int(y)) \(Int(w))×\(Int(h)))"
        } else {
            pos = ""
        }
        let line = (["  [\(el.role)] \"\(truncatedText)\"\(pos)"] + el.state + refToken(el.id))
            .joined(separator: " ")

        if isInteractiveRole(el.role) {
            if interactive.count < interactiveCap {
                interactive.append(line)
            }
        } else if isStaticTextRole(el.role) {
            if staticText.count < textCap {
                staticText.append(line)
            }
        }
    }

    if interactive.isEmpty && staticText.isEmpty { return [] }

    var result = ["\(label):"]
    result.append(contentsOf: interactive)
    result.append(contentsOf: staticText)
    return result
}

// --- Flat Text Response File Builder ---

/// Format a single element as a grep-friendly text line
func formatElementLine(_ el: VisibleElement, prefix: String = " ") -> String {
    var parts: [String] = []
    parts.append("[\(el.role)]")
    if let text = el.text, !text.isEmpty {
        parts.append("\"\(truncate(text, maxLen: 80))\"")
    }
    if let x = el.x, let y = el.y {
        parts.append("x:\(Int(x)) y:\(Int(y))")
    }
    if let w = el.width, let h = el.height {
        parts.append("w:\(Int(w)) h:\(Int(h))")
    }
    if el.in_viewport == true {
        parts.append("visible")
    }
    parts.append(contentsOf: el.state)
    parts.append(contentsOf: refToken(el.id))
    return "\(prefix)\(parts.joined(separator: " "))"
}

/// ["#e42"], the form a dump line ends with; nothing without an id.
func refToken(_ id: String?) -> [String] {
    id.map { ["#\($0)"] } ?? []
}

/// Build a flat text representation of a ToolResponse for writing to .txt files
func buildFlatTextResponse(_ toolResponse: ToolResponse) -> String {
    var lines: [String] = []

    if let traversal = toolResponse.traversal {
        // Full traversal
        lines.append(
            "# \(traversal.app_name) — \(traversal.elements.count) elements (\(traversal.processing_time_seconds)s)")
        if toolResponse.sheetDetected == true {
            lines.append("# dialog: AXSheet detected")
        }
        lines.append("")
        for el in traversal.elements {
            lines.append(formatElementLine(el))
        }
    }

    if let diff = toolResponse.diff {
        lines.append(
            "# diff: +\(diff.added.count) added, -\(diff.removed.count) removed, ~\(diff.modified.count) modified")
        if let moved = toolResponse.movedCount {
            lines.append(
                "# \(moved) more elements moved (not listed): their refs still work, coordinates need a new read")
        }
        if toolResponse.sheetDetected == true {
            lines.append("# dialog: AXSheet detected")
        }
        lines.append("")
        for el in diff.added {
            lines.append(formatElementLine(el, prefix: "+ "))
        }
        for el in diff.removed {
            lines.append(formatElementLine(el, prefix: "- "))
        }
        for mod in diff.modified {
            var changeParts: [String] = []
            for change in mod.changes {
                let old = truncate(change.oldValue ?? change.removedText ?? "", maxLen: 80)
                let new = truncate(change.newValue ?? change.addedText ?? "", maxLen: 80)
                changeParts.append("\(change.attributeName): '\(old)' -> '\(new)'")
            }
            lines.append(
                (["~ [\(mod.after.role)] \"\(truncate(mod.after.text ?? "", maxLen: 80))\""] + refToken(mod.after.id))
                    .joined(separator: " ") + " | \(changeParts.joined(separator: ", "))"
            )
        }
    }

    // Cross-app handoff
    if let switchTraversal = toolResponse.appSwitchTraversal {
        lines.append("")
        lines.append(
            "# app_switch: \(toolResponse.appSwitchAppName ?? "Unknown") (PID: \(toolResponse.appSwitchPid ?? 0))")
        for el in switchTraversal.elements {
            lines.append(formatElementLine(el))
        }
    }

    // Errors
    if let err = toolResponse.primaryActionError {
        lines.append("# error: \(err)")
    }
    if let err = toolResponse.traversalError {
        lines.append("# traversal_error: \(err)")
    }

    return lines.joined(separator: "\n")
}

// --- Response Output Directory ---

/// Per-user temp dir (/var/folders/..., not shared /tmp) so other local users can't read screen contents.
let responseOutputDir = resolveOutputDir(environment: ProcessInfo.processInfo.environment)

/// `HANDSFREE_OUTPUT_DIR` (with `~` expanded) when set and non-empty, otherwise the per-user temp dir.
/// `prepareOutputDirectory` still enforces owner-only permissions on whatever this returns.
func resolveOutputDir(environment: [String: String]) -> String {
    if let custom = environment["HANDSFREE_OUTPUT_DIR"], !custom.isEmpty {
        // fileURLWithPath resolves a relative path against the working directory, so reported file paths are absolute
        return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath).standardizedFileURL.path
    }
    return (NSTemporaryDirectory() as NSString).appendingPathComponent("handsfree-mac")
}

/// Create the output dir as owner-only (0700). Refuses a file, a symlink, or a dir owned by someone else.
func prepareOutputDirectory(_ path: String) throws {
    let fm = FileManager.default
    // Creation may lose a race to another process; the checks below run on whatever ends up there
    try? fm.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let attrs = try fm.attributesOfItem(atPath: path)  // lstat: does not follow symlinks
    guard attrs[.type] as? FileAttributeType == .typeDirectory else {
        throw MCPError.internalError("Output path \(path) is not a directory")
    }
    guard (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
        throw MCPError.internalError("Output directory \(path) is not owned by the current user")
    }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
}

/// True for names produced by the response writer: digits, underscore, tool name, `.txt` or `.png`.
func isResponseFileName(_ name: String) -> Bool {
    name.range(of: #"^\d+_.+\.(txt|png)$"#, options: .regularExpression) != nil
}

/// Delete response .txt/.png files older than `age` seconds.
func pruneResponseFiles(in dir: String, olderThan age: TimeInterval, now: Date = Date()) {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
    let cutoff = now.addingTimeInterval(-age)
    // Only files this server wrote ("<epoch ms>_<tool>.txt|png"): HANDSFREE_OUTPUT_DIR may be a folder with user files
    for name in names where isResponseFileName(name) {
        let path = (dir as NSString).appendingPathComponent(name)
        if let modified = try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date, modified < cutoff {
            try? fm.removeItem(atPath: path)
        }
    }
}

// --- Direct AX Element Interaction ---

// --- Auto-Scroll via Scroll Wheel Events ---

/// Walk the AX tree to find an element whose frame contains the given point.
/// Returns the deepest (smallest) match. Always recurses into children since
/// scroll area content may extend beyond the parent's visible frame.
func findAXElementAtPoint(root: AXUIElement, point: CGPoint, maxDepth: Int = 25) -> AXUIElement? {
    guard maxDepth > 0 else { return nil }

    var posRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    let hasFrame =
        AXUIElementCopyAttributeValue(root, "AXPosition" as CFString, &posRef) == .success
        && AXUIElementCopyAttributeValue(root, "AXSize" as CFString, &sizeRef) == .success
    var containsPoint = false
    if hasFrame {
        var pos = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz)
        containsPoint = CGRect(origin: pos, size: sz).contains(point)
    }

    var childrenRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(root, "AXChildren" as CFString, &childrenRef) == .success,
        let children = childrenRef as? [AXUIElement]
    {
        for child in children {
            if let found = findAXElementAtPoint(root: child, point: point, maxDepth: maxDepth - 1) {
                return found
            }
        }
    }
    return containsPoint ? root : nil
}

/// Get the text (AXValue or AXTitle) of an AX element.
/// If the element itself has no text, search its children (e.g. AXRow -> AXCell -> AXStaticText).
func getAXElementText(_ element: AXUIElement, searchChildren: Bool = true) -> String? {
    var valueRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, "AXValue" as CFString, &valueRef) == .success,
        let str = valueRef as? String, !str.isEmpty
    {
        return str
    }
    if AXUIElementCopyAttributeValue(element, "AXTitle" as CFString, &valueRef) == .success,
        let str = valueRef as? String, !str.isEmpty
    {
        return str
    }
    // For container elements (AXRow, AXCell), check children for text
    if searchChildren {
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXChildren" as CFString, &childrenRef) == .success,
            let children = childrenRef as? [AXUIElement]
        {
            for child in children {
                if let childText = getAXElementText(child, searchChildren: true) {
                    return childText
                }
            }
        }
    }
    return nil
}

/// Get the frame (position + size) of an AX element as a CGRect.
func getAXElementFrame(_ element: AXUIElement) -> CGRect? {
    var posRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, "AXPosition" as CFString, &posRef) == .success,
        AXUIElementCopyAttributeValue(element, "AXSize" as CFString, &sizeRef) == .success
    else { return nil }
    var pos = CGPoint.zero
    var sz = CGSize.zero
    AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
    AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz)
    return CGRect(origin: pos, size: sz)
}

/// Search the AX tree for an element with matching text, returning its center if within viewport.
/// Uses a 40px inset margin to ensure the element is well within the visible area, not at the edge.
func findElementByText(root: AXUIElement, text: String, viewport: CGRect, maxDepth: Int = 25) -> CGPoint? {
    guard maxDepth > 0 else { return nil }
    let safeViewport = viewport.insetBy(dx: 0, dy: 15)

    if let elementText = getAXElementText(root), elementText == text {
        if let frame = getAXElementFrame(root) {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if safeViewport.contains(center) {
                return center
            }
        }
    }

    var childrenRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(root, "AXChildren" as CFString, &childrenRef) == .success,
        let children = childrenRef as? [AXUIElement]
    {
        for child in children {
            if let found = findElementByText(root: child, text: text, viewport: viewport, maxDepth: maxDepth - 1) {
                return found
            }
        }
    }
    return nil
}

/// If the target point is outside the window viewport:
/// 1. Find the element at that point in the AX tree to get its text
/// 2. Scroll incrementally, targeting the element's x coordinate
/// 3. After each scroll step, search the AX tree for the element by text
/// 4. When found within viewport, return its actual position
///
/// If the element at the target has no text (common for far off-screen items),
/// scroll toward the target and keep probing until an element with text appears.
///
/// Returns nil when the point is still off-screen after scrolling: clicking there would hit nothing or another app.
/// Role of the app's element under `point`, nil when nothing of the app is there: outside its windows the app
/// hit-tests to the bare AXMenuBar (or itself).
func hittableRole(appElement: AXUIElement, point: CGPoint) -> String? {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &hit) == .success, let hit
    else { return nil }
    var roleRef: CFTypeRef?
    AXUIElementCopyAttributeValue(hit, kAXRoleAttribute as CFString, &roleRef)
    guard let role = roleRef as? String, role != "AXMenuBar", role != "AXApplication" else { return nil }
    return role
}

/// Wheel lines for one auto-scroll step: as much of the remaining distance as fits in half a viewport (so the
/// target is never jumped over), at least one line. A line is about 40 px (measured in Safari).
func scrollStepLines(distance: CGFloat, viewportHeight: CGFloat, lineHeight: CGFloat = 40) -> Int32 {
    Int32(max(1, min(distance, viewportHeight / 2) / lineHeight))
}

/// True when the element the app hit-tests at the target's center is the target itself or a part of it
/// (a label inside a button), and not something drawn over it. "Part of it" is by ancestry, never by geometry:
/// a toolbar icon can sit wholly inside the rectangle of the content scrolled under it.
func hitIsTarget(hitText: String?, insideTarget: Bool, targetText: String) -> Bool {
    hitText == targetText || insideTarget
}

/// False when the app reports something else at `center`: content scrolled up first enters the window under
/// the app's toolbar, where a click would land on the toolbar. True when the hit-test itself fails.
func isUncovered(appElement: AXUIElement, center: CGPoint, targetText: String, target: AXUIElement?) -> Bool {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(appElement, Float(center.x), Float(center.y), &hit) == .success, let hit
    else { return true }
    let inside = target.map { target in
        nearestAccepting(hit, maxLevels: 5, parent: axParent, accepts: { CFEqual($0, target) }) != nil
    }
    let hitText = getAXElementText(hit)
    let uncovered = hitIsTarget(hitText: hitText, insideTarget: inside ?? false, targetText: targetText)
    if !uncovered { fputs("log: isUncovered: \(hitText ?? "an unnamed element") covers \(center)\n", stderr) }
    return uncovered
}

func isOnADisplay(_ point: CGPoint, displays: [CGRect]) -> Bool {
    displays.contains { $0.contains(point) }
}

func activeDisplayBounds() -> [CGRect] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
    return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
}

func scrollIntoViewIfNeeded(pid: pid_t, point: CGPoint) async -> CGPoint? {
    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appElement, 5.0)

    guard let (windowElement, windowBounds) = getWindowContainingPoint(appElement: appElement, point: point) else {
        // An app without windows (a menu bar extra) is clicked where asked, but only at a point that exists
        let displays = activeDisplayBounds()
        let reachable = displays.isEmpty || isOnADisplay(point, displays: displays)
        fputs(
            "log: scrollIntoViewIfNeeded: could not get window bounds, "
                + (reachable ? "using original point\n" : "and \(point) is off every display\n"), stderr)
        return reachable ? point : nil
    }

    if windowBounds.contains(point) {
        // Already in viewport — the caller already centered the point from (x + w/2, y + h/2).
        // Do NOT try to refine via findAXElementAtPoint: the AX tree has overlapping full-width
        // group elements (e.g. message rows spanning the entire window) that would shadow sidebar
        // items and send clicks to the wrong location.
        fputs("log: scrollIntoViewIfNeeded: in viewport, using caller-centered point \(point)\n", stderr)
        return point
    }

    // Menu bar items, open menus and popovers sit outside every window but are already clickable: scrolling
    // for them would only move the document.
    if let role = hittableRole(appElement: appElement, point: point) {
        fputs(
            "log: scrollIntoViewIfNeeded: \(role) is hittable at \(point) outside the window, not scrolling\n", stderr)
        return point
    }

    // Try to find the element and its text
    let targetElement = findAXElementAtPoint(root: windowElement, point: point)
    let targetText = targetElement != nil ? getAXElementText(targetElement!) : nil

    let scrollingUp: Bool = point.y > windowBounds.maxY  // need to reveal content below
    let distance: CGFloat =
        scrollingUp
        ? point.y - windowBounds.maxY
        : windowBounds.minY - point.y
    let maxSteps = 30
    var scrolledLines: CGFloat = 0
    // Only content coming down from above passes under a toolbar. Capped (a toolbar is a few lines tall) so an
    // app that hit-tests oddly is still clicked, as before.
    var coveredSteps = 0
    func mayBeCovered() -> Bool { !scrollingUp && coveredSteps < 6 }
    /// Wheel delta for the next step, from the distance still to cover. The held element's frame follows the
    /// scroll, so it gives the live distance (and the direction, should a step overshoot); without it, the
    /// initial distance minus what was already scrolled.
    func nextStep() -> Int32 {
        var below = scrollingUp
        var remaining = distance - scrolledLines * 40
        if let element = targetElement, targetText == nil || getAXElementText(element) == targetText,
            let frame = getAXElementFrame(element)
        {
            if frame.midY > windowBounds.maxY {
                (below, remaining) = (true, frame.midY - windowBounds.maxY)
            } else if frame.midY < windowBounds.minY {
                (below, remaining) = (false, windowBounds.minY - frame.midY)
            } else {
                remaining = 0
            }
        }
        let lines = scrollStepLines(distance: max(remaining, 0), viewportHeight: windowBounds.height)
        scrolledLines += CGFloat(lines)
        return below ? -lines : lines  // negative reveals what is below
    }

    if let targetText = targetText {
        // CASE 1: We have the element's text - scroll and search by text
        fputs(
            "log: scrollIntoViewIfNeeded: target text=\"\(targetText)\", distance=\(distance)px\n",
            stderr)

        for step in 1...maxSteps {
            guard
                let scrollEvent = CGEvent(
                    scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: nextStep(), wheel2: 0,
                    wheel3: 0)
            else { return nil }
            scrollEvent.location = CGPoint(x: point.x, y: windowBounds.midY)
            scrollEvent.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 100_000_000)

            // Cheap check first: the element we already hold (2 AX calls instead of a full tree walk)
            // Re-check text: lists that reuse rows may show a different item in the same element
            let heldFrame = targetElement.flatMap { el in
                getAXElementText(el) == targetText ? getAXElementFrame(el) : nil
            }
            if let frame = heldFrame,
                windowBounds.insetBy(dx: 0, dy: 15).contains(CGPoint(x: frame.midX, y: frame.midY))
            {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if !mayBeCovered()
                    || isUncovered(
                        appElement: appElement, center: center, targetText: targetText, target: targetElement)
                {
                    fputs(
                        "log: scrollIntoViewIfNeeded: \"\(targetText)\" in view at \(frame) after \(step) steps\n",
                        stderr)
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    return center
                }
                coveredSteps += 1
            }

            // Full tree search every 5th step (the app may have recreated the element),
            // or every step when the held element is gone or shows other text
            if heldFrame == nil || step % 5 == 0,
                let foundCenter = findElementByText(root: windowElement, text: targetText, viewport: windowBounds),
                heldFrame == nil || !mayBeCovered()
                    || isUncovered(
                        appElement: appElement, center: foundCenter, targetText: targetText, target: targetElement)
            {
                fputs(
                    "log: scrollIntoViewIfNeeded: found \"\(targetText)\" at \(foundCenter) after \(step) steps\n",
                    stderr)
                try? await Task.sleep(nanoseconds: 100_000_000)
                return foundCenter
            }
        }
        fputs(
            "warning: scrollIntoViewIfNeeded: could not scroll \"\(targetText)\" into view after \(maxSteps) steps\n",
            stderr)
        if let el = targetElement, let frame = getAXElementFrame(el) {
            fputs("log: scrollIntoViewIfNeeded: final element frame=\(frame)\n", stderr)
        }
        return nil
    } else {
        // CASE 2: No text at target coordinates (common for far off-screen sidebar items).
        // Strategy: scroll proportionally to the distance, then probe near the viewport
        // edge where new content appears. As we scroll, check the bottom/top edge for
        // newly revealed elements.
        let distance =
            point.y > windowBounds.maxY
            ? point.y - windowBounds.maxY
            : windowBounds.minY - point.y
        fputs(
            "log: scrollIntoViewIfNeeded: no text at \(point), distance=\(distance)px, scrolling and probing edge\n",
            stderr)

        // Probe position: near the edge where new content scrolls in
        let probeY =
            point.y > windowBounds.maxY
            ? windowBounds.maxY - 60  // probe near bottom edge
            : windowBounds.minY + 60  // probe near top edge
        let probePoint = CGPoint(x: point.x, y: probeY)

        var lastText: String?

        for step in 1...maxSteps {
            guard
                let scrollEvent = CGEvent(
                    scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: nextStep(), wheel2: 0,
                    wheel3: 0)
            else { return nil }
            scrollEvent.location = CGPoint(x: point.x, y: windowBounds.midY)
            scrollEvent.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 150_000_000)

            // Probe near the viewport edge for newly revealed elements
            if let element = findAXElementAtPoint(root: windowElement, point: probePoint),
                let text = getAXElementText(element)
            {
                if text != lastText {
                    fputs("log: scrollIntoViewIfNeeded: edge element after \(step) steps: \"\(text)\"\n", stderr)
                    lastText = text
                }
            }

            // Also check: has the target point come into range? (for shorter distances)
            if let element = findAXElementAtPoint(root: windowElement, point: point),
                let text = getAXElementText(element)
            {
                fputs("log: scrollIntoViewIfNeeded: target appeared after \(step) steps: \"\(text)\"\n", stderr)
                // Switch to text-based tracking
                if let foundCenter = findElementByText(root: windowElement, text: text, viewport: windowBounds) {
                    fputs("log: scrollIntoViewIfNeeded: \"\(text)\" in viewport at \(foundCenter)\n", stderr)
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    return foundCenter
                }
                // Nudge a few more steps
                for step2 in 1...8 {
                    guard
                        let se = CGEvent(
                            scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                            wheel1: scrollingUp ? -2 : 2, wheel2: 0, wheel3: 0)
                    else { return nil }
                    se.location = CGPoint(x: point.x, y: windowBounds.midY)
                    se.post(tap: .cghidEventTap)

    handsfree_type_and_traverse with `text` alone (up to 200 characters, one line, no pressKey) types into the app's focused field without bringing the app to the front; the `method:` line says pid-event. A minimized window takes no text: if nothing changed, repeat with activate: true.
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    if let fc = findElementByText(root: windowElement, text: text, viewport: windowBounds) {
                        fputs("log: scrollIntoViewIfNeeded: \"\(text)\" at \(fc) after \(step+step2) steps\n", stderr)
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        return fc
                    }
                }
                // Fall back to where the element is now, but never to a point still outside the window
                if let frame = getAXElementFrame(element),
                    windowBounds.contains(CGPoint(x: frame.midX, y: frame.midY))
                {
                    return CGPoint(x: frame.midX, y: frame.midY)
                }
                return nil
            }
        }
        fputs("warning: scrollIntoViewIfNeeded: no element appeared after \(maxSteps) scroll steps\n", stderr)
        return nil
    }
}

/// Client-neutral guidance sent to every MCP client in the initialize response.
let serverInstructions = """
    Each call returns a short text summary:
    - file: full accessibility dump (.txt), one element per line: [Role] "text" x:N y:N w:W h:H visible [state] #id. State tokens appear only when not default: disabled, focused, selected, checked, unchecked, mixed, expanded, value:N. Diff lines start with + added, - removed, ~ modified. Search it (e.g. grep) instead of opening it whole.
    - content: the file inline, when it is short. Then there is no need to open the file.
    - visible_elements: on-screen elements with coordinates.
    - screenshot: PNG of the target window. Captured on open_application, on errors, or when you pass includeScreenshot: true. View it only when the summary is ambiguous or an action seemed to have no effect.

    Chain actions to save calls: click_and_traverse takes `text` and `pressKey` (click, type and press in one call); type_and_traverse takes `pressKey`.

    A container lists at most 200 children and a dump at most 2000 elements: scroll to reach the rest.

    Pass waitFor to any tool to wait for content that loads after the action instead of guessing a delay.

    Targets: prefer `ref`, the id at the end of a dump line (#e42 → ref: "e42"), in click, press_ax, set_value and set_selected. It names the element itself, wherever it has moved, and lasts while the element keeps appearing in reads; a stale ref is an error that asks for a new read. Otherwise use `element` to match by text, or pass x, y, w, h from the dump unchanged (the tool clicks the center). Never derive coordinates from the screenshot: its pixels are not screen coordinates.

    Menus: handsfree_menu_and_traverse presses a menu bar item by `path`, e.g. ["File", "Export As", "PDF…"], without opening the menu on screen. A path that stops at a menu or submenu (or [] for the menu bar) lists its items with shortcuts instead. Titles are the app's own, in its language; a wrong one is an error that lists the available ones. An app in the background disables its document commands and may show stale titles: pressing such an item activates the app for that call, then gives the focus back.

    Windows: handsfree_window_and_traverse acts on one window with `action`: raise, move (x, y), resize (width, height), minimize, restore or close. Target it with `ref` (any element of the window) or `title`; without either, the app's main window. Only raise brings the app to the front. The summary gives the position or size the app actually applied.

    Clipboard: handsfree_clipboard reads the clipboard's text (action: "read") or replaces it (action: "write", text). Read it only when the task needs what the user copied. Content its source marked as confidential, as password managers do, is not read. A write discards what the user had copied.

    A click by `ref` or `element` goes through the accessibility API when the element takes AXPress, without taking the user's focus; the summary's `method:` line says ax-press or synthetic-click. If ax-press changed nothing, repeat with synthetic: true.
    """

/// False for a menu listing, the one result that is not a read of the app's tree.
func toolResponseIsTree(_ menuResult: MenuResult?) -> Bool {
    if case .listed = menuResult { return false }
    return true
}

/// Screenshots cost tokens to view and a subprocess to take, so they are opt-in except where they help most.
func shouldCaptureScreenshot(toolName: String, requested: Bool?, isError: Bool) -> Bool {
    requested ?? (isError || toolName == "handsfree_open_application_and_traverse")
}

// Async helper function to set up and start the server
func setupAndStartServer() async throws -> Server {
    fputs("log: setupAndStartServer: entering function.\n", stderr)

    fputs("log: setupAndStartServer: defined \(allTools.count) tools: \(allTools.map { $0.name })\n", stderr)

    let server = Server(
        name: "SwiftMacOSServerDirect",
        version: "1.3.1",  // x-release-please-version
        instructions: serverInstructions,
        capabilities: .init(
            tools: .init(listChanged: true)
        )
    )
    fputs("log: setupAndStartServer: server instance created (\(server.name)) version \(server.version).\n", stderr)

    // --- ListTools Handler ---
    await server.withMethodHandler(ListTools.self) { _ in
        fputs("log: handler(ListTools): received request.\n", stderr)
        let result = ListTools.Result(tools: allTools)
        fputs(
            "log: handler(ListTools): responding with \(result.tools.count) tools: \(result.tools.map { $0.name })\n",
            stderr)
        return result
    }
    fputs("log: setupAndStartServer: registered ListTools handler.\n", stderr)

    // --- UPDATED CallTool Handler (Direct SDK Call) ---
    await server.withMethodHandler(CallTool.self) { params in
        fputs("log: handler(CallTool): received request for tool: \(params.name).\n", stderr)
        fputs("log: handler(CallTool): argument keys: \(params.arguments?.keys.sorted() ?? [])\n", stderr)

        // Read-only and touches no app: no input guard, no focus change, no dump file
        if params.name == listAppsTool.name {
            let list = await MainActor.run { formatAppList(collectApps()) }
            return .init(content: [.text(text: list, annotations: nil, _meta: nil)], isError: false)
        }

        // Touches no app either, and its text must reach nothing but the caller: no log, no dump file
        if params.name == clipboardTool.name {
            let result = await runClipboard(arguments: params.arguments)
            return .init(content: [.text(text: result.text, annotations: nil, _meta: nil)], isError: result.isError)
        }

        // Declared outside `do` so they're accessible in `catch InputGuardCancelled`
        var savedFrontmostApp: NSRunningApplication?
        var savedCursorPos: CGPoint?
        var guardEngaged = false
        var pressedWithModifiers = false
        var pasteRestore: PasteRestore?  // the user's clipboard, when the text was pasted
        let callStart = Date()
        func restoreInput() {
            if guardEngaged {
                InputGuard.shared.disengage()
                guardEngaged = false
            }
            if let pos = savedCursorPos,
                let event = CGEvent(
                    mouseEventSource: nil, mouseType: .mouseMoved,
                    mouseCursorPosition: pos, mouseButton: .left)
            {
                event.post(tap: .cghidEventTap)
            }
            if let app = savedFrontmostApp, !app.isTerminated {
                app.activate(options: [])
            }
            savedCursorPos = nil
            savedFrontmostApp = nil
            if let restore = pasteRestore {
                pasteRestore = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + pasteRestoreDelay) { restorePasteboard(restore) }
            }
            // Last: the cursor-restore event above is built from the current state and would hold them again
            if pressedWithModifiers {
                releaseModifiers()
                pressedWithModifiers = false
            }
        }
        defer { restoreInput() }

        do {
            // --- Determine Action and Options from MCP Params ---
            var primaryAction: PrimaryAction
            var clickPoint: CGPoint?
            var clickDouble = false
            var clickRight = false
            var lastClickPoint: CGPoint?  // Track click location for screenshot annotation
            // MCP tools should return the tree by default, no visual highlighting
            var options = ActionOptions(traverseAfter: true, showAnimation: false)

            // PID is required for click, type, press, refresh
            // Optional only for open (where SDK finds it)
            let pidOptionalInt = try getOptionalInt(from: params.arguments, key: "pid")

            // Convert Int? to pid_t?
            let pidForOptions: pid_t?
            if let unwrappedPid = pidOptionalInt {
                guard let convertedPid = pid_t(exactly: unwrappedPid) else {
                    fputs(
                        "error: handler(CallTool): PID value \(unwrappedPid) is out of range for pid_t (Int32).\n",
                        stderr)
                    throw MCPError.invalidParams("PID value \(unwrappedPid) is out of range.")
                }
            var pidText: String?  // text posted straight to the app's process, which stays in the background
                pidForOptions = convertedPid
            } else {
                pidForOptions = nil
            }
            options.pidForTraversal = pidForOptions

            options.onlyVisibleElements =
                try getOptionalBool(from: params.arguments, key: "onlyVisibleElements") ?? options.onlyVisibleElements
            options.delayAfterAction =
                try getOptionalDouble(from: params.arguments, key: "delayAfterAction") ?? options.delayAfterAction

            options = options.validated()
            fputs("log: handler(CallTool): constructed ActionOptions: \(options)\n", stderr)

            // nil = default policy (see shouldCaptureScreenshot); parsed before any action so a bad value fails the call
            let includeScreenshot = try getOptionalBool(from: params.arguments, key: "includeScreenshot")
            let waitFor = params.arguments?["waitFor"]?.stringValue
            let waitTimeout = clampedWaitTimeout(try getOptionalDouble(from: params.arguments, key: "waitTimeout"))

            // Track whether this tool returns a diff (click/type/press) or full traversal (open/refresh)
            var hasDiff = false

            // Extra actions to perform after the primary action (type, press) before the final traversal
            var additionalActions: [InputAction] = []

            // Traversal taken to find a clicked `element`; reused as the diff's before-state
            var searchTraversal: ResponseData?

            // Set by the tools that act through the accessibility API alone
            var axRequest: AXRequest?
            var menuPath: [String]?
            var menuResult: MenuResult?
            var menuActivates = false  // the item is disabled until the app is in front
            var windowRequest: WindowRequest?
            var windowOutcome: WindowOutcome?

            // A click on a named element: whether AXPress already did it, and what the summary says about it
            var axPressed = false
            var frontBeforePress: NSRunningApplication?
            var clickMethod: String?
            var clickTarget: String?
            var clickNote: String?

            // A drag is posted by the server itself (the SDK has none), after the app is activated
            var dragRequest: (from: CGPoint, to: CGPoint, duration: Double)?

            switch params.name {
            case openAppTool.name:
                let identifier = try getRequiredString(from: params.arguments, key: "identifier")
                primaryAction = .open(
                    identifier: resolveAppIdentifier(
                        identifier, running: runningAppNames(), searchDirs: extraAppSearchDirs,
                        exists: { FileManager.default.fileExists(atPath: $0) }))

            case clickTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for click tool")
                }

                let requireUnique = try getOptionalBool(from: params.arguments, key: "requireUniqueMatch") ?? false
                let isDoubleClick = try getOptionalBool(from: params.arguments, key: "doubleClick") ?? false
                let isRightClick = try getOptionalBool(from: params.arguments, key: "rightClick") ?? false
                let elementSearch = params.arguments?["element"]?.stringValue
                let roleFilter = params.arguments?["role"]?.stringValue

                let refArgument = (params.arguments?["ref"]?.stringValue).flatMap {
                    $0.isEmpty ? nil : normalizeRef($0)
                }
                let forceSynthetic = try getOptionalBool(from: params.arguments, key: "synthetic") ?? false
                // The element to click, when the call names one: by ref, or the one the text search finds
                var targetId = refArgument
                var rawPoint: CGPoint?
                if refArgument != nil {
                    if requireUnique { throw MCPError.invalidParams("requireUniqueMatch requires element search") }
                } else if let elementSearch = elementSearch {
                    // --- Search mode: find element by text match ---
                    fputs(
                        "log: click_and_traverse: searching for element '\(elementSearch)' (role: \(roleFilter ?? "any"))\n",
                        stderr)
                    let traversal: ResponseData = try await Task { @MainActor in
                        return try traverseApp(
                            pid: reqPid, onlyVisibleElements: options.onlyVisibleElements)
                    }.value
                    searchTraversal = traversal
                    let windowBounds = getWindowBoundsFromTraversal(traversal) ?? getWindowBoundsFromAPI(pid: reqPid)
                    let allBounds = getAllWindowBoundsFromTraversal(traversal)
                    let enriched = enrichResponseData(traversal, windowBounds: windowBounds, allWindowBounds: allBounds)

                    let matches = rankElementMatches(enriched.elements, search: elementSearch, role: roleFilter)

                    if requireUnique && matches.count > 1 {
                        let candidates = matches.map { match in
                            "\(match.text ?? "") [\(match.role)] x:\(match.x!) y:\(match.y!) w:\(match.width!) h:\(match.height!) visible:\(match.in_viewport == true)"
                        }.joined(separator: "\n")
                        throw MCPError.invalidParams("Ambiguous element: \(matches.count) candidates:\n\(candidates)")
                    }
                    guard let match = matches.first else {
                        let roleHint = roleFilter != nil ? " with role '\(roleFilter!)'" : ""
                        throw MCPError.invalidParams(
                            "No visible element matching '\(elementSearch)'\(roleHint) found in app (PID \(reqPid)). Use the traversal file to find available elements."
                        )
                    }
                    let matchX = match.x!
                    let matchY = match.y!
                    let matchW = match.width!
                    let matchH = match.height!
                    let center = CGPoint(x: matchX + matchW / 2, y: matchY + matchH / 2)
                    rawPoint = center
                    targetId = match.id
                    let matchCount = matches.count
                    fputs(
                        "log: click_and_traverse: found \(matchCount) match(es) for '\(elementSearch)'. Clicking '\(match.text ?? "")' [\(match.role)] at center (\(center.x),\(center.y))\n",
                        stderr)
                } else {
                    // --- Coordinate mode ---
                    if requireUnique { throw MCPError.invalidParams("requireUniqueMatch requires element search") }
                    guard let x = try getOptionalDouble(from: params.arguments, key: "x"),
                        let y = try getOptionalDouble(from: params.arguments, key: "y")
                    else {
                        throw MCPError.invalidParams(
                            "Either 'ref', 'element' or both 'x' and 'y' must be provided for click tool")
                    }
                    let point = try hitPoint(from: params.arguments)
                    rawPoint = point
                    fputs("log: click_and_traverse: (\(x),\(y)) → click point \(point)\n", stderr)
                }

                // Optional chained actions: type text and/or press a key after the click. Parsed before anything
                // is pressed: an argument error after the press would invite a retry that presses twice
                if let textToType = params.arguments?["text"]?.stringValue, !textToType.isEmpty {
                    let paste = try getOptionalBool(from: params.arguments, key: "paste")
                    let input = await textInputAction(textToType, requested: paste)
                    additionalActions.append(input.action)
                    if let restore = input.restore {
                        pasteRestore = restore
                        pressedWithModifiers = true
                    }
                }
                if let keyName = params.arguments?["pressKey"]?.stringValue, !keyName.isEmpty {
                    let keyFlags = try parseFlags(from: params.arguments?["pressKeyModifiers"])
                    pressedWithModifiers = pressedWithModifiers || !keyFlags.isEmpty
                    additionalActions.append(.press(keyName: await resolveKeyName(keyName), flags: keyFlags))
                }

                if let targetId {
                    let allowPress = !isDoubleClick && !isRightClick && !forceSynthetic
                    let before = searchTraversal
                    let onlyVisible = options.onlyVisibleElements
                    frontBeforePress = NSWorkspace.shared.frontmostApplication
                    let plan: ClickPlan
                    do {
                        plan = try await Task { @MainActor in
                            try pressOrLocate(
                                pid: reqPid, id: targetId, allowPress: allowPress, before: before,
                                onlyVisible: onlyVisible)
                        }.value
                    } catch let error as RefError {
                        throw MCPError.invalidParams(error.localizedDescription)
                    }
                    clickTarget = plan.target
                    if plan.pressed {
                        axPressed = true
                        clickMethod = "ax-press"
                        clickNote = plan.note
                        searchTraversal = plan.before
                        let settle = clampedSeconds(options.delayAfterAction, default: 0.2, in: 0...10)
                        try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
                    } else {
                        clickMethod = "synthetic-click"
                        rawPoint = plan.point ?? rawPoint
                    }
                }

                if axPressed {
                    primaryAction = .traverseOnly
                } else {
                    guard let rawPoint else {
                        throw MCPError.invalidParams(RefError.noPosition(ref: targetId ?? "").localizedDescription)
                    }
                    clickPoint = rawPoint
                    clickDouble = isDoubleClick
                    clickRight = isRightClick
                    primaryAction = .input(action: .click(point: rawPoint))
                }
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case typeTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for type tool")
                }
                let text = try getRequiredString(from: params.arguments, key: "text")
                let paste = try getOptionalBool(from: params.arguments, key: "paste")
                let activate = try getOptionalBool(from: params.arguments, key: "activate") ?? false
                if typesByPid(
                    text: text, paste: paste, pressKey: params.arguments?["pressKey"]?.stringValue, activate: activate)
                {
                    pidText = text
                    clickMethod = "pid-event"
                    primaryAction = .traverseOnly
                } else {
                    let input = await textInputAction(text, requested: paste)
                    primaryAction = .input(action: input.action)
                    if let restore = input.restore {
                        pasteRestore = restore
                        pressedWithModifiers = true
                    }
                }
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

                // Optional chained press after typing
                if let keyName = params.arguments?["pressKey"]?.stringValue, !keyName.isEmpty {
                    let keyFlags = try parseFlags(from: params.arguments?["pressKeyModifiers"])
                    pressedWithModifiers = pressedWithModifiers || !keyFlags.isEmpty
                    additionalActions.append(.press(keyName: await resolveKeyName(keyName), flags: keyFlags))
                }

            case pressKeyTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for press key tool")
                }
                let keyName = try getRequiredString(from: params.arguments, key: "keyName")
                let flags = try parseFlags(from: params.arguments?["modifierFlags"])
                pressedWithModifiers = !flags.isEmpty
                fputs("log: handler(CallTool): parsed modifierFlags: \(flags)\n", stderr)
                primaryAction = .input(action: .press(keyName: await resolveKeyName(keyName), flags: flags))
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case scrollTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for scroll tool")
                }
                let x = try getRequiredDouble(from: params.arguments, key: "x")
                let y = try getRequiredDouble(from: params.arguments, key: "y")
                let deltaY = try getRequiredInt(from: params.arguments, key: "deltaY")
                let deltaX = try getOptionalInt(from: params.arguments, key: "deltaX") ?? 0
                guard let dy = Int32(exactly: deltaY), let dx = Int32(exactly: deltaX), dy != .min, dx != .min else {
                    throw MCPError.invalidParams("Scroll delta out of Int32 range")
                }
                let scrollPoint = CGPoint(x: x, y: y)
                // A popover or open menu can reach past every window and still be scrollable
                if let message = scrollPointError(scrollPoint, windows: getAllWindowBoundsFromAPI(pid: reqPid)),
                    hittableRole(appElement: AXUIElementCreateApplication(reqPid), point: scrollPoint) == nil
                {
                    throw MCPError.invalidParams(message)
                }
                // CGEvent wheels are positive = up/left, the opposite of this tool's contract
                primaryAction = .input(
                    action: .scroll(point: scrollPoint, deltaY: -dy, deltaX: -dx))
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case setValueTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for set value tool")
                }
                let value = try getRequiredString(from: params.arguments, key: "value")
                axRequest = try makeAXRequest(from: params.arguments, pid: reqPid, operation: .setValue(value))
                lastClickPoint = axRequest?.point
                primaryAction = .traverseOnly
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case pressAXTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for AX press tool")
                }
                axRequest = try makeAXRequest(from: params.arguments, pid: reqPid, operation: .press)
                lastClickPoint = axRequest?.point
                primaryAction = .traverseOnly
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case setSelectedTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for set selected tool")
                }
                let selected = try getOptionalBool(from: params.arguments, key: "selected") ?? true
                axRequest = try makeAXRequest(from: params.arguments, pid: reqPid, operation: .setSelected(selected))
                lastClickPoint = axRequest?.point
                primaryAction = .traverseOnly
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case hoverTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for hover tool")
                }
                let point = try hitPoint(from: params.arguments)
                lastClickPoint = point
                // The cursor goes back only after the traversal, so the dump still shows what the hover revealed
                primaryAction = .input(action: .move(to: point))
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case dragTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for drag tool")
                }
                let from = CGPoint(
                    x: try getRequiredDouble(from: params.arguments, key: "fromX"),
                    y: try getRequiredDouble(from: params.arguments, key: "fromY"))
                let to = CGPoint(
                    x: try getRequiredDouble(from: params.arguments, key: "toX"),
                    y: try getRequiredDouble(from: params.arguments, key: "toY"))
                let duration = clampedSeconds(
                    try getOptionalDouble(from: params.arguments, key: "duration"), default: 0.5, in: 0.1...5)
                dragRequest = (from, to, duration)
                lastClickPoint = to
                primaryAction = .traverseOnly
                options.pidForTraversal = reqPid
                hasDiff = true

            case windowTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for window tool")
                }
                windowRequest = try parseWindowRequest(from: params.arguments, pid: reqPid)
                primaryAction = .traverseOnly
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case menuTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for menu tool")
                }
                let path = try parseMenuPath(params.arguments?["path"])
                menuPath = path
                menuActivates = await Task { @MainActor in menuNeedsActivation(pid: reqPid, path: path) }.value
                primaryAction = .traverseOnly
                options.pidForTraversal = reqPid
                options.traverseBefore = true
                hasDiff = true

            case refreshTool.name:
                guard let reqPid = pidForOptions else {
                    throw MCPError.invalidParams("Missing required 'pid' for refresh tool")
                }
                primaryAction = .traverseOnly
                options.pidForTraversal = reqPid

            default:
                fputs(
                    "error: handler(CallTool): received request for unknown or unsupported tool: \(params.name)\n",
                    stderr)
                throw MCPError.methodNotFound(params.name)
            }

            // --- Determine if this tool is disruptive (takes over input/focus) ---
            // An accessibility-only action posts no input: like a read, it leaves the user's focus alone
            let isDisruptive = takesOverInput(
                isRefresh: params.name == refreshTool.name,
                accessibilityOnly: axRequest != nil || windowRequest != nil || (menuPath != nil && !menuActivates)
                    || pidText != nil,
                pressed: axPressed,
                chained: !additionalActions.isEmpty)

            // --- Save focus and cursor, and engage the input guard, before disruptive actions ---
            // A refresh only reads the tree, which activates nothing, so it has nothing to put back.
            if isDisruptive {
                // Before the press, when there was one: a press can itself bring the target app forward
                savedFrontmostApp = frontBeforePress ?? NSWorkspace.shared.frontmostApplication
                let nsPos = NSEvent.mouseLocation
                if let primaryScreen = NSScreen.screens.first {
                    savedCursorPos = CGPoint(x: nsPos.x, y: primaryScreen.frame.height - nsPos.y)
                    fputs(
                        "log: handler(CallTool): saved cursor \(savedCursorPos!)\n",
                        stderr)
                }

                // Engage input guard — block user input and show overlay
                let toolDesc: String
                switch params.name {
                case openAppTool.name:
                    let id = params.arguments?["identifier"]?.stringValue ?? "app"
                    toolDesc = "Opening \(id)…"
                case clickTool.name:
                    toolDesc = "Clicking in app…"
                case typeTool.name:
                    toolDesc = "Typing in app…"
                case pressKeyTool.name:
                    let key = params.arguments?["keyName"]?.stringValue ?? "key"
                    toolDesc = "Pressing \(key)…"
                case scrollTool.name:
                    toolDesc = "Scrolling in app…"
                case setValueTool.name:
                    toolDesc = "Setting AX value in app…"
                case pressAXTool.name:
                    toolDesc = "AX-pressing element in app…"
                case setSelectedTool.name:
                    toolDesc = "AX-selecting element in app…"
                case menuTool.name:
                    toolDesc = "Choosing a menu item…"
                case dragTool.name:
                    toolDesc = "Dragging in app…"
                case hoverTool.name:
                    toolDesc = "Hovering in app…"
                default:
                    toolDesc = "Automating…"
                }
            if let text = pidText, let pid = pidForOptions {
                let onlyVisible = options.onlyVisibleElements
                searchTraversal = try await Task { @MainActor in
                    try traverseApp(pid: pid, onlyVisibleElements: onlyVisible)
                }.value
                fputs("log: handler(CallTool): sending text to the process (content not logged)\n", stderr)
                await typeText(text, toPid: pid)
                let settle = clampedSeconds(options.delayAfterAction, default: 0.2, in: 0...10)
                try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
            }

                InputGuard.shared.engage(message: "AI: \(toolDesc)")
                guardEngaged = true
            }

            if isDisruptive, params.name != openAppTool.name, let pid = pidForOptions {
                await activateApp(pid: pid)
                try InputGuard.shared.throwIfCancelled()
                if let point = clickPoint {
                    guard let adjusted = await scrollIntoViewIfNeeded(pid: pid, point: point) else {
                        throw MCPError.internalError(
                            "Could not scroll the target at (\(Int(point.x)),\(Int(point.y))) into view, nothing was clicked. Scroll with handsfree_scroll_and_traverse, then click with fresh coordinates."
                        )
                    }
                    // Scrolling changes the tree: the search traversal is no longer the true before-state
                    if !searchTraversalStillValid(
                        rawPoint: point, adjustedPoint: adjusted, windows: getAllWindowBoundsFromAPI(pid: pid))
                    {
                        searchTraversal = nil
                    }
                    try InputGuard.shared.throwIfCancelled()
                    lastClickPoint = adjusted
                    if clickDouble {
                        primaryAction = .input(action: .doubleClick(point: adjusted))
                    } else if clickRight {
                        primaryAction = .input(action: .rightClick(point: adjusted))
                    } else {
                        primaryAction = .input(action: .click(point: adjusted))
                    }
                }
            }

            if let drag = dragRequest, let pid = pidForOptions {
                let onlyVisible = options.onlyVisibleElements
                searchTraversal = try await Task { @MainActor in
                    try traverseApp(pid: pid, onlyVisibleElements: onlyVisible)
                }.value
                try InputGuard.shared.throwIfCancelled()
                try await dragMouse(
                    from: drag.from, to: drag.to, duration: drag.duration,
                    shouldStop: { InputGuard.shared.wasCancelled })
                let settle = clampedSeconds(options.delayAfterAction, default: 0.2, in: 0...10)
                try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
                try InputGuard.shared.throwIfCancelled()
            }

            // Composed mode clears hasDiff, but app-switch detection still applies to every input action
            let isInputAction = hasDiff

            // --- Execute the Action using MacosUseSDK ---
            if searchTraversal != nil { options.traverseBefore = false }
            var actionResult: ActionOutcome
            if let axRequest {
                do {
                    actionResult = try await runAXRequest(axRequest, options: options)
                } catch let error as RefError {
                    throw MCPError.invalidParams(error.localizedDescription)
                }
            } else if let windowRequest {
                do {
                    let result: WindowOutcome
                    (actionResult, result) = try await runWindowRequest(windowRequest, options: options)
                    windowOutcome = result
                } catch let error as WindowError {
                    throw MCPError.invalidParams(error.localizedDescription)
                } catch let error as RefError {
                    throw MCPError.invalidParams(error.localizedDescription)
                }
            } else if let menuPath, let menuPid = options.pidForTraversal {
                do {
                    let result: MenuResult
                    (actionResult, result) = try await runMenuRequest(
                        pid: menuPid, path: menuPath, options: options, justActivated: menuActivates,
                        isCancelled: { guardEngaged && InputGuard.shared.wasCancelled })
                    menuResult = result
                } catch let error as MenuError {
                    throw MCPError.invalidParams(error.localizedDescription)
                } catch let error as TraversalError {
                    throw MCPError.invalidParams(error.localizedDescription)
                }
                if isDisruptive { try InputGuard.shared.throwIfCancelled() }
                // A listing reads no tree: nothing to diff or to wait for
                if case .listed = menuResult { (hasDiff, options.traverseBefore) = (false, false) }
            } else if additionalActions.isEmpty {
                // Normal single-action path
                actionResult = await runStep(
                    primaryAction, options: options, before: options.traverseBefore, after: options.traverseAfter)
                fputs("log: handler(CallTool): performAction task completed.\n", stderr)
                if isDisruptive { try InputGuard.shared.throwIfCancelled() }
            } else {
                // Composed multi-action path: click → type? → press? → final traversal
                fputs(
                    "log: handler(CallTool): composed mode — \(additionalActions.count) additional action(s) after primary.\n",
                    stderr)

                // Step 1: Primary action with before traversal only (no after)
                var primaryResult = await runStep(
                    primaryAction, options: options, before: options.traverseBefore, after: false)
                if let error = primaryResult.primaryActionError {
                    primaryResult.primaryActionError = "primary action: \(error)"
                }
                fputs("log: handler(CallTool): composed — primary action done.\n", stderr)
                if isDisruptive { try InputGuard.shared.throwIfCancelled() }

                // Step 2: Additional actions (type, press) — no traversal, just input
                let minOpts = composedStepOptions(from: options)
                var additionalResults: [ActionOutcome] = []
                for additionalAction in additionalActions {
                    if primaryResult.primaryActionError != nil || additionalResults.last?.primaryActionError != nil {
                        break
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)  // 100ms between actions
                    if isDisruptive { try InputGuard.shared.throwIfCancelled() }
                    additionalResults.append(
                        await runStep(.input(action: additionalAction), options: minOpts, before: false, after: false))
                    if let error = additionalResults[additionalResults.count - 1].primaryActionError {
                        additionalResults[additionalResults.count - 1].primaryActionError =
                            "chained step \(additionalResults.count): \(error)"
                    }
                    fputs("log: handler(CallTool): composed — additional action done.\n", stderr)
                }
                if isDisruptive { try InputGuard.shared.throwIfCancelled() }

                // Step 3: Final traversal to capture the after state
                let finalOpts = composedFinalOptions(from: options)
                let finalResult = await runStep(.traverseOnly, options: finalOpts, before: false, after: true)
                fputs("log: handler(CallTool): composed — final traversal done.\n", stderr)

                // Composed mode keeps the primary before-traversal, so the diff is computed as in single actions
                actionResult = mergeComposedResults(
                    primary: primaryResult, additional: additionalResults, final: finalResult)
            }
            if let before = searchTraversal { actionResult.traversalBefore = before }

            // --- Wait for content that loads after the action (the guard stays engaged meanwhile) ---
            var waitNote: String?
            if let waitFor, !waitFor.isEmpty, actionResult.primaryActionError == nil, toolResponseIsTree(menuResult),
                let waitPid = options.pidForTraversal ?? actionResult.traversalPid ?? actionResult.openResult?.pid
            {
                let onlyVisible = options.onlyVisibleElements
                // Only a call that engaged the guard can be cancelled, and only it has a watchdog to fit in
                let guarded = guardEngaged
                let waitTimeout =
                    guarded
                    ? waitBudget(
                        requested: waitTimeout, elapsed: Date().timeIntervalSince(callStart),
                        watchdog: InputGuard.shared.watchdogTimeout) : waitTimeout
                let waited = await waitForElement(
                    text: waitFor, timeout: waitTimeout, shouldStop: { guarded && InputGuard.shared.wasCancelled }
                ) {
                    try? await Task { @MainActor in
                        try traverseApp(pid: waitPid, onlyVisibleElements: onlyVisible)
                    }.value
                }
                if let last = waited.last { actionResult.traversalAfter = last }
                waitNote =
                    waited.found
                    ? "'\(waitFor)' appeared"
                    : "timed out after \(String(format: "%g", waitTimeout))s waiting for '\(waitFor)'"
            }

            // --- Disengage input guard and check for late cancellation ---
            if isDisruptive {
                // Small delay to give user time to press Esc after the action completes
                // but before we check for cancellation
                try? await Task.sleep(nanoseconds: 200_000_000)  // 200ms grace period
                let wasCancelled = InputGuard.shared.wasCancelled
                InputGuard.shared.disengage()
                guardEngaged = false
                fputs("log: handler(CallTool): InputGuard wasCancelled=\(wasCancelled)\n", stderr)
                if wasCancelled {
                    throw InputGuardCancelled()
                }
            }

            // Capture before restoring focus, otherwise the restored app looks like an app switch
            let frontmostAfterAction = NSWorkspace.shared.frontmostApplication

            restoreInput()

            // --- Build simplified response and serialize to JSON ---
            var toolResponse = buildToolResponse(
                actionResult, hasDiff: hasDiff, onlyVisible: options.onlyVisibleElements,
                scrollDiff: params.name == scrollTool.name)
            toolResponse.method = clickMethod
            toolResponse.actionTarget = clickTarget
            toolResponse.actionNote = clickNote
            if let windowOutcome {
                toolResponse.windowSummary = windowSummary(windowOutcome)
                toolResponse.actionNote = windowOutcome.note
            }
            switch menuResult {
            case .pressed(let note, let titles):
                let activated =
                    menuActivates
                    ? "The item is disabled while the app is in the background, so the app was activated for this call."
                    : nil
                toolResponse.menuPath = titles
                let notes = [activated, note].compactMap { $0 }
                toolResponse.actionNote = notes.isEmpty ? nil : notes.joined(separator: " ")
            case .listed(let entries, let titles):
                (toolResponse.menuPath, toolResponse.menuListing) = (titles, menuListing(entries))
                let isActive = options.pidForTraversal.map {
                    NSRunningApplication(processIdentifier: $0)?.isActive == true
                }
                toolResponse.actionNote = menuListingNote(entries: entries, appIsActive: isActive ?? true)
            case nil: break
            }

            // --- Detect cross-app handoff ---
            // After diff-based actions, check if a different app became frontmost
            // Only a call that activated its app expects it in front; otherwise the user's own app is there
            if isInputAction, isDisruptive, let originalPid = options.pidForTraversal {
                if let newPid = frontmostAfterAction?.processIdentifier, newPid != originalPid {
                    let frontmostName = frontmostAfterAction?.localizedName ?? "Unknown"
                    fputs(
                        "log: handler(CallTool): app switch detected! Original PID \(originalPid) -> new frontmost PID \(newPid) (\(frontmostName))\n",
                        stderr)
                    toolResponse.appSwitchPid = newPid
                    toolResponse.appSwitchAppName = frontmostName

                    // Traverse the new frontmost app
                    do {
                        let newTraversal: ResponseData = try await Task { @MainActor in
                            return try traverseApp(pid: newPid)
                        }.value
                        let newWindowBounds =
                            getWindowBoundsFromTraversal(newTraversal)
                            ?? getWindowBoundsFromAPI(pid: newPid)
                        toolResponse.appSwitchTraversal = enrichResponseData(
                            newTraversal, windowBounds: newWindowBounds)
                        fputs(
                            "log: handler(CallTool): traversed new frontmost app \(frontmostName) (PID \(newPid)): \(newTraversal.elements.count) elements\n",
                            stderr)
                    } catch {
                        fputs(
                            "warning: handler(CallTool): failed to traverse new frontmost app \(frontmostName) (PID \(newPid)): \(error)\n",
                            stderr)
                    }
                }
            }
            let resultTextString = toolResponse.menuListing ?? buildFlatTextResponse(toolResponse)

            // --- Determine if it was an error overall ---
            var isError =
                actionResult.primaryActionError != nil
                || (options.traverseBefore && actionResult.traversalBeforeError != nil)
                || (options.traverseAfter && actionResult.traversalAfterError != nil)
                || waitNote?.hasPrefix("timed out") == true

            if isError {
                fputs(
                    "warning: handler(CallTool): Action resulted in an error state (primary: \(actionResult.primaryActionError ?? "nil"), before: \(actionResult.traversalBeforeError ?? "nil"), after: \(actionResult.traversalAfterError ?? "nil")).\n",
                    stderr)
            }

            // --- Write flat text to file, return compact summary ---
            let outputDir = responseOutputDir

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
            } catch {
                isError = true
                writeError =
                    "Action result: \(actionResult.primaryActionError ?? "completed"); failed to save tree: \(error.localizedDescription)"
            }

            // --- Capture window screenshot ---
            var screenshotPath: String?
            let screenshotFilename = "\(timestamp)_\(safeName).png"
            let screenshotFilepath = "\(outputDir)/\(screenshotFilename)"
            // Use the effective PID (could be app-switched)
            let screenshotPid = toolResponse.appSwitchPid ?? toolResponse.traversalPid ?? options.pidForTraversal
            let wantsScreenshot = shouldCaptureScreenshot(
                toolName: params.name, requested: includeScreenshot, isError: isError)
            // Without the permission macOS hands back an empty image: say so instead (never ask: that opens a dialog)
            let screenshotNote =
                wantsScreenshot
                ? screenRecordingNote(granted: CGPreflightScreenCaptureAccess(), app: hostApp()) : nil
            if wantsScreenshot, screenshotNote == nil, let pid = screenshotPid {
                screenshotPath = captureWindowScreenshot(
                    pid: pid, outputPath: screenshotFilepath, clickPoint: lastClickPoint,
                    traversalWindowBounds: toolResponse.windowBounds)
            }

            let summary = buildCompactSummary(
                toolName: params.name, params: params, toolResponse: toolResponse, filepath: writtenPath,
                fileSize: resultTextString.utf8.count, screenshotPath: screenshotPath, writeError: writeError,
                fileText: resultTextString, waitNote: waitNote, screenshotNote: screenshotNote)
            fputs("log: handler(CallTool): returning compact summary (\(summary.count) chars)\n", stderr)

            return .init(content: [.text(text: summary, annotations: nil, _meta: nil)], isError: isError)

        } catch is InputGuardCancelled {
            // Cleanup is shared by all exit paths through defer.
            return .init(
                content: [
                    .text(text: "Cancelled: user pressed Esc to abort '\(params.name)'.", annotations: nil, _meta: nil)
                ], isError: true)
        } catch let error as MCPError {
            fputs(
                "error: handler(CallTool): MCPError occurred processing MCP params for tool '\(params.name)': \(error)\n",
                stderr)
            return .init(
                content: [
                    .text(
                        text: "Error processing parameters for tool '\(params.name)': \(error.localizedDescription)",
                        annotations: nil, _meta: nil)
                ], isError: true)
        } catch {
            fputs(
                "error: handler(CallTool): Unexpected error occurred setting up call for tool '\(params.name)': \(error)\n",
                stderr)
            return .init(
                content: [
                    .text(
                        text: "Unexpected setup error executing tool '\(params.name)': \(error.localizedDescription)",
                        annotations: nil, _meta: nil)
                ], isError: true)
        }
    }
    fputs("log: setupAndStartServer: registered CallTool handler.\n", stderr)

    // --- Transport and Start ---
    let transport = StdioTransport()
    fputs("log: setupAndStartServer: created StdioTransport.\n", stderr)

    fputs("log: setupAndStartServer: calling server.start()...\n", stderr)
    try await server.start(transport: transport)
    fputs("log: setupAndStartServer: server.start() completed (background task launched).\n", stderr)

    fputs("log: setupAndStartServer: returning server instance.\n", stderr)
    return server
}

// --- @main Entry Point ---
@main
struct MCPServer {
    // Main entry point - Async
    static func main() async {
        fputs("log: main: starting server (async).\n", stderr)

        // Configure logging if needed (optional)
        // LoggingSystem.bootstrap { label in MultiplexLogHandler([...]) }

        let server: Server
        do {
            fputs("log: main: calling setupAndStartServer()...\n", stderr)
            if (try? prepareOutputDirectory(responseOutputDir)) != nil {
                pruneResponseFiles(in: responseOutputDir, olderThan: 86_400)
            }
            server = try await setupAndStartServer()
            fputs("log: main: setupAndStartServer() successful, server instance obtained.\n", stderr)

            fputs("log: main: server started, calling server.waitUntilCompleted()...\n", stderr)
            await server.waitUntilCompleted()  // Waits until the server loop finishes/errors
            fputs("log: main: server.waitUntilCompleted() returned. Server has stopped.\n", stderr)

        } catch {
            fputs("error: main: server setup or run failed: \(error)\n", stderr)
            if let mcpError = error as? MCPError {
                fputs("error: main: MCPError details: \(mcpError.localizedDescription)\n", stderr)
            }
            // Consider more specific exit codes if useful
            exit(1)  // Exit with error code
        }

        fputs("log: main: Server processing finished gracefully. Exiting.\n", stderr)
        exit(0)  // Exit cleanly
    }
}
