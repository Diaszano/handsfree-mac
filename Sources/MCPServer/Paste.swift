import AppKit
import MacosUseSDK

/// Typing costs about 30 ms per character; above this length the text goes through the clipboard instead.
let pasteThreshold = 200

func shouldPaste(text: String, requested: Bool?) -> Bool {
    requested ?? (text.count > pasteThreshold)
}

/// Every item of a pasteboard with the data of each of its types, so images and files survive a paste.
typealias PasteboardSnapshot = [[NSPasteboard.PasteboardType: Data]]

func snapshotPasteboard(_ pasteboard: NSPasteboard = .general) -> PasteboardSnapshot {
    (pasteboard.pasteboardItems ?? []).map { item in
        var contents: [NSPasteboard.PasteboardType: Data] = [:]
        for type in item.types { contents[type] = item.data(forType: type) }
        return contents
    }
}

func restorePasteboard(_ snapshot: PasteboardSnapshot, to pasteboard: NSPasteboard = .general) {
    pasteboard.clearContents()
    let items = snapshot.map { contents -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for (type, data) in contents { item.setData(data, forType: type) }
        return item
    }
    if !items.isEmpty { pasteboard.writeObjects(items) }
}

/// The input action that enters `text`: typing, or Command+V after putting the text on the pasteboard.
/// A returned snapshot is the pasteboard's previous content, for the caller to restore after the action.
@MainActor
func textInputAction(_ text: String, requested: Bool?, pasteboard: NSPasteboard = .general) -> (
    action: InputAction, snapshot: PasteboardSnapshot?
) {
    guard shouldPaste(text: text, requested: requested) else { return (.type(text: text), nil) }
    let snapshot = snapshotPasteboard(pasteboard)
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    return (.press(keyName: resolveKeyName("v"), flags: .maskCommand), snapshot)
}
