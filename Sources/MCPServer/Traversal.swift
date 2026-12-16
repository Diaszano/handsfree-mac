import AppKit
import ApplicationServices

enum TraversalError: Error, LocalizedError {
    case accessibilityDenied(app: String)
    case appNotFound(pid: pid_t)
    case appNotResponding(pid: pid_t)

    var errorDescription: String? {
        switch self {
        case .accessibilityDenied(let app):
            return
                "Accessibility access is denied for \"\(app)\". Grant it in System Settings > Privacy & Security > Accessibility, then restart \(app)."
        case .appNotFound(let pid):
            return "No running application found with PID \(pid)."
        case .appNotResponding(let pid):
            return "The application with PID \(pid) is not answering accessibility requests."
        }
    }
}

/// "AXButton (botão)" when the description says more than the role itself; otherwise the bare role.
func displayRole(role: String, roleDescription: String?) -> String {
    let bare = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
    guard let description = roleDescription, !description.isEmpty, description != bare else { return role }
    return "\(role) (\(description))"
}

/// The non-blank parts joined by a space; nil when nothing is left.
func combinedText(_ parts: [String?]) -> String? {
    let kept = parts.compactMap { $0 }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    return kept.isEmpty ? nil : kept.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
}

private let checkableRoles: Set<String> = ["AXCheckBox", "AXRadioButton", "AXSwitch"]

/// State worth printing, in a fixed order; a default (enabled, not focused, not selected) prints nothing.
/// `value` is the element's AXValue when it is a number.
func stateTokens(role: String, enabled: Bool?, focused: Bool?, selected: Bool?, expanded: Bool?, value: Double?)
    -> [String]
{
    var tokens: [String] = []
    if enabled == false { tokens.append("disabled") }
    if focused == true { tokens.append("focused") }
    if selected == true { tokens.append("selected") }
    if checkableRoles.contains(role) {
        switch value {
        case 0: tokens.append("unchecked")
        case 1: tokens.append("checked")
        case 2: tokens.append("mixed")
        default: break
        }
    }
    // No "collapsed": apps answer AXExpanded = false for almost every element, so it would be on every line
    if expanded == true { tokens.append("expanded") }
    if !checkableRoles.contains(role), let value, value.isFinite {
        // Up to 4 decimals and no exponent: 1234567 must not read as 1.23457e+06
        tokens.append("value:" + String(format: "%.15g", (value * 10000).rounded() / 10000))
    }
    return tokens
}

/// The elements of the last read of each app, by id. An element the app still holds keeps its id from one
/// read to the next; an id is never given to another element while the server runs, so an old id cannot name
/// a different element after its app left the store or its PID was reused.
@MainActor
final class ElementStore {
    static let shared = ElementStore()

    private struct AppElements {
        var ids: [AXUIElement: String] = [:]
    }

    private var nextNumber = 1

    private let maxPids: Int
    private var apps: [pid_t: AppElements] = [:]
    private var recentPids: [pid_t] = []  // oldest first

    init(maxPids: Int = 8) {
        self.maxPids = maxPids
    }

    /// Ids parallel to `elements`.
    func assign(pid: pid_t, elements: [AXUIElement]) -> [String] {
        var app = apps[pid] ?? AppElements()
        var current: [AXUIElement: String] = [:]
        let ids = elements.map { element -> String in
            if let id = current[element] ?? app.ids[element] {
                current[element] = id
                return id
            }
            let id = "e\(nextNumber)"
            nextNumber += 1
            current[element] = id
            return id
        }
        app.ids = current
        apps[pid] = app
        recentPids.removeAll { $0 == pid }
        recentPids.append(pid)
        if recentPids.count > maxPids { apps[recentPids.removeFirst()] = nil }
        return ids
    }

    func element(pid: pid_t, id: String) -> AXUIElement? {
        apps[pid]?.ids.first { $0.value == id }?.key
    }
}

// snake_case names are the dump's historical field names.
// swift-format-ignore: AlwaysUseLowerCamelCase
// swiftlint:disable identifier_name
struct ElementData: Codable, Hashable, Sendable {
    var role: String
    var text: String?
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    /// Key of the element in `ElementStore`, e.g. "e42".
    var id: String?
    /// See `stateTokens`.
    var state: [String] = []
}

struct Statistics: Codable, Sendable {
    var count = 0
    var truncated = false
}

// swift-format-ignore: AlwaysUseLowerCamelCase
struct ResponseData: Codable, Sendable {
    let app_name: String
    var elements: [ElementData]
    var stats: Statistics
    let processing_time_seconds: String
}
// swiftlint:enable identifier_name

private let nonInteractableRoles: Set<String> = [
    "AXGroup", "AXStaticText", "AXUnknown", "AXSeparator", "AXHeading", "AXLayoutArea", "AXHelpTag", "AXGrowArea",
    "AXOutline", "AXScrollArea", "AXSplitGroup", "AXSplitter", "AXToolbar", "AXDisclosureTriangle",
]

/// Read in one round trip per element; the order is the order of `ElementAttributes.init`.
private let batchedAttributes =
    [
        kAXRoleAttribute, kAXRoleDescriptionAttribute, kAXValueAttribute, kAXTitleAttribute,
        kAXDescriptionAttribute, "AXLabel", kAXHelpAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute, kAXExpandedAttribute,
    ] as CFArray

struct ElementAttributes {
    var role = "AXUnknown"
    var roleDescription: String?
    var textParts: [String?] = []
    var position: CGPoint?
    var size: CGSize?
    var state: [String] = []

    init(_ element: AXUIElement) {
        var valuesRef: CFArray?
        let read = AXUIElementCopyMultipleAttributeValues(element, batchedAttributes, [], &valuesRef) == .success
        self.init(values: read ? valuesRef as? [AnyObject] ?? [] : [])
    }

    /// `values` in the order of `batchedAttributes`.
    init(values: [AnyObject]) {
        guard values.count == 13 else { return }
        // A missing attribute comes back as an AXValue holding the error, which none of these casts accept
        func string(_ index: Int) -> String? { values[index] as? String }
        func bool(_ index: Int) -> Bool? { (values[index] as? NSNumber)?.boolValue }
        func geometry<T>(_ index: Int, _ type: AXValueType, _ initial: T) -> T? {
            guard CFGetTypeID(values[index]) == AXValueGetTypeID() else { return nil }
            var result = initial
            // swiftlint:disable:next force_cast
            return AXValueGetValue(values[index] as! AXValue, type, &result) ? result : nil
        }
        role = string(0) ?? "AXUnknown"
        roleDescription = string(1)
        textParts = [string(2), string(3), string(4), string(5), string(6)]
        position = geometry(7, .cgPoint, CGPoint.zero)
        size = geometry(8, .cgSize, CGSize.zero)
        state = stateTokens(
            role: role, enabled: bool(9), focused: bool(10), selected: bool(11), expanded: bool(12),
            value: (values[2] as? NSNumber)?.doubleValue)
    }
}

/// Reads the app's accessibility tree breadth-first (so a dialog's buttons come before the depths of its file
/// list), without activating the app. Capped at 2000 elements, 200 children per container, depth 100 and 5 s;
/// hitting a cap sets `stats.truncated`.
@MainActor
func traverseApp(pid: pid_t, onlyVisibleElements: Bool = false) throws -> ResponseData {
    var response = try readAppTree(pid: pid, onlyVisibleElements: onlyVisibleElements)
    // Electron and Chromium apps keep their tree nearly empty until asked for it: ask once per app, then
    // wait for the tree (measured in Bruno: 12 elements, then 189 between 0.7 and 1.0 s later)
    if PreparedApps.shared.insert(pid), enableManualAccessibility(pid: pid) {
        let deadline = Date().addingTimeInterval(3)
        var counts = [response.elements.count]
        while !treeSettled(counts: counts), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            response = try readAppTree(pid: pid, onlyVisibleElements: onlyVisibleElements)
            counts.append(response.elements.count)
        }
        fputs("log: traverseApp: turned on AXManualAccessibility for PID \(pid), element counts \(counts)\n", stderr)
    }
    return response
}

/// The app macOS asks permissions for: the first regular app up the server's process chain (the terminal,
/// the editor), else the direct parent. A guess: the system keeps its own record of who is responsible.
func hostAppName(ancestors: [(name: String, isRegularApp: Bool)]) -> String {
    (ancestors.first { $0.isRegularApp } ?? ancestors.first)?.name ?? "this process"
}

func hostAppName() -> String {
    var ancestors: [(name: String, isRegularApp: Bool)] = []
    var pid = getppid()
    while pid > 1, ancestors.count < 20 {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { break }
        let app = NSRunningApplication(processIdentifier: pid)
        let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        ancestors.append((app?.localizedName ?? name, app?.activationPolicy == .regular))
        pid = pid_t(info.pbi_ppid)
    }
    return hostAppName(ancestors: ancestors)
}

/// What the summary says in place of a screenshot path when macOS would hand back an empty image.
func screenRecordingNote(granted: Bool, app: String) -> String? {
    granted
        ? nil
        : "unavailable — Screen Recording is not granted to \"\(app)\" (System Settings > Privacy & Security > Screen Recording; restart \"\(app)\" afterwards)"
}

/// True once the tree grew past its first size and two reads in a row agree.
func treeSettled(counts: [Int]) -> Bool {
    guard let first = counts.first, let last = counts.last, counts.count >= 2 else { return false }
    return last > first && counts[counts.count - 2] == last
}

/// The pids already asked for their full tree, oldest forgotten first (asking again is harmless).
final class PreparedApps: @unchecked Sendable {
    static let shared = PreparedApps(maxPids: 8)
    private let maxPids: Int
    private var pids: [pid_t] = []
    private let lock = NSLock()

    init(maxPids: Int) { self.maxPids = maxPids }

    /// True the first time a pid is seen.
    func insert(_ pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !pids.contains(pid) else { return false }
        pids.append(pid)
        if pids.count > maxPids { pids.removeFirst() }
        return true
    }
}

/// Sets AXManualAccessibility on the app. False when the app has no such attribute (every app that is not
/// Chromium-based) or already has it on: then there is nothing to wait for.
@MainActor
func enableManualAccessibility(pid: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5.0)
    let name = "AXManualAccessibility" as CFString
    var settable: DarwinBoolean = false
    guard AXUIElementIsAttributeSettable(app, name, &settable) == .success, settable.boolValue else { return false }
    var current: CFTypeRef?
    if AXUIElementCopyAttributeValue(app, name, &current) == .success, (current as? Bool) == true { return false }
    return AXUIElementSetAttributeValue(app, name, kCFBooleanTrue) == .success
}

@MainActor
private func readAppTree(pid: pid_t, onlyVisibleElements: Bool) throws -> ResponseData {
    let start = Date()
    // AppKit's list of running apps can miss a live app for a moment (seen in the live suite, about 1 run
    // in 4): the process table decides whether the app exists, AppKit only supplies the name
    let runningApp = NSRunningApplication(processIdentifier: pid)
    // pid > 0: kill(0, 0) and kill(-1, 0) address process groups and succeed
    guard runningApp != nil || (pid > 0 && kill(pid, 0) == 0) else { throw TraversalError.appNotFound(pid: pid) }
    guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
        throw TraversalError.accessibilityDenied(app: hostAppName())
    }
    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appElement, 5.0)

    let maxElements = 2000
    let maxChildren: CFIndex = 200
    let maxDepth = 100
    let maxSeconds = 5.0

    var statistics = Statistics()
    var visited = Set<AXUIElement>()
    var seen = Set<ElementData>()  // same role, text and frame: one line in the dump
    var collected: [(data: ElementData, element: AXUIElement)] = []
    var queue: [(element: AXUIElement, depth: Int)] = [(appElement, 0)]
    var readIndex = 0

    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    while readIndex < queue.count {
        if collected.count >= maxElements || visited.count >= maxElements
            || Date().timeIntervalSince(start) >= maxSeconds
        {
            statistics.truncated = true
            break
        }
        let (element, depth) = queue[readIndex]
        readIndex += 1
        guard depth <= maxDepth, visited.insert(element).inserted else { continue }

        let attributes = ElementAttributes(element)
        // Each call to an app that stopped answering waits out the 5 s messaging timeout: do not make another
        if Date().timeIntervalSince(start) >= maxSeconds {
            statistics.truncated = true
            break
        }
        let text = combinedText(attributes.textParts)
        var data = ElementData(role: displayRole(role: attributes.role, roleDescription: attributes.roleDescription))
        data.text = text
        if let position = attributes.position, let size = attributes.size, size.width > 0 || size.height > 0 {
            data.x = Double(position.x)
            data.y = Double(position.y)
            data.width = size.width > 0 ? Double(size.width) : nil
            data.height = size.height > 0 ? Double(size.height) : nil
        }
        let hasFrame = data.x != nil && data.y != nil && data.width != nil && data.height != nil
        let worthListing = !nonInteractableRoles.contains(attributes.role) || text != nil
        if worthListing, !onlyVisibleElements || hasFrame, seen.insert(data).inserted {
            data.state = attributes.state
            collected.append((data, element))
        }

        if depth == 0 {
            // Only the app itself has these; windows go first so every window is reached before any depth
            for window in attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                queue.append((window, depth + 1))
            }
            if let main = attribute(element, kAXMainWindowAttribute), CFGetTypeID(main) == AXUIElementGetTypeID() {
                // swiftlint:disable:next force_cast
                queue.append((main as! AXUIElement, depth + 1))
            }
        }
        // Ranged, so a container with thousands of children cannot stall the read
        var childCount: CFIndex = 0
        var childrenRef: CFArray?
        if AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &childCount) == .success,
            childCount > 0,
            AXUIElementCopyAttributeValues(
                element, kAXChildrenAttribute as CFString, 0, min(maxChildren, childCount), &childrenRef) == .success,
            let children = childrenRef as? [AXUIElement]
        {
            for child in children { queue.append((child, depth + 1)) }
        }
    }

    if collected.isEmpty, statistics.truncated { throw TraversalError.appNotResponding(pid: pid) }

    let sorted = collected.enumerated().sorted { left, right in
        let (a, b) = (left.element.data, right.element.data)
        let (ay, by) = (a.y ?? .greatestFiniteMagnitude, b.y ?? .greatestFiniteMagnitude)
        if ay != by { return ay < by }
        let (ax, bx) = (a.x ?? .greatestFiniteMagnitude, b.x ?? .greatestFiniteMagnitude)
        if ax != bx { return ax < bx }
        return left.offset < right.offset
    }.map(\.element)
    let ids = ElementStore.shared.assign(pid: pid, elements: sorted.map(\.element))
    var elements = sorted.map(\.data)
    for index in elements.indices { elements[index].id = ids[index] }
    statistics.count = elements.count

    return ResponseData(
        app_name: runningApp?.localizedName ?? "App (PID: \(pid))", elements: elements, stats: statistics,
        processing_time_seconds: String(format: "%.2f", Date().timeIntervalSince(start)))
}
