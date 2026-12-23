import ApplicationServices
import CoreGraphics
import Foundation
import MCP

/// What one tool call asks for, read from its arguments. Building one changes nothing in any app or the clipboard.
struct CallPlan {
    var action: PrimaryAction = .traverseOnly
    var pid: pid_t?
    /// Read the tree before acting, for the diff.
    var traverseBefore = false
    /// The response is a diff of what the action changed; false for the tools that return the whole tree.
    var hasDiff = false
    /// Where the action lands, for the screenshot's marker.
    var lastClickPoint: CGPoint?
    /// A key was pressed with modifiers: they are released after the call.
    var pressedWithModifiers = false
    var axRequest: AXRequest?
    var windowRequest: WindowRequest?
    var menuPath: [String]?
    var dragRequest: (from: CGPoint, to: CGPoint, duration: Double)?
    /// Text posted straight to the app's process, which stays in the background.
    var pidText: String?
    /// A key posted straight to the app's process, which stays in the background.
    var pidKey: (code: CGKeyCode, flags: CGEventFlags)?
    /// Text the call enters through the front app, typed or pasted. Not yet on the clipboard: `textInputAction`
    /// decides and writes it, once every argument has been checked.
    var textEntry: (text: String, paste: Bool?)?
    /// What the summary's `method:` line says, for the calls that have more than one way to act.
    var method: String?
    /// Steps that follow the primary action, before the final read.
    var additionalActions: [InputAction] = []
}

/// The target app's pid, for a tool that cannot work without it.
func requirePid(_ pid: pid_t?, for tool: String) throws -> pid_t {
    guard let pid else { throw MCPError.invalidParams("Missing required 'pid' for \(tool) tool") }
    return pid
}

func planOpen(_ args: [String: Value]?) throws -> CallPlan {
    let identifier = try getRequiredString(from: args, key: "identifier")
    var plan = CallPlan()
    plan.action = .open(
        identifier: resolveAppIdentifier(
            identifier, running: runningAppNames(), searchDirs: extraAppSearchDirs,
            exists: { FileManager.default.fileExists(atPath: $0) }))
    return plan
}

/// Only reads the tree: nothing before, no diff.
func planRefresh(pid: pid_t?) throws -> CallPlan {
    var plan = CallPlan()
    plan.pid = try requirePid(pid, for: "refresh")
    return plan
}

/// The tools that act and then report what changed.
private func actingPlan(_ action: PrimaryAction, pid: pid_t) -> CallPlan {
    var plan = CallPlan()
    plan.action = action
    plan.pid = pid
    plan.traverseBefore = true
    plan.hasDiff = true
    return plan
}

@MainActor
func planPressKey(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "press key")
    let keyName = try getRequiredString(from: args, key: "keyName")
    let flags = try parseFlags(from: args?["modifierFlags"])
    let resolved = resolveKeyName(keyName)
    if try getOptionalBool(from: args, key: "background") ?? false {
        guard let code = keyCode(named: resolved) else { throw MCPError.invalidParams("Unknown key name: \(keyName)") }
        var plan = actingPlan(.traverseOnly, pid: pid)
        plan.pidKey = (code, flags)
        plan.method = "pid-event"
        return plan
    }
    var plan = actingPlan(.input(action: .press(keyName: resolved, flags: flags)), pid: pid)
    plan.pressedWithModifiers = !flags.isEmpty
    return plan
}

func planScroll(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "scroll")
    // An element to bring into view: accessibility does it, with no wheel and no activation
    if let ref = try getOptionalString(from: args, key: "ref"), !ref.isEmpty {
        var plan = actingPlan(.traverseOnly, pid: pid)
        plan.axRequest = AXRequest(pid: pid, ref: normalizeRef(ref), point: nil, operation: .scrollToVisible)
        plan.method = "ax-scroll"
        return plan
    }
    let x = try getRequiredDouble(from: args, key: "x")
    let y = try getRequiredDouble(from: args, key: "y")
    let deltaY = try getRequiredInt(from: args, key: "deltaY")
    let deltaX = try getOptionalInt(from: args, key: "deltaX") ?? 0
    guard let dy = Int32(exactly: deltaY), let dx = Int32(exactly: deltaX), dy != .min, dx != .min else {
        throw MCPError.invalidParams("Scroll delta out of Int32 range")
    }
    let point = CGPoint(x: x, y: y)
    // A popover or open menu can reach past every window and still be scrollable
    if let message = scrollPointError(point, windows: getAllWindowBoundsFromAPI(pid: pid)),
        hittableRole(appElement: AXUIElementCreateApplication(pid), point: point) == nil
    {
        throw MCPError.invalidParams(message)
    }
    // CGEvent wheels are positive = up/left, the opposite of this tool's contract
    return actingPlan(.input(action: .scroll(point: point, deltaY: -dy, deltaX: -dx)), pid: pid)
}

func planHover(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "hover")
    let point = try hitPoint(from: args)
    // The cursor goes back only after the traversal, so the dump still shows what the hover revealed
    var plan = actingPlan(.input(action: .move(to: point)), pid: pid)
    plan.lastClickPoint = point
    return plan
}

func planDrag(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "drag")
    let from = CGPoint(
        x: try getRequiredDouble(from: args, key: "fromX"), y: try getRequiredDouble(from: args, key: "fromY"))
    let to = CGPoint(
        x: try getRequiredDouble(from: args, key: "toX"), y: try getRequiredDouble(from: args, key: "toY"))
    let duration = clampedSeconds(try getOptionalDouble(from: args, key: "duration"), default: 0.5, in: 0.1...5)
    // The drag itself is posted by the handler after the app is activated; the tree is read around it
    var plan = actingPlan(.traverseOnly, pid: pid)
    plan.traverseBefore = false
    plan.dragRequest = (from, to, duration)
    plan.lastClickPoint = to
    return plan
}

func planWindow(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "window")
    var plan = actingPlan(.traverseOnly, pid: pid)
    plan.windowRequest = try parseWindowRequest(from: args, pid: pid)
    return plan
}

func planMenu(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "menu")
    var plan = actingPlan(.traverseOnly, pid: pid)
    plan.menuPath = try parseMenuPath(args?["path"])
    return plan
}

/// An action done through accessibility alone: set_value, press_ax and set_selected.
private func planAX(_ args: [String: Value]?, pid: pid_t, operation: AXOperation) throws -> CallPlan {
    var plan = actingPlan(.traverseOnly, pid: pid)
    plan.axRequest = try makeAXRequest(from: args, pid: pid, operation: operation)
    plan.lastClickPoint = plan.axRequest?.point
    return plan
}

func planSetValue(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "set value")
    return try planAX(args, pid: pid, operation: .setValue(try getRequiredString(from: args, key: "value")))
}

func planPressAX(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    try planAX(args, pid: try requirePid(pid, for: "AX press"), operation: .press)
}

func planSetSelected(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "set selected")
    return try planAX(
        args, pid: pid, operation: .setSelected(try getOptionalBool(from: args, key: "selected") ?? true))
}

/// The key pressed after a click or typing: `pressKey` with its `pressKeyModifiers`; nil when none was given.
@MainActor
func chainedPress(_ args: [String: Value]?) throws -> (action: InputAction, withModifiers: Bool)? {
    guard let keyName = try getOptionalString(from: args, key: "pressKey"), !keyName.isEmpty else { return nil }
    let flags = try parseFlags(from: args?["pressKeyModifiers"])
    return (.press(keyName: resolveKeyName(keyName), flags: flags), !flags.isEmpty)
}

@MainActor
func planType(_ args: [String: Value]?, pid: pid_t?) throws -> CallPlan {
    let pid = try requirePid(pid, for: "type")
    let text = try getRequiredString(from: args, key: "text")
    let paste = try getOptionalBool(from: args, key: "paste")
    let activate = try getOptionalBool(from: args, key: "activate") ?? false
    let pressKey = try getOptionalString(from: args, key: "pressKey")
    let chained = try chainedPress(args)
    var plan = actingPlan(.traverseOnly, pid: pid)
    if typesByPid(text: text, paste: paste, pressKey: pressKey, activate: activate) {
        plan.pidText = text
        plan.method = "pid-event"
    } else {
        try checkTypingLength(text, paste: paste)
        plan.textEntry = (text, paste)
    }
    if let chained {
        plan.additionalActions = [chained.action]
        plan.pressedWithModifiers = chained.withModifiers
    }
    return plan
}

/// What a click names and chains, read and checked before anything is searched or pressed.
struct ClickArguments {
    enum Target {
        case ref(String)
        case element(text: String, role: String?)
        case point(CGPoint)
    }
    let target: Target
    let requireUniqueMatch: Bool
    let doubleClick: Bool
    let rightClick: Bool
    /// Click with a synthetic mouse event even when the element takes AXPress.
    let synthetic: Bool
    /// Text to enter after the click; `textInputAction` decides typing or pasting later.
    let text: (text: String, paste: Bool?)?
    let chainedPress: (action: InputAction, withModifiers: Bool)?
}

@MainActor
func parseClick(_ args: [String: Value]?) throws -> ClickArguments {
    let requireUnique = try getOptionalBool(from: args, key: "requireUniqueMatch") ?? false
    let doubleClick = try getOptionalBool(from: args, key: "doubleClick") ?? false
    let rightClick = try getOptionalBool(from: args, key: "rightClick") ?? false
    let element = try getOptionalString(from: args, key: "element")
    let role = try getOptionalString(from: args, key: "role")
    let ref = try getOptionalString(from: args, key: "ref").flatMap { $0.isEmpty ? nil : normalizeRef($0) }
    let synthetic = try getOptionalBool(from: args, key: "synthetic") ?? false

    let target: ClickArguments.Target
    if let ref {
        target = .ref(ref)
    } else if let element {
        target = .element(text: element, role: role)
    } else {
        guard try getOptionalDouble(from: args, key: "x") != nil, try getOptionalDouble(from: args, key: "y") != nil
        else {
            throw MCPError.invalidParams("Either 'ref', 'element' or both 'x' and 'y' must be provided for click tool")
        }
        target = .point(try hitPoint(from: args))
    }
    if requireUnique {
        guard case .element = target else {
            throw MCPError.invalidParams("requireUniqueMatch requires element search")
        }
    }

    // Chained text and key: an argument error after the press would invite a retry that presses twice
    var text: (String, Bool?)?
    if let value = try getOptionalString(from: args, key: "text"), !value.isEmpty {
        let paste = try getOptionalBool(from: args, key: "paste")
        try checkTypingLength(value, paste: paste)
        text = (value, paste)
    }
    return ClickArguments(
        target: target, requireUniqueMatch: requireUnique, doubleClick: doubleClick, rightClick: rightClick,
        synthetic: synthetic, text: text, chainedPress: try chainedPress(args))
}
