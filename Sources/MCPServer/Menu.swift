import AppKit
import ApplicationServices
import Foundation
import MCP
import MacosUseSDK

/// One item of a menu bar or menu, as the listing shows it.
struct MenuEntry: Equatable, Sendable {
    var title: String
    var enabled = true
    var hasSubmenu = false
    var checked = false
    var shortcut: String?
}

enum MenuMatch: Equatable {
    case found(Int)
    case missing
    case ambiguous([Int])
}

/// The item of `titles` a path component names: the identical title, else the same title ignoring case, outer
/// spaces and a trailing ellipsis. Never a substring: pressing a similar item is worse than an error.
func matchMenuTitle(_ wanted: String, in titles: [String]) -> MenuMatch {
    func loose(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespaces).lowercased()
        for ellipsis in ["…", "..."] where text.hasSuffix(ellipsis) { text.removeLast(ellipsis.count) }
        return text.trimmingCharacters(in: .whitespaces)
    }
    func result(_ hits: [Int]) -> MenuMatch? {
        hits.isEmpty ? nil : hits.count == 1 ? .found(hits[0]) : .ambiguous(hits)
    }
    let named = titles.indices.filter { !titles[$0].isEmpty }  // separators have no title
    return result(named.filter { titles[$0] == wanted })
        ?? (loose(wanted).isEmpty ? nil : result(named.filter { loose(titles[$0]) == loose(wanted) }))
        ?? .missing
}

/// "⌥⌘F" from AXMenuItemCmdChar and AXMenuItemCmdModifiers (bit 1 shift, 2 option, 4 control, 8 no command).
func menuShortcut(char: String?, modifiers: Int?) -> String? {
    guard let char, !char.isEmpty else { return nil }
    let bits = modifiers ?? 0
    return (bits & 4 != 0 ? "⌃" : "") + (bits & 2 != 0 ? "⌥" : "") + (bits & 1 != 0 ? "⇧" : "")
        + (bits & 8 == 0 ? "⌘" : "") + char
}

/// One line per item, separators left out: `Buscar… ⌘F`, `Fala ▸`, `Ajustar ✓`, `Colar ⌘V disabled`.
func menuListing(_ entries: [MenuEntry]) -> String {
    entries.filter { !$0.title.isEmpty }.map { entry in
        ([entry.title]
            + [
                entry.shortcut, entry.hasSubmenu ? "▸" : nil, entry.checked ? "✓" : nil,
                entry.enabled ? nil : "disabled",
            ].compactMap { $0 }).joined(separator: " ")
    }.joined(separator: "\n")
}

func menuWhere(_ walked: [String]) -> String {
    walked.isEmpty ? "the menu bar" : "'\(walked.joined(separator: " > "))'"
}

enum MenuError: Error, LocalizedError, Equatable {
    case missing(wanted: String, walked: [String], available: [String])
    case ambiguous(wanted: String, walked: [String], candidates: [String])
    case disabled(path: [String])
    case emptySubmenu(path: [String])
    case noSubmenu(path: [String], next: String)
    case notAccepted(path: [String])
    case noMenuBar(pid: pid_t)
    case notActivated(path: [String])

    var errorDescription: String? {
        switch self {
        case .missing(let wanted, let walked, let available):
            let titles = available.filter { !$0.isEmpty }
            let shown = titles.prefix(40).joined(separator: ", ")
            let more = titles.count > 40 ? ", … and \(titles.count - 40) more" : ""
            return "No menu item '\(wanted)' in \(menuWhere(walked)). Available: \(shown)\(more)"
        case .ambiguous(let wanted, let walked, let candidates):
            return "'\(wanted)' matches more than one item in \(menuWhere(walked)): "
                + "\(candidates.joined(separator: ", ")). Use the exact title."
        case .disabled(let path): return "Menu item \(menuWhere(path)) is disabled."
        case .emptySubmenu(let path): return "\(menuWhere(path)) has no items until the app opens it on screen."
        case .noSubmenu(let path, let next):
            return "\(menuWhere(path)) has no submenu; the path continues with '\(next)'."
        case .notAccepted(let path): return "Menu item \(menuWhere(path)) did not accept AXPress."
        case .noMenuBar(let pid): return "The application with PID \(pid) has no menu bar."
        case .notActivated(let path):
            return "Menu item \(menuWhere(path)) is disabled while the app is in the background, "
                + "and the app could not be brought to the front."
        }
    }
}

func parseMenuPath(_ value: Value?) throws -> [String] {
    guard let items = value?.arrayValue, let path = Optional(items.compactMap(\.stringValue)), path.count == items.count
    else { throw MCPError.invalidParams("'path' must be an array of strings.") }
    return path
}

/// `titles` is the path as the app spells it.
enum MenuResult: Sendable {
    case pressed(note: String?, titles: [String])
    case listed(entries: [MenuEntry], titles: [String])
}

private func menuAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

private func menuChildren(_ element: AXUIElement) -> [AXUIElement] {
    menuAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

/// The children to walk through. An app that stops answering mid-walk is an error at the first timeout, not
/// an empty menu read one slow attribute at a time.
private func menuLevel(_ element: AXUIElement, pid: pid_t) throws -> [AXUIElement] {
    var value: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .cannotComplete {
        throw TraversalError.appNotResponding(pid: pid)
    }
    return value as? [AXUIElement] ?? []
}

private func menuTitle(_ element: AXUIElement) -> String {
    menuAttribute(element, kAXTitleAttribute) as? String ?? ""
}

private func menuEnabled(_ element: AXUIElement) -> Bool {
    menuAttribute(element, kAXEnabledAttribute) as? Bool ?? true
}

/// The AXMenu under a menu bar item or a menu item that opens a submenu.
private func submenu(of item: AXUIElement) -> AXUIElement? {
    menuChildren(item).first
}

private func menuEntry(_ item: AXUIElement) -> MenuEntry {
    MenuEntry(
        title: menuTitle(item), enabled: menuEnabled(item), hasSubmenu: submenu(of: item) != nil,
        checked: !((menuAttribute(item, kAXMenuItemMarkCharAttribute) as? String) ?? "").isEmpty,
        shortcut: menuShortcut(
            char: menuAttribute(item, kAXMenuItemCmdCharAttribute) as? String,
            modifiers: menuAttribute(item, kAXMenuItemCmdModifiersAttribute) as? Int))
}

enum MenuWalk<Node> {
    case item(Node)
    case list([Node])
}

/// Follows `path` down a menu tree: the item to press, or the items of the level the path stops at (the top
/// for an empty path, a submenu otherwise), with the titles walked as the app spells them. `submenu` gives an
/// item's own items, nil when it opens nothing.
func walkMenu<Node>(
    _ path: [String], from top: [Node], title: (Node) -> String, enabled: (Node) -> Bool,
    submenu: (Node) throws -> [Node]?
) throws -> (MenuWalk<Node>, [String]) {
    var items = top
    var walked: [String] = []
    for (index, wanted) in path.enumerated() {
        let titles = items.map(title)
        let item: Node
        switch matchMenuTitle(wanted, in: titles) {
        case .found(let hit): item = items[hit]
        case .missing: throw MenuError.missing(wanted: wanted, walked: walked, available: titles)
        case .ambiguous(let hits):
            throw MenuError.ambiguous(wanted: wanted, walked: walked, candidates: hits.map { titles[$0] })
        }
        walked.append(title(item))
        let isLast = index == path.count - 1
        let inside = try submenu(item)
        // A disabled submenu can still be listed, never walked through or pressed
        guard enabled(item) || (isLast && inside != nil) else { throw MenuError.disabled(path: walked) }
        guard let inside else {
            if isLast { return (.item(item), walked) }
            throw MenuError.noSubmenu(path: walked, next: path[index + 1])
        }
        items = inside
        if items.isEmpty, !isLast { throw MenuError.emptySubmenu(path: walked) }
    }
    return (.list(items), walked)
}

/// Walks the app's menu bar along `path`, without opening anything on screen.
@MainActor
private func resolveMenu(pid: pid_t, path: [String]) throws -> (MenuWalk<AXUIElement>, [String]) {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5.0)
    var barRef: CFTypeRef?
    let barError = AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef)
    if barError == .cannotComplete { throw TraversalError.appNotResponding(pid: pid) }
    guard barError == .success, let barRef, CFGetTypeID(barRef) == AXUIElementGetTypeID() else {
        throw MenuError.noMenuBar(pid: pid)
    }
    // Without the first item, the Apple menu: it is the system's (Shut Down, Restart, Log Out), not the app's
    let top = Array(try menuLevel(barRef as! AXUIElement, pid: pid).dropFirst())  // swiftlint:disable:this force_cast
    return try walkMenu(
        path, from: top, title: menuTitle, enabled: menuEnabled,
        submenu: { item in try submenu(of: item).map { try menuLevel($0, pid: pid) } })
}

/// What a listing needs said about it, if anything.
func menuListingNote(entries: [MenuEntry], appIsActive: Bool) -> String? {
    if entries.isEmpty { return "This menu has no items: some apps build a menu only when it opens on screen." }
    if !appIsActive, entries.contains(where: { !$0.enabled }) {
        return
            "The app is in the background: an item marked disabled may only need the app in front. Pressing it by path activates the app when needed."
    }
    return nil
}

/// True when the path only fails for being disabled while the app is in the background: an inactive app has no
/// key window, so AppKit disables its document commands (27 of TextEdit's 46 items) and a press does nothing.
func shouldActivateForMenu(
    appIsActive: Bool, error: MenuError?, isPress: Bool = false, recentlyInFront: Bool = false
) -> Bool {
    guard !appIsActive else { return false }
    if case .disabled = error { return true }
    // An app that just left the front has a stale menu for a moment (old titles, old "enabled"): a press there
    // can miss the item or do nothing and report success, so it is not trusted
    guard recentlyInFront else { return false }
    if case .missing = error { return true }
    return error == nil && isPress
}

/// When this server last brought each app to the front. For a few seconds after an app goes back to the
/// background its menu is stale (measured in TextEdit: 1 to 2 s).
/// shortcut: an app the user left by hand is not known here, add an NSWorkspace deactivation observer if
/// presses right after the user switches apps show up as doing nothing.
final class FrontLog: @unchecked Sendable {
    static let shared = FrontLog()
    private var times: [pid_t: Date] = [:]
    private let lock = NSLock()

    func note(pid: pid_t, at time: Date = Date()) {
        lock.withLock { times[pid] = time }
    }

    func wasRecentlyInFront(pid: pid_t, now: Date = Date()) -> Bool {
        lock.withLock { times[pid].map { now.timeIntervalSince($0) < 5 } ?? false }
    }
}

@MainActor
func menuNeedsActivation(pid: pid_t, path: [String]) -> Bool {
    let isActive = NSRunningApplication(processIdentifier: pid)?.isActive ?? false
    let recent = FrontLog.shared.wasRecentlyInFront(pid: pid)
    do {
        var isPress = false
        if case .item = try resolveMenu(pid: pid, path: path).0 { isPress = true }
        return shouldActivateForMenu(appIsActive: isActive, error: nil, isPress: isPress, recentlyInFront: recent)
    } catch {
        return shouldActivateForMenu(appIsActive: isActive, error: error as? MenuError, recentlyInFront: recent)
    }
}

/// Presses the menu item `path` names, between two reads of the tree, or lists the level the path stops at
/// (no reads then). Accessibility only: the menu never opens on screen, and the app is activated (by the
/// caller) only when `menuNeedsActivation` says the item needs it.
@MainActor
func runMenuRequest(
    pid: pid_t, path: [String], options: ActionOptions, justActivated: Bool = false,
    isCancelled: () -> Bool = { false }
) async throws -> (ActionOutcome, MenuResult) {
    var outcome = ActionOutcome(traversalPid: pid)
    // The app re-enables its commands a moment after coming to the front
    let deadline = Date().addingTimeInterval(justActivated ? 2 : 0)
    // A title can stay stale a moment longer than the activation: a short second look, not the full wait
    let titleDeadline = Date().addingTimeInterval(justActivated ? 0.5 : 0)
    var resolved: (MenuWalk<AXUIElement>, [String])?
    while resolved == nil {
        if isCancelled() { throw InputGuardCancelled() }
        do {
            resolved = try resolveMenu(pid: pid, path: path)
        } catch MenuError.disabled(let walked) where justActivated {
            // Still in the background: waiting longer would only block the user's input
            guard NSRunningApplication(processIdentifier: pid)?.isActive == true else {
                throw MenuError.notActivated(path: walked)
            }
            guard Date() < deadline else { throw MenuError.disabled(path: walked) }
            try? await Task.sleep(nanoseconds: 100_000_000)
        } catch let error as MenuError where justActivated && Date() < titleDeadline {
            guard case .missing = error else { throw error }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
    let (target, titles) = resolved!
    let item: AXUIElement
    switch target {
    case .list(let items): return (outcome, .listed(entries: items.map(menuEntry), titles: titles))
    case .item(let found): item = found
    }
    func read() -> (ResponseData?, String?) {
        do {
            return (try traverseApp(pid: pid, onlyVisibleElements: options.onlyVisibleElements), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }
    (outcome.traversalBefore, outcome.traversalBeforeError) = read()
    // The user's Esc may have come during the wait or the read: after it, nothing is pressed
    if isCancelled() { throw InputGuardCancelled() }
    // As a click does: an ambiguous answer counts as pressed, with a caution, because the diff tells
    guard let note = try? clickAfterPress(axPress(item), ref: "", pid: pid) else {
        throw MenuError.notAccepted(path: titles)
    }
    let settle = clampedSeconds(options.delayAfterAction, default: 0.2, in: 0...10)
    try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
    (outcome.traversalAfter, outcome.traversalAfterError) = read()
    return (outcome, .pressed(note: note, titles: titles))
}
