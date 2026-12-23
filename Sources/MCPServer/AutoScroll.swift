import AppKit
import ApplicationServices

/// How much of an app's tree one walk may visit: every element once, up to `limit` of them. Walks of a tree an
/// app builds as it likes (a cycle, a huge list) must end, as the main read does with its own caps.
final class WalkBudget {
    private var seen = Set<AXUIElement>()
    private let limit: Int
    init(limit: Int = 4000) { self.limit = limit }

    /// False for an element already visited or once the limit is spent.
    func visit(_ element: AXUIElement) -> Bool {
        guard seen.count < limit else { return false }
        return seen.insert(element).inserted
    }
}

/// Walk the AX tree to find an element whose frame contains the given point.
/// Returns the deepest (smallest) match. Always recurses into children since
/// scroll area content may extend beyond the parent's visible frame.
func findAXElementAtPoint(
    root: AXUIElement, point: CGPoint, maxDepth: Int = 25, budget: WalkBudget = WalkBudget()
) -> AXUIElement? {
    guard maxDepth > 0, budget.visit(root) else { return nil }

    let containsPoint = currentFrame(root, allowEmpty: true)?.contains(point) ?? false

    var childrenRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(root, "AXChildren" as CFString, &childrenRef) == .success,
        let children = childrenRef as? [AXUIElement]
    {
        for child in children {
            if let found = findAXElementAtPoint(root: child, point: point, maxDepth: maxDepth - 1, budget: budget) {
                return found
            }
        }
    }
    return containsPoint ? root : nil
}

/// Get the text (AXValue or AXTitle) of an AX element.
/// If the element itself has no text, search its children (e.g. AXRow -> AXCell -> AXStaticText).
func getAXElementText(_ element: AXUIElement, searchChildren: Bool = true, maxDepth: Int = 4) -> String? {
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
    if searchChildren, maxDepth > 0 {
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXChildren" as CFString, &childrenRef) == .success,
            let children = childrenRef as? [AXUIElement]
        {
            for child in children {
                if let childText = getAXElementText(child, searchChildren: true, maxDepth: maxDepth - 1) {
                    return childText
                }
            }
        }
    }
    return nil
}

/// Search the AX tree for an element with matching text, returning its center if within viewport.
/// Uses a 40px inset margin to ensure the element is well within the visible area, not at the edge.
func findElementByText(
    root: AXUIElement, text: String, viewport: CGRect, maxDepth: Int = 25, budget: WalkBudget = WalkBudget()
) -> CGPoint? {
    guard maxDepth > 0, budget.visit(root) else { return nil }
    let safeViewport = viewport.insetBy(dx: 0, dy: 15)

    if let elementText = getAXElementText(root), elementText == text {
        if let frame = currentFrame(root, allowEmpty: true) {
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
            if let found = findElementByText(
                root: child, text: text, viewport: viewport, maxDepth: maxDepth - 1, budget: budget)
            {
                return found
            }
        }
    }
    return nil
}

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
            let frame = currentFrame(element, allowEmpty: true)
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
                getAXElementText(el) == targetText ? currentFrame(el, allowEmpty: true) : nil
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
        if let el = targetElement, let frame = currentFrame(el, allowEmpty: true) {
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
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    if let fc = findElementByText(root: windowElement, text: text, viewport: windowBounds) {
                        fputs("log: scrollIntoViewIfNeeded: \"\(text)\" at \(fc) after \(step+step2) steps\n", stderr)
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        return fc
                    }
                }
                // Fall back to where the element is now, but never to a point still outside the window
                if let frame = currentFrame(element, allowEmpty: true),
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
