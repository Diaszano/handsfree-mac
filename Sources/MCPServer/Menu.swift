import ApplicationServices
import Foundation

/// One item of a menu bar or menu, as the listing shows it.
struct MenuEntry: Equatable {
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
