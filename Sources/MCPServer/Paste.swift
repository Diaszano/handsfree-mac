import AppKit
import MCP

/// Typing costs about 30 ms per character; above this length the text goes through the clipboard instead.
let pasteThreshold = 200

/// The longest text typed into the app in front: about 18 s, which leaves the input guard's 30 s
/// room for activating the app and reading its tree.
let maxTypedCharacters = 600

/// Refuses, before anything is done, a text that `paste: false` would type for longer than the guard lasts.
func checkTypingLength(_ text: String, paste: Bool?) throws {
    guard !shouldPaste(text: text, requested: paste), text.count > maxTypedCharacters else { return }
    throw MCPError.invalidParams(
        "Typing \(text.count) characters would run past the input limit (max \(maxTypedCharacters) with paste: false). Omit paste, or split the text."
    )
}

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

/// Markers clipboard managers honour (nspasteboard.org): the pasted text may be a password, so it should not
/// be recorded in clipboard history or synced to other devices.
let concealedPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

/// What to put back after a paste, and the pasteboard's change count while it still holds our text.
struct PasteRestore {
    let snapshot: PasteboardSnapshot
    let changeCount: Int
}

/// The target app reads the pasteboard when it handles Command+V, not when the key is posted, so the
/// restore waits this long after the call.
/// shortcut: a fixed wait cannot prove the app pasted, an app frozen for longer pastes the old clipboard; upgrade
/// to checking that the text reached the field if that shows up.
let pasteRestoreDelay = 1.0

/// Pastes still waiting for their restore, so a paste that starts meanwhile keeps the user's content, not ours.
@MainActor private var pendingPastes: [NSPasteboard.Name: PasteRestore] = [:]

/// True while the pasteboard still holds a paste of ours, waiting for the user's content to be put back.
@MainActor
func hasPendingPaste(_ pasteboard: NSPasteboard = .general) -> Bool {
    pendingPastes[pasteboard.name]?.changeCount == pasteboard.changeCount
}

/// Puts the snapshot back, unless something else was copied since our paste: that content is newer and stays.
func restorePasteboard(_ restore: PasteRestore, to pasteboard: NSPasteboard = .general) {
    guard pasteboard.changeCount == restore.changeCount else { return }
    pasteboard.clearContents()
    let items = restore.snapshot.map { contents -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for (type, data) in contents { item.setData(data, forType: type) }
        return item
    }
    if !items.isEmpty { pasteboard.writeObjects(items) }
}

/// Puts the user's content back now, for a server about to close: the restore it scheduled would never run.
@MainActor
func restorePendingPaste(_ pasteboard: NSPasteboard = .general) {
    if let pending = pendingPastes.removeValue(forKey: pasteboard.name) { restorePasteboard(pending, to: pasteboard) }
}

/// For a server whose client left: lets the call still running end (it may be about to press Command+V, and would
/// paste what the user had copied) and the app read the paste, then gives the user's clipboard back.
@MainActor
func finishPendingPaste(
    queue: InputQueue = .shared, pasteboard: NSPasteboard = .general, delay: Double = pasteRestoreDelay
) async {
    await queue.acquire()  // never released: the server is closing
    guard hasPendingPaste(pasteboard) else { return }
    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    restorePendingPaste(pasteboard)
}

/// The input action that enters `text`: typing, or Command+V after putting the text on the pasteboard.
/// A returned restore holds the pasteboard's previous content, for the caller to put back after the action.
@MainActor
func textInputAction(_ text: String, requested: Bool?, pasteboard: NSPasteboard = .general) -> (
    action: InputAction, restore: PasteRestore?
) {
    guard shouldPaste(text: text, requested: requested) else { return (.type(text: text), nil) }
    var snapshot = snapshotPasteboard(pasteboard)
    if let pending = pendingPastes[pasteboard.name], pending.changeCount == pasteboard.changeCount {
        snapshot = pending.snapshot  // the pasteboard still holds an earlier paste of ours
    }
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    pasteboard.setString("", forType: concealedPasteboardType)
    pasteboard.setString("", forType: transientPasteboardType)
    let restore = PasteRestore(snapshot: snapshot, changeCount: pasteboard.changeCount)
    pendingPastes[pasteboard.name] = restore
    return (.press(keyName: resolveKeyName("v"), flags: .maskCommand), restore)
}
