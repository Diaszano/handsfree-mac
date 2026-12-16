import AppKit
import MCP

/// A read returns at most this many characters: more would flood the caller's context.
let clipboardReadLimit = 100_000

/// True when the source marked the content as not to be recorded (nspasteboard.org): password managers do.
func isConfidential(types: [NSPasteboard.PasteboardType]) -> Bool {
    types.contains(concealedPasteboardType) || types.contains(transientPasteboardType)
}

func clipboardReadResponse(text: @autoclosure () -> String?, types: [String], confidential: Bool) -> (
    text: String, isError: Bool
) {
    if confidential {
        return (
            "status: error\nerror: The clipboard holds content its source marked as confidential (a password manager does this); it was not read.",
            true
        )
    }
    guard let text = text() else {
        return ("status: success\ntext: none\ntypes: \(types.isEmpty ? "none" : types.joined(separator: ", "))", false)
    }
    var lines = ["status: success", "characters: \(text.count)"]
    if text.count > clipboardReadLimit {
        lines.append("truncated: showing the first \(clipboardReadLimit) of \(text.count) characters")
    }
    return ((lines + ["text:", String(text.prefix(clipboardReadLimit))]).joined(separator: "\n"), false)
}

/// Reads or replaces the clipboard's text. The text goes to the caller only: never to the log or to a file.
@MainActor
func runClipboard(arguments: [String: Value]?, pasteboard: NSPasteboard = .general) async -> (
    text: String, isError: Bool
) {
    switch arguments?["action"]?.stringValue {
    case "read":
        // Our own paste marks the clipboard confidential until it puts the user's content back (about 1 s)
        for _ in 0..<15 where hasPendingPaste(pasteboard) { try? await Task.sleep(nanoseconds: 100_000_000) }
        let types = pasteboard.types ?? []
        return clipboardReadResponse(
            text: pasteboard.string(forType: .string), types: types.map(\.rawValue),
            confidential: isConfidential(types: types))
    case "write":
        guard let text = arguments?["text"]?.stringValue else {
            return ("status: error\nerror: 'write' needs 'text'.", true)
        }
        pasteboard.clearContents()
        if !text.isEmpty, !pasteboard.setString(text, forType: .string) {
            return ("status: error\nerror: The clipboard did not accept the text; it is now empty.", true)
        }
        return (
            "status: success\nsummary: Clipboard set (\(text.count) characters). The previous content was replaced.",
            false
        )
    default:
        return ("status: error\nerror: 'action' must be 'read' or 'write'.", true)
    }
}
