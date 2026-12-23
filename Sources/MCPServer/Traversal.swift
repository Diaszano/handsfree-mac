import AppKit
import ApplicationServices

enum TraversalError: Error, LocalizedError {
    case accessibilityDenied(app: HostApp)
    case appNotFound(pid: pid_t)
    case appNotResponding(pid: pid_t)

    var errorDescription: String? {
        switch self {
        case .accessibilityDenied(let app):
            return
                "Accessibility access is denied for \(app.subject). Grant it in System Settings > Privacy & Security > Accessibility, then restart \(app.isApp ? app.name : "that app")."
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
struct ElementData: Hashable, Sendable {
    var role: String
    var text: String?
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    /// Whether the element is inside a window of the app. Nil in a raw read: `enrichResponseData` fills it.
    var in_viewport: Bool?
    /// See `stateTokens`.
    var state: [String] = []
    /// Key of the element in `ElementStore`, e.g. "e42": what a tool takes as `ref`.
    var id: String?
}

struct Statistics: Sendable {
    var truncated = false
}

// swift-format-ignore: AlwaysUseLowerCamelCase
struct ResponseData: Sendable {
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
        position = geometry(7, .cgPoint, CGPoint.zero).flatMap {
            isUsableNumber($0.x) && isUsableNumber($0.y) ? $0 : nil
        }
        size = geometry(8, .cgSize, CGSize.zero)
            .flatMap { isUsableNumber($0.width) && isUsableNumber($0.height) ? $0 : nil }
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
    // An Electron app can keep its tree nearly empty until asked for it: ask once per app and, only when this
    // read came back nearly empty, wait for the tree. (Bruno's first read is already whole, so it never waits;
    // read through AXChildren alone its window had 12 elements, then 189 about a second after the request.)
    // Keyed by launch time too: the system reuses pids
    let launched = NSRunningApplication(processIdentifier: pid)?.launchDate
    let turnedOn = PreparedApps.shared.insert(pid, launched: launched) ? enableManualAccessibility(pid: pid) : false
    if turnedOn == nil { PreparedApps.shared.forget(pid, launched: launched) }  // the write failed: try again next read
    if turnedOn == true, looksUnbuilt(positioned: response.elements.filter({ $0.x != nil }).count) {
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
/// the editor). Without one (tmux, a daemon) only the direct parent is known, which is a clue, not the answer.
struct HostApp: Equatable {
    let name: String
    let isApp: Bool

    var subject: String {
        isApp ? "\"\(name)\"" : "the app that started this server (its parent process is \"\(name)\")"
    }
}

func hostApp(ancestors: [(name: String, isRegularApp: Bool)]) -> HostApp {
    if let app = ancestors.first(where: { $0.isRegularApp }) { return HostApp(name: app.name, isApp: true) }
    return HostApp(name: ancestors.first?.name ?? "this process", isApp: false)
}

func hostApp() -> HostApp {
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
    return hostApp(ancestors: ancestors)
}

/// What the summary says in place of a screenshot path when macOS would hand back an empty image.
func screenRecordingNote(granted: Bool, app: HostApp) -> String? {
    granted
        ? nil
        : "unavailable — Screen Recording is not granted to \(app.subject) (System Settings > Privacy & Security > Screen Recording; restart \(app.isApp ? app.subject : "that app") afterwards)"
}

/// True for a read with so few positioned elements that the window's content is probably not built yet.
func looksUnbuilt(positioned: Int) -> Bool {
    positioned <= 20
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
    private var apps: [String] = []
    private let lock = NSLock()

    init(maxPids: Int) { self.maxPids = maxPids }

    private func key(_ pid: pid_t, _ launched: Date?) -> String {
        "\(pid)@\(launched?.timeIntervalSince1970 ?? 0)"
    }

    /// True the first time an app (a pid and its launch time) is seen.
    func insert(_ pid: pid_t, launched: Date?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !apps.contains(key(pid, launched)) else { return false }
        apps.append(key(pid, launched))
        if apps.count > maxPids { apps.removeFirst() }
        return true
    }

    func forget(_ pid: pid_t, launched: Date?) {
        lock.lock()
        defer { lock.unlock() }
        apps.removeAll { $0 == key(pid, launched) }
    }
}

/// Sets AXManualAccessibility on the app: true when it was turned on now. False when the app has no such
/// attribute (every app that is not Electron) or already has it on: nothing to wait for. Nil when the write
/// failed.
@MainActor
func enableManualAccessibility(pid: pid_t) -> Bool? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5.0)
    let name = "AXManualAccessibility"
    var settable: DarwinBoolean = false
    guard AXUIElementIsAttributeSettable(app, name as CFString, &settable) == .success, settable.boolValue
    else { return false }
    if axAttribute(app, name) as? Bool == true { return false }
    return AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue) == .success ? true : nil
}

/// The app's tree, or the text of the error that kept it from being read.
@MainActor
func readTree(pid: pid_t, options: ActionOptions) -> (ResponseData?, String?) {
    do {
        return (try traverseApp(pid: pid, onlyVisibleElements: options.onlyVisibleElements), nil)
    } catch {
        return (nil, error.localizedDescription)
    }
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
        throw TraversalError.accessibilityDenied(app: hostApp())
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
            for window in axAttribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                queue.append((window, depth + 1))
            }
            if let main = axElement(element, kAXMainWindowAttribute) { queue.append((main, depth + 1)) }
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

    let seconds = String(format: "%.2f", Date().timeIntervalSince(start))
    // One line per read: the live tests count reads from it
    fputs("log: traversal pid \(pid): \(elements.count) elements in \(seconds)s\n", stderr)
    return ResponseData(
        app_name: runningApp?.localizedName ?? "App (PID: \(pid))", elements: elements, stats: statistics,
        processing_time_seconds: seconds)
}
