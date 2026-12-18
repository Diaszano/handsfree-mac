// Adapted from MacosUseSDK (MIT, © 2025 mediar): see LICENSES/MacosUseSDK.txt
import ApplicationServices
import Foundation

private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

private func frame(of element: AXUIElement) -> CGRect? {
    guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
        CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
    else { return nil }
    var origin = CGPoint.zero
    var extent = CGSize.zero
    // swiftlint:disable force_cast
    AXValueGetValue(position as! AXValue, .cgPoint, &origin)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    // swiftlint:enable force_cast
    return CGRect(origin: origin, size: extent)
}

/// The smallest element of the app whose frame holds `point`, one of `roles` when any is there. Walks the tree:
/// the system's hit test stops at the web area in Chromium and returns a static text over a button elsewhere.
private func element(pid: pid_t, at point: CGPoint, roles: Set<String>, maxNodes: Int = 4000) -> (
    element: AXUIElement, role: String
)? {
    var preferred: (element: AXUIElement, area: CGFloat)?
    var any: (element: AXUIElement, area: CGFloat)?
    var queue = [AXUIElementCreateApplication(pid)]
    var visited = 0
    while !queue.isEmpty, visited < maxNodes {
        let current = queue.removeFirst()
        visited += 1
        if let frame = frame(of: current), frame.contains(point) {
            let area = frame.width * frame.height
            if let role = attribute(current, kAXRoleAttribute) as? String, roles.contains(role),
                area < preferred?.area ?? .infinity
            {
                preferred = (current, area)
            }
            if area < any?.area ?? .infinity { any = (current, area) }
        }
        queue += attribute(current, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    guard let found = preferred?.element ?? any?.element else { return nil }
    return (found, attribute(found, kAXRoleAttribute) as? String ?? "<unknown>")
}

private func act(
    pid: pid_t, at point: CGPoint, roles: Set<String>, kind: String, what: String, _ action: (AXUIElement) -> AXError
) throws {
    let place = "(\(point.x), \(point.y))"
    guard let target = element(pid: pid, at: point, roles: roles) else {
        throw InputError(message: "no \(kind) AX element found at \(place) for pid \(pid)")
    }
    let error = action(target.element)
    guard error == .success else {
        throw InputError(message: "\(what) on \(target.role) failed at \(place) — AXError \(error.rawValue)")
    }
}

func setAccessibilityValue(pid: pid_t, at point: CGPoint, value: String) throws {
    try act(
        pid: pid, at: point, roles: ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"],
        kind: "value-bearing", what: "Setting AXValue"
    ) { AXUIElementSetAttributeValue($0, kAXValueAttribute as CFString, value as CFString) }
}

func pressAccessibilityElement(pid: pid_t, at point: CGPoint) throws {
    try act(
        pid: pid, at: point,
        roles: ["AXButton", "AXMenuItem", "AXRadioButton", "AXCheckBox", "AXMenuButton", "AXPopUpButton"],
        kind: "pressable", what: "AXPress"
    ) { AXUIElementPerformAction($0, kAXPressAction as CFString) }
}

func setAccessibilitySelected(pid: pid_t, at point: CGPoint, selected: Bool) throws {
    try act(
        pid: pid, at: point, roles: ["AXRow", "AXOutlineRow", "AXListItem"], kind: "selectable",
        what: "Setting AXSelected=\(selected)"
    ) {
        AXUIElementSetAttributeValue($0, kAXSelectedAttribute as CFString, selected ? kCFBooleanTrue : kCFBooleanFalse)
    }
}
