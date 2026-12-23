import AppKit
import ApplicationServices

/// How much of an app's tree one walk may visit: every element once, up to `limit` of them. Walks of a tree an
/// app builds as it likes (a cycle, a huge list) must end, as the main read does with its own caps.
final class WalkBudget {
    private var seen = Set<AXUIElement>()
    private let limit: Int
    init(limit: Int = 4000) { self.limit = limit }

    /// True when elements may have been left out.
    var isSpent: Bool { seen.count >= limit }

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

    if let children = axAttribute(root, kAXChildrenAttribute) as? [AXUIElement] {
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
    if let str = axAttribute(element, kAXValueAttribute) as? String, !str.isEmpty { return str }
    if let str = axAttribute(element, kAXTitleAttribute) as? String, !str.isEmpty { return str }
    // For container elements (AXRow, AXCell), check children for text
    if searchChildren, maxDepth > 0 {
        if let children = axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
            for child in children {
                if let childText = getAXElementText(child, searchChildren: true, maxDepth: maxDepth - 1) {
                    return childText
                }
            }
        }
    }
    return nil
}

/// True when exactly one element under `root` has `text` as its own. False when the walk could not see them all.
func isTextUnique(root: AXUIElement, text: String) -> Bool {
    let budget = WalkBudget()
    var count = 0
    func walk(_ element: AXUIElement, depth: Int) {
        guard depth > 0, count < 2, budget.visit(element) else { return }
        if getAXElementText(element, searchChildren: false) == text {
            count += 1
            return  // a button's label repeats its title: the same target, not a twin
        }
        for child in axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            walk(child, depth: depth - 1)
        }
    }
    walk(root, depth: 25)
    return count == 1 && !budget.isSpent
}

/// Search the AX tree for an element whose own text is `text`, returning its center if within viewport (and not
/// at its edge). Its own, because a table answers with the text of its first cell and its center is another row.
func findElementByText(
    root: AXUIElement, text: String, viewport: CGRect, maxDepth: Int = 25, budget: WalkBudget = WalkBudget()
) -> CGPoint? {
    guard maxDepth > 0, budget.visit(root) else { return nil }
    let safeViewport = viewport.insetBy(dx: 0, dy: 15)

    if getAXElementText(root, searchChildren: false) == text {
        if let frame = currentFrame(root, allowEmpty: true) {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if safeViewport.contains(center) {
                return center
            }
        }
    }

    if let children = axAttribute(root, kAXChildrenAttribute) as? [AXUIElement] {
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
    guard let role = axAttribute(hit, kAXRoleAttribute) as? String, role != "AXMenuBar", role != "AXApplication" else {
        return nil
    }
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
    if !uncovered { fputs("log: isUncovered: another element covers \(center)\n", stderr) }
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

/// Where the scroll target is, as far as the app tells.
enum TargetSight: Equatable {
    case at(CGPoint)
    /// Its element is gone, but its text was unique: keep scrolling, it may show up again.
    case notSeen
    /// Nothing tells it apart from other elements: clicking would be a guess.
    case lost
}

/// `point` after its element went from `start` to `now`. Not the element's center: a group can be far taller
/// than the window.
func trackedPoint(_ point: CGPoint, start: CGRect, now: CGRect) -> CGPoint {
    CGPoint(x: point.x + now.minX - start.minX, y: point.y + now.minY - start.minY)
}

/// `point`, or the center of `frame` when the element left the point since it was computed: activating the app
/// can shift its layout.
func pointOnTarget(_ point: CGPoint, frame: CGRect?) -> CGPoint {
    guard let frame, !frame.contains(point) else { return point }
    return CGPoint(x: frame.midX, y: frame.midY)
}

/// True when an element leapt against the wheel by more than half the window: a list gave it to another row. A page
/// that bounces at its end moves far less.
func jumpedAgainst(wheel lines: Int32, from: CGFloat, to: CGFloat, window height: CGFloat) -> Bool {
    (lines < 0 ? to - from : from - to) > height / 2
}

/// `held` is where the element picked before the scroll is now (nil when the app dropped it) and `heldText` its
/// text now: lists that reuse rows show another item in the same element, which `jumped` (see `jumpedAgainst`)
/// tells even when both items have the same text. `search` looks for the text on screen.
func sightTarget(
    held: CGPoint?, heldText: String?, wantedText: String?, textIsUnique: Bool, jumped: Bool = false,
    search: () -> CGPoint?
) -> TargetSight {
    if let held, heldText == wantedText, textIsUnique || !jumped { return .at(held) }
    guard wantedText != nil, textIsUnique else { return .lost }
    return search().map { .at($0) } ?? .notSeen
}

/// What `look` sees once the target stopped moving: an app may animate the wheel. `lost` when it never stops.
func sightAtRest(
    _ first: CGPoint, maxLooks: Int = 10, look: () -> TargetSight, pause: () async throws -> Void
) async throws -> TargetSight {
    var last = first
    for _ in 0..<maxLooks {
        try await pause()
        let sight = look()
        guard case .at(let now) = sight else { return sight }
        if abs(now.x - last.x) < 1, abs(now.y - last.y) < 1 { return sight }
        last = now
    }
    return .lost
}

/// Turns the wheel until the target rests inside `window`, and gives the point to click. Nil when it cannot be
/// brought there or was lost on the way.
func scrollToTarget(
    from point: CGPoint, window: CGRect, maxSteps: Int = 30, look: () -> TargetSight,
    isCovered: (CGPoint) -> Bool, wheel: (Int32) async throws -> Void, pause: () async throws -> Void
) async throws -> CGPoint? {
    let reachable = window.insetBy(dx: 0, dy: 15)
    let fromAbove = point.y < window.minY
    var below = !fromAbove
    var remaining = fromAbove ? window.minY - point.y : point.y - window.maxY
    var coveredSteps = 0
    for _ in 0..<maxSteps {
        let lines = scrollStepLines(distance: max(remaining, 0), viewportHeight: window.height)
        try await wheel(below ? -lines : lines)  // negative reveals what is below
        var sight = look()
        if case .at(let first) = sight, reachable.contains(first) {
            sight = try await sightAtRest(first, look: look, pause: pause)
        }
        switch sight {
        case .lost: return nil
        case .notSeen: remaining -= CGFloat(lines) * 40
        case .at(let now):
            if reachable.contains(now) {
                // Only content coming down from above passes under a toolbar. Capped (a toolbar is a few lines
                // tall) so an app that hit-tests oddly is still clicked.
                guard fromAbove, coveredSteps < 6, isCovered(now) else { return now }
                coveredSteps += 1
            }
            if now.y > window.maxY {
                (below, remaining) = (true, now.y - window.maxY)
            } else if now.y < window.minY {
                (below, remaining) = (false, window.minY - now.y)
            } else {
                remaining = 0
            }
        }
    }
    return nil
}

/// The point to click for a target at `point`: the same one when it is already reachable, else where the target
/// is after scrolling it into the window. The target is the element `ref` names, or the one under `point`.
///
/// Nil when the target cannot be brought into view or told apart from others: clicking anyway could hit
/// something else. Throws when the user cancels.
func scrollIntoViewIfNeeded(pid: pid_t, point: CGPoint, ref: String? = nil) async throws -> CGPoint? {
    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appElement, 5.0)

    let named = await Task { @MainActor in ref.flatMap { try? resolveRef(pid: pid, ref: $0) } }.value
    let point = pointOnTarget(point, frame: named.flatMap { currentFrame($0) })

    var container = getWindowContainingPoint(appElement: appElement, point: point)
    // No window holds the point: scroll the one the element belongs to, which may not be the main one
    if container?.bounds.contains(point) != true, let own = named.flatMap({ axElement($0, kAXWindowAttribute) }),
        let bounds = currentFrame(own)
    {
        container = (own, bounds)
    }
    guard let (windowElement, windowBounds) = container else {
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

    // Beyond the left or right edge the wheel does not help, and would turn over whatever is there
    guard (windowBounds.minX...windowBounds.maxX).contains(point.x) else {
        fputs("warning: scrollIntoViewIfNeeded: \(point) is beside the window, not scrolling\n", stderr)
        return nil
    }

    guard let target = named ?? findAXElementAtPoint(root: windowElement, point: point),
        let start = currentFrame(target, allowEmpty: true)
    else {
        fputs("warning: scrollIntoViewIfNeeded: no element at \(point) to scroll to\n", stderr)
        return nil
    }
    let wantedText = getAXElementText(target)
    let textIsUnique = wantedText.map { isTextUnique(root: windowElement, text: $0) } ?? false

    var steps = 0
    var lastLines: Int32 = 0
    var lastY = start.minY
    let found = try await scrollToTarget(
        from: point, window: windowBounds,
        look: {
            let now = currentFrame(target, allowEmpty: true)
            let jumped = now.map {
                jumpedAgainst(wheel: lastLines, from: lastY, to: $0.minY, window: windowBounds.height)
            }
            lastY = now?.minY ?? lastY
            return sightTarget(
                held: now.map { trackedPoint(point, start: start, now: $0) },
                heldText: getAXElementText(target), wantedText: wantedText, textIsUnique: textIsUnique,
                jumped: jumped ?? false,
                search: {
                    wantedText.flatMap {
                        findElementByText(root: windowElement, text: $0, viewport: windowBounds)
                    }
                })
        },
        isCovered: {
            !isUncovered(appElement: appElement, center: $0, targetText: wantedText ?? "", target: target)
        },
        wheel: { lines in
            try InputGuard.shared.throwIfCancelled()
            guard
                let event = CGEvent(
                    scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)
            else { throw InputError(message: "Could not create the scroll event") }
            event.location = CGPoint(x: point.x, y: windowBounds.midY)
            event.post(tap: .cghidEventTap)
            steps += 1
            lastLines = lines
            try? await Task.sleep(nanoseconds: 100_000_000)
        },
        pause: {
            try? await Task.sleep(nanoseconds: 100_000_000)
            try InputGuard.shared.throwIfCancelled()
        })
    guard let found else {
        fputs("warning: scrollIntoViewIfNeeded: target not in view after \(steps) steps\n", stderr)
        return nil
    }
    fputs("log: scrollIntoViewIfNeeded: target in view at \(found) after \(steps) steps\n", stderr)
    return found
}
