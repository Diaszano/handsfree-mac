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
        }
    }
}

func parseMenuPath(_ value: Value?) throws -> [String] {
    guard let items = value?.arrayValue, let path = Optional(items.compactMap(\.stringValue)), path.count == items.count
    else { throw MCPError.invalidParams("'path' must be an array of strings.") }
    return path
}

enum MenuResult: Sendable {
    case pressed(note: String?)
    case listed(entries: [MenuEntry])
}

private enum MenuTarget {
    case item(AXUIElement)
    case list([MenuEntry])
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

/// Walks the app's menu bar along `path`, without opening anything on screen. Ends on the item to press, or on
/// the items of a level when the path stops at the menu bar or at a submenu.
@MainActor
private func resolveMenu(pid: pid_t, path: [String]) throws -> MenuTarget {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5.0)
    var barRef: CFTypeRef?
    let barError = AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef)
    if barError == .cannotComplete { throw TraversalError.appNotResponding(pid: pid) }
    guard barError == .success, let barRef, CFGetTypeID(barRef) == AXUIElementGetTypeID() else {
        throw MenuError.noMenuBar(pid: pid)
    }
    // Without the first item, the Apple menu: it is the system's (Shut Down, Restart, Log Out), not the app's
    var items = Array(try menuLevel(barRef as! AXUIElement, pid: pid).dropFirst())  // swiftlint:disable:this force_cast
    var walked: [String] = []
    for (index, wanted) in path.enumerated() {
        let titles = items.map(menuTitle)
        let item: AXUIElement
        switch matchMenuTitle(wanted, in: titles) {
        case .found(let hit): item = items[hit]
        case .missing: throw MenuError.missing(wanted: wanted, walked: walked, available: titles)
        case .ambiguous(let hits):
            throw MenuError.ambiguous(wanted: wanted, walked: walked, candidates: hits.map { titles[$0] })
        }
        walked.append(menuTitle(item))
        let isLast = index == path.count - 1
        // A disabled submenu can still be listed, never walked through or pressed
        guard menuEnabled(item) || (isLast && submenu(of: item) != nil) else {
            throw MenuError.disabled(path: walked)
        }
        guard let menu = submenu(of: item) else {
            if isLast { return .item(item) }
            throw MenuError.noSubmenu(path: walked, next: path[index + 1])
        }
        items = try menuLevel(menu, pid: pid)
        if items.isEmpty, !isLast { throw MenuError.emptySubmenu(path: walked) }
    }
    return .list(items.map(menuEntry))
}

/// True when the path only fails for being disabled while the app is in the background: an inactive app has no
/// key window, so AppKit disables its document commands (27 of TextEdit's 46 items) and a press does nothing.
func shouldActivateForMenu(appIsActive: Bool, error: MenuError?) -> Bool {
    if case .disabled = error { return !appIsActive }
    return false
}

@MainActor
func menuNeedsActivation(pid: pid_t, path: [String]) -> Bool {
    do {
        _ = try resolveMenu(pid: pid, path: path)
        return false
    } catch {
        return shouldActivateForMenu(
            appIsActive: NSRunningApplication(processIdentifier: pid)?.isActive ?? false, error: error as? MenuError)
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
    var target: MenuTarget?
    while target == nil {
        if isCancelled() { throw InputGuardCancelled() }
        do {
            target = try resolveMenu(pid: pid, path: path)
        } catch MenuError.disabled where Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
    let item: AXUIElement
    switch target! {
    case .list(let entries): return (outcome, .listed(entries: entries))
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
        throw MenuError.notAccepted(path: path)
    }
    let settle = clampedSeconds(options.delayAfterAction, default: 0.2, in: 0...10)
    try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
    (outcome.traversalAfter, outcome.traversalAfterError) = read()
    return (outcome, .pressed(note: note))
}
