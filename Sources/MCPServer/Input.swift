// Adapted from MacosUseSDK (MIT, © 2025 mediar): see LICENSES/MacosUseSDK.txt
import CoreGraphics
import Foundation

struct InputError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Key codes of the named keys and, for characters, of the US layout (`resolveKeyName` covers the others).
private let keyCodes: [String: CGKeyCode] = [
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
    "left": 123, "arrowleft": 123, "right": 124, "arrowright": 124, "down": 125, "arrowdown": 125, "up": 126,
    "arrowup": 126, "pageup": 116, "page_up": 116, "pgup": 116, "pagedown": 121, "page_down": 121, "pgdn": 121,
    "home": 115, "end": 119, "forwarddelete": 117, "forward_delete": 117, "fwddelete": 117,
    "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "h": 4, "i": 34, "j": 38, "k": 40, "l": 37, "m": 46,
    "n": 45, "o": 31, "p": 35, "q": 12, "r": 15, "s": 1, "t": 17, "u": 32, "v": 9, "w": 13, "x": 7, "y": 16, "z": 6,
    "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
    "-": 27, "=": 24, "[": 33, "]": 30, "\\": 42, ";": 41, "'": 39, ",": 43, ".": 47, "/": 44, "`": 50,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
    "f11": 103, "f12": 111,
]

/// The key code a key name stands for; any other number is taken as the key code itself ("005").
func keyCode(named name: String) -> CGKeyCode? { keyCodes[name.lowercased()] ?? CGKeyCode(name) }

private func post(_ event: CGEvent?, _ what: String) throws {
    guard let event else { throw InputError(message: "Could not create the \(what) event") }
    event.post(tap: .cghidEventTap)
    usleep(15_000)  // apps drop events that arrive back to back
}

/// Posts a down/up pair per key, looking at `shouldStop` before each pair: never inside one, which would leave the
/// key held.
func postKeys(_ events: [CGEvent], shouldStop: () -> Bool, post: (CGEvent) throws -> Void) throws {
    for (index, event) in events.enumerated() {
        if index.isMultiple(of: 2), shouldStop() { throw InputGuardCancelled() }
        try post(event)
    }
}

/// Posts the action to the HID stream, as hardware would: the pointer moves and the app in front gets it.
@MainActor
func runInput(_ action: InputAction) throws {
    guard let source = CGEventSource(stateID: .hidSystemState) else {
        throw InputError(message: "Could not create the event source")
    }
    func mouse(_ type: CGEventType, _ button: CGMouseButton, at point: CGPoint, clicks: Int64 = 1) throws {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        if clicks > 1 { event?.setIntegerValueField(.mouseEventClickState, value: clicks) }
        try post(event, "mouse")
    }
    switch action {
    case .click(let point):
        try mouse(.leftMouseDown, .left, at: point)
        try mouse(.leftMouseUp, .left, at: point)
    case .doubleClick(let point):
        try mouse(.leftMouseDown, .left, at: point, clicks: 2)
        try mouse(.leftMouseUp, .left, at: point, clicks: 2)
    case .rightClick(let point):
        try mouse(.rightMouseDown, .right, at: point)
        try mouse(.rightMouseUp, .right, at: point)
    case .move(let point):
        try mouse(.mouseMoved, .left, at: point)
    case .scroll(let point, let deltaY, let deltaX):
        try mouse(.mouseMoved, .left, at: point)
        let event = CGEvent(
            scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0)
        event?.location = point
        try post(event, "scroll")
    case .type(let text):
        try postKeys(
            typingEvents(for: text, source: source), shouldStop: { InputGuard.shared.wasCancelled },
            post: { try post($0, "key") })
    case .press(let keyName, let flags):
        guard let code = keyCode(named: keyName) else { throw InputError(message: "Unknown key name: \(keyName)") }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            try post(event, "key")
        }
    }
}
