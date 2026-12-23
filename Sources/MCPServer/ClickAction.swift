import AppKit
import MCP

/// How a click on a known element will go, decided (and, for a press, done) before the app is activated.
struct ClickPlan: Sendable {
    /// AXPress was performed: there is nothing left to click.
    var pressed = false
    /// The tree as it was before the press.
    var before: ResponseData?
    var note: String?
    /// Center of the element now, for a click with the mouse; nil when it has no frame.
    var point: CGPoint?
    /// `[AXButton] "Open"`, for the summary.
    var target = ""
}

/// Presses the element `id` names through accessibility when `allowPress` holds and it (or a near ancestor)
/// takes AXPress; otherwise says where to click. Falls back to the mouse only when the app says the press is
/// unsupported: any other error may come after the press took effect, and clicking again would act twice.
@MainActor
func pressOrLocate(pid: pid_t, id: String, allowPress: Bool, before: ResponseData?, onlyVisible: Bool) throws
    -> ClickPlan
{
    // Resolved before any read: a read replaces the set of elements the store holds
    let element = try resolveRef(pid: pid, ref: id)
    let attributes = ElementAttributes(element)
    var plan = ClickPlan()
    plan.target =
        (["[\(attributes.role)]"]
        + (combinedText(attributes.textParts).map { ["\"\(truncate($0, maxLen: 40))\""] } ?? []))
        .joined(separator: " ")
    if allowPress, let target = nearestAccepting(element, maxLevels: 2, parent: axParent, accepts: acceptsPress) {
        let beforeRead = try before ?? traverseApp(pid: pid, onlyVisibleElements: onlyVisible)
        if let note = try clickAfterPress(axPress(target), ref: id, pid: pid) {
            plan.pressed = true
            plan.before = beforeRead
            plan.note = note
            return plan
        }
    }
    if let frame = currentFrame(element) { plan.point = CGPoint(x: frame.midX, y: frame.midY) }
    return plan
}

/// What a click call turned out to be, once its target was found and, when it could be, pressed.
struct ResolvedClick {
    /// AXPress did it: there is nothing left to click.
    var pressed = false
    /// Where to click with the mouse; nil when `pressed`.
    var point: CGPoint?
    /// The element a mouse click aims at, when the call named one.
    var ref: String?
    /// For the summary: "ax-press" or "synthetic-click", what was clicked, and a caution if any.
    var method: String?
    var target: String?
    var note: String?
    /// The tree from before the click, when finding or pressing the element read it.
    var before: ResponseData?
    /// The app in front before the press, which can itself bring the target app forward.
    var frontBeforePress: NSRunningApplication?
}

/// Finds what the call wants clicked and, when the element takes it, presses it through accessibility. Posts no
/// mouse event: without a press, `point` says where the caller has to click.
func resolveClick(_ click: ClickArguments, pid: pid_t, options: ActionOptions) async throws -> ResolvedClick {
    var resolved = ResolvedClick()
    // The element to click, when the call names one: by ref, or the one the text search finds
    let targetId: String?
    switch click.target {
    case .ref(let ref):
        targetId = ref
    case .point(let point):
        targetId = nil
        resolved.point = point
        fputs("log: click_and_traverse: click point \(point)\n", stderr)
    case .element(let search, let role):
        let found = try await findClickTarget(
            search: search, role: role, requireUnique: click.requireUniqueMatch, pid: pid, options: options)
        (targetId, resolved.point, resolved.before) = (found.id, found.center, found.read)
    }

    if let targetId {
        let allowPress = !click.doubleClick && !click.rightClick && !click.synthetic
        let (before, onlyVisible) = (resolved.before, options.onlyVisibleElements)
        resolved.frontBeforePress = NSWorkspace.shared.frontmostApplication
        let plan: ClickPlan
        do {
            plan = try await Task { @MainActor in
                try pressOrLocate(
                    pid: pid, id: targetId, allowPress: allowPress, before: before, onlyVisible: onlyVisible)
            }.value
        } catch let error as RefError {
            throw MCPError.invalidParams(error.localizedDescription)
        }
        resolved.target = plan.target
        if plan.pressed {
            resolved.pressed = true
            resolved.point = nil
            resolved.method = "ax-press"
            resolved.note = plan.note
            resolved.before = plan.before
            await settle(options)
            return resolved
        }
        resolved.method = "synthetic-click"
        resolved.point = plan.point ?? resolved.point
        resolved.ref = targetId
    }
    guard resolved.point != nil else {
        throw MCPError.invalidParams(RefError.noPosition(ref: targetId ?? "").localizedDescription)
    }
    return resolved
}

/// The best match for `search` in a fresh read, with that read.
private func findClickTarget(
    search: String, role: String?, requireUnique: Bool, pid: pid_t, options: ActionOptions
) async throws -> (id: String?, center: CGPoint, read: ResponseData) {
    fputs("log: click_and_traverse: searching for element '\(search)' (role: \(role ?? "any"))\n", stderr)
    let read = try await Task { @MainActor in
        try traverseApp(pid: pid, onlyVisibleElements: options.onlyVisibleElements)
    }.value
    let windowBounds = getWindowBoundsFromTraversal(read) ?? getWindowBoundsFromAPI(pid: pid)
    let enriched = enrichResponseData(
        read, windowBounds: windowBounds, allWindowBounds: getAllWindowBoundsFromTraversal(read))
    let matches = rankElementMatches(enriched.elements, search: search, role: role)

    if requireUnique && matches.count > 1 {
        let candidates = matches.map { match in
            "\(match.text ?? "") [\(match.role)] x:\(match.x!) y:\(match.y!) w:\(match.width!) h:\(match.height!) visible:\(match.in_viewport == true)"
        }.joined(separator: "\n")
        throw MCPError.invalidParams("Ambiguous element: \(matches.count) candidates:\n\(candidates)")
    }
    guard let match = matches.first else {
        let roleHint = role.map { " with role '\($0)'" } ?? ""
        throw MCPError.invalidParams(
            "No visible element matching '\(search)'\(roleHint) found in app (PID \(pid)). Use the traversal file to find available elements."
        )
    }
    let center = CGPoint(x: match.x! + match.width! / 2, y: match.y! + match.height! / 2)
    fputs(
        "log: click_and_traverse: found \(matches.count) match(es) for '\(search)'. Clicking '\(match.text ?? "")' [\(match.role)] at center (\(center.x),\(center.y))\n",
        stderr)
    return (match.id, center, read)
}
