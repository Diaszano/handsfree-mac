import CoreGraphics
import Foundation

/// True when `text` can be posted straight to the app's process, leaving the app where it is. Not when it is
/// pasted or followed by a key (an app in the background ignores shortcuts and those keys were never measured
/// there), nor with a line break or a tab, which are keys and not characters.
func typesByPid(text: String, paste: Bool?, pressKey: String?, activate: Bool) -> Bool {
    !activate && (pressKey ?? "").isEmpty && !shouldPaste(text: text, requested: paste)
        && !text.contains { $0.isNewline || $0 == "\t" }
}

/// A key-down and a key-up per character, each carrying the character itself, so no keyboard layout is involved.
func typingEvents(for text: String, source: CGEventSource?) -> [CGEvent] {
    text.flatMap { character -> [CGEvent] in
        [true, false].compactMap { down in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return nil }
            event.flags = []  // a modifier the user is holding must not turn the character into a shortcut
            let units = Array(String(character).utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            return event
        }
    }
}

/// A key-down and a key-up of `code`, both carrying `flags`.
func keyEvents(code: CGKeyCode, flags: CGEventFlags, source: CGEventSource?) -> [CGEvent] {
    [true, false].compactMap { down in
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        event?.flags = flags
        return event
    }
}

/// Presses a key in the app's own event queue, like `typeText`: the app is not activated.
/// shortcut: most apps in the background ignore shortcuts (only Chrome took them when measured), and nothing tells
/// whether this one did; the summary's note sends the caller to repeat without `background`.
func pressKey(code: CGKeyCode, flags: CGEventFlags, toPid pid: pid_t) async {
    for event in keyEvents(code: code, flags: flags, source: CGEventSource(stateID: .privateState)) {
        event.postToPid(pid)
        try? await Task.sleep(nanoseconds: 15_000_000)
    }
}

/// Types `text` into the field the app has in focus through the app's own event queue: the app is not
/// activated, and the pointer and the user's keyboard are left alone.
/// shortcut: nothing tells whether the app took the events (a minimized window takes none); the summary's
/// note sends the caller to `activate: true`. Upgrade to reading the focused field back if that is not enough.
func typeText(_ text: String, toPid pid: pid_t) async {
    for event in typingEvents(for: text, source: CGEventSource(stateID: .privateState)) {
        event.postToPid(pid)
        try? await Task.sleep(nanoseconds: 15_000_000)
    }
}
