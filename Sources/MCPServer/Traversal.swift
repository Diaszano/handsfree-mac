import AppKit
import ApplicationServices

enum TraversalError: Error, LocalizedError {
    case accessibilityDenied
    case appNotFound(pid: pid_t)

    var errorDescription: String? {
        switch self {
        case .accessibilityDenied:
            return
                "Accessibility access is denied. Please grant permissions in System Settings > Privacy & Security > Accessibility."
        case .appNotFound(let pid):
            return "No running application found with PID \(pid)."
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
    if let expanded { tokens.append(expanded ? "expanded" : "collapsed") }
    if !checkableRoles.contains(role), let value, value.isFinite {
        tokens.append("value:" + String(format: "%g", value))
    }
    return tokens
}

/// The elements of the last read of each app, by id. An element the app still holds keeps its id from one
/// read to the next; an id is never given to another element of the same app.
@MainActor
final class ElementStore {
    static let shared = ElementStore()

    private struct AppElements {
        var nextNumber = 1
        var ids: [AXUIElement: String] = [:]
    }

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
            let id = "e\(app.nextNumber)"
            app.nextNumber += 1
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
