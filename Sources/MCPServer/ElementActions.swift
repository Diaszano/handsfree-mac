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

/// What a press_ax call reports for its press; nil when the app accepted it.
func pressFailureMessage(_ outcome: PressOutcome, ref: String, pid: pid_t) -> String? {
    switch outcome {
    case .pressed: return nil
    case .stale: return RefError.stale(ref: ref, pid: pid).localizedDescription
    case .unsupported: return RefError.notAccepted(ref: ref, what: "AXPress").localizedDescription
    case .ambiguous(let error):
        return "AXPress returned \(error) on ref \(ref); it may have taken effect. Check the diff before retrying."
    }
}

/// What a click does after trying AXPress. nil: nothing was pressed, click with the mouse. Otherwise the press
/// counts as done, with a caution for the summary when the app's answer was ambiguous: clicking after it could
/// act twice.
func clickAfterPress(_ outcome: PressOutcome, ref: String, pid: pid_t) throws -> String?? {
    switch outcome {
    case .unsupported: return nil
    case .pressed: return .some(nil)
    case .ambiguous(let error):
        return .some("AXPress returned \(error); it may have taken effect. Check the diff before retrying.")
    case .stale: throw RefError.stale(ref: ref, pid: pid)
    }
}

/// True for a call that posts mouse or keyboard events: it activates the app, engages the input guard and can
/// be cancelled. A read, an accessibility-only tool and a click that AXPress already did (with nothing typed
/// after it) leave the user's focus alone.
func takesOverInput(isRefresh: Bool, accessibilityOnly: Bool, pressed: Bool, chained: Bool) -> Bool {
    !isRefresh && !accessibilityOnly && !(pressed && !chained)
}

/// The attribute's value, nil when the app has none or does not answer.
func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

/// An attribute that names another element. Checked, because an app may answer with anything.
func axElement(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = axAttribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    // swiftlint:disable:next force_cast
    return (value as! AXUIElement)
}

func axParent(_ element: AXUIElement) -> AXUIElement? { axElement(element, kAXParentAttribute) }

func accepts(_ element: AXUIElement, action: String) -> Bool {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success else { return false }
    return (names as? [String] ?? []).contains(action)
}

func acceptsPress(_ element: AXUIElement) -> Bool { accepts(element, action: kAXPressAction) }

func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
    var settable: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
}

/// Where the element is now, which may not be where the dump saw it. A frame with no width or height is no
/// frame, unless `allowEmpty`: a search by point only needs it not to contain the point.
func currentFrame(_ element: AXUIElement, allowEmpty: Bool = false) -> CGRect? {
    func value<T>(_ attribute: String, _ type: AXValueType, _ initial: T) -> T? {
        guard let ref = axAttribute(element, attribute), CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var result = initial
        // swiftlint:disable:next force_cast
        return AXValueGetValue(ref as! AXValue, type, &result) ? result : nil
    }
    guard let origin = value(kAXPositionAttribute, .cgPoint, CGPoint.zero),
        let size = value(kAXSizeAttribute, .cgSize, CGSize.zero), allowEmpty || (size.width > 0 && size.height > 0),
        [origin.x, origin.y, size.width, size.height].allSatisfy({ isUsableNumber($0) })
    else { return nil }
    return CGRect(origin: origin, size: size)
}

func axPress(_ element: AXUIElement) -> PressOutcome {
    classifyPress(AXUIElementPerformAction(element, kAXPressAction as CFString))
}

/// The action that scrolls an element into view, without a mouse wheel and without bringing the app forward.
/// Safari offers it on page content; AppKit apps such as TextEdit and Finder do not.
let scrollToVisibleAction = "AXScrollToVisible"

func acceptsScrollToVisible(_ element: AXUIElement) -> Bool { accepts(element, action: scrollToVisibleAction) }

func axScrollToVisible(_ element: AXUIElement) -> AXError {
    AXUIElementPerformAction(element, scrollToVisibleAction as CFString)
}

/// Scrolls the element behind `ref`, or the nearest ancestor that offers the action, into view. False when
/// nothing offered the action or the app refused it.
@MainActor
func scrollRefIntoView(pid: pid_t, ref: String) -> Bool {
    guard let element = try? resolveRef(pid: pid, ref: ref),
        let target = nearestAccepting(element, maxLevels: 5, parent: axParent, accepts: acceptsScrollToVisible)
    else { return false }
    return axScrollToVisible(target) == .success
}

/// Where the element behind `ref` is now.
@MainActor
func refCenter(pid: pid_t, ref: String) -> CGPoint? {
    guard let element = try? resolveRef(pid: pid, ref: ref), let frame = currentFrame(element) else { return nil }
    return CGPoint(x: frame.midX, y: frame.midY)
}

func axSetValue(_ element: AXUIElement, _ value: String) -> AXError {
    AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString)
}

func axSetSelected(_ element: AXUIElement, _ selected: Bool) -> AXError {
    AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, selected ? kCFBooleanTrue : kCFBooleanFalse)
}
