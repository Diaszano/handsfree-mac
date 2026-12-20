import AppKit

struct RunningAppName {
    let name: String
    let bundleID: String
}

/// Folders `openApplication` does not search when given a bare app name.
let extraAppSearchDirs: [String] = [
    ("~/Applications" as NSString).expandingTildeInPath, "/Applications/Utilities", "/System/Library/CoreServices",
]

/// Turns a bare app name into something `openApplication` can open: the bundle ID of a running app shown under that
/// name (names are localized, e.g. "Editor de Texto"), or the app's path in one of `searchDirs`.
/// Paths, bundle IDs and unknown names are returned unchanged for it to handle.
func resolveAppIdentifier(
    _ identifier: String, running: [RunningAppName], searchDirs: [String], exists: (String) -> Bool
) -> String {
    guard !identifier.contains("/"), !identifier.hasSuffix(".app") else { return identifier }
    if let app = running.first(where: { $0.name.caseInsensitiveCompare(identifier) == .orderedSame }) {
        return app.bundleID
    }
    return searchDirs.map { "\($0)/\(identifier).app" }.first(where: exists) ?? identifier
}

func runningAppNames() -> [RunningAppName] {
    NSWorkspace.shared.runningApplications.compactMap { app in
        guard let name = app.localizedName, let bundleID = app.bundleIdentifier else { return nil }
        return RunningAppName(name: name, bundleID: bundleID)
    }
}
