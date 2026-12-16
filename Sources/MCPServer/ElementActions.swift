import ApplicationServices

enum RefError: Error, LocalizedError {
    case stale(ref: String, pid: pid_t)
    case noPosition(ref: String)
    case notAccepted(ref: String, what: String)

    var errorDescription: String? {
        switch self {
        case .stale(let ref, let pid):
            return
                "ref \(ref) is not in the last read of PID \(pid). Read the app again (handsfree_refresh_traversal) and use a ref from that read."
        case .noPosition(let ref):
            return "ref \(ref) has no position on screen and does not accept AXPress."
        case .notAccepted(let ref, let what):
            return "ref \(ref) does not accept \(what)."
        }
    }
}

/// "#e42" and " e42 " are the id "e42".
func normalizeRef(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespaces)
    return trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
}

/// The element a dump line's id names, while it is still in the last read of that app.
@MainActor
func resolveRef(pid: pid_t, ref: String) throws -> AXUIElement {
    let id = normalizeRef(ref)
    guard let element = ElementStore.shared.element(pid: pid, id: id) else { throw RefError.stale(ref: id, pid: pid) }
    // Still in the store but destroyed by the app (it rebuilt its elements since the read): every query on it
    // would fail and read as "does not accept", when what the caller needs is a new read
    var role: CFTypeRef?
    if isGone(AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)) {
        throw RefError.stale(ref: id, pid: pid)
    }
    return element
}

/// The app's answer for an element it no longer has.
func isGone(_ error: AXError) -> Bool {
    error == .invalidUIElement
}

/// `start`, or its nearest ancestor up to `maxLevels` above, for which `accepts` holds: a ref to the label
/// inside a button means the button.
func nearestAccepting<T>(_ start: T, maxLevels: Int, parent: (T) -> T?, accepts: (T) -> Bool) -> T? {
    var current = start
    for level in 0...maxLevels {
        if accepts(current) { return current }
        guard level < maxLevels, let next = parent(current) else { return nil }
        current = next
    }
    return nil
}

enum PressOutcome: Equatable {
    case pressed
    /// The element cannot be pressed this way: a synthetic click is safe.
    case unsupported
    case stale
    /// The app answered with an error it may give after acting (a press that opens a menu or a sheet):
    /// clicking again could act twice.
    case ambiguous(String)
}

func classifyPress(_ error: AXError) -> PressOutcome {
    switch error {
    case .success: return .pressed
    case .actionUnsupported, .notImplemented, .attributeUnsupported: return .unsupported
    case .invalidUIElement: return .stale
    default: return .ambiguous("AXError \(error.rawValue)")
    }
}

func axParent(_ element: AXUIElement) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success, let value,
        CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    // swiftlint:disable:next force_cast
    return (value as! AXUIElement)
}

func acceptsPress(_ element: AXUIElement) -> Bool {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success else { return false }
    return (names as? [String] ?? []).contains(kAXPressAction as String)
}

func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
    var settable: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
}

/// Where the element is now, which may not be where the dump saw it.
func currentFrame(_ element: AXUIElement) -> CGRect? {
    func value<T>(_ attribute: String, _ type: AXValueType, _ initial: T) -> T? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success, let ref,
            CFGetTypeID(ref) == AXValueGetTypeID()
        else { return nil }
        var result = initial
        // swiftlint:disable:next force_cast
        return AXValueGetValue(ref as! AXValue, type, &result) ? result : nil
    }
    guard let origin = value(kAXPositionAttribute, .cgPoint, CGPoint.zero),
        let size = value(kAXSizeAttribute, .cgSize, CGSize.zero), size.width > 0, size.height > 0
    else { return nil }
    return CGRect(origin: origin, size: size)
}

func axPress(_ element: AXUIElement) -> PressOutcome {
    classifyPress(AXUIElementPerformAction(element, kAXPressAction as CFString))
}

func axSetValue(_ element: AXUIElement, _ value: String) -> AXError {
    AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString)
}

func axSetSelected(_ element: AXUIElement, _ selected: Bool) -> AXError {
    AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, selected ? kCFBooleanTrue : kCFBooleanFalse)
}
