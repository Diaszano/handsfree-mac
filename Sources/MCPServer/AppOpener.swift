// Adapted from MacosUseSDK (MIT, © 2025 mediar): see LICENSES/MacosUseSDK.txt
import AppKit
import Foundation

enum AppOpenerError: Error, LocalizedError {
    case appNotFound(identifier: String)
    case activationFailed(identifier: String, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .appNotFound(let identifier): return "Application not found for identifier: '\(identifier)'"
        case .activationFailed(let identifier, let underlying):
            return "Failed to open/activate application '\(identifier)': \(underlying.localizedDescription)"
        }
    }
}

/// Opens (or brings to the front) the app named by a `.app` path, a bundle ID or a name found in the system's
/// application folders, and gives its pid. An app already running keeps its pid.
@MainActor
func openApplication(identifier: String) async throws -> AppOpenerResult {
    let start = Date()
    guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw AppOpenerError.appNotFound(identifier: "(empty)")
    }
    let workspace = NSWorkspace.shared
    var found: (url: URL, bundleID: String?)?
    if identifier.hasSuffix(".app"), identifier.contains("/") {
        let url = URL(fileURLWithPath: identifier)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            found = (url, Bundle(url: url)?.bundleIdentifier)
        }
    }
    if found == nil, let url = workspace.urlForApplication(withBundleIdentifier: identifier) {
        found = (url, identifier)
    }
    if found == nil {
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities"]
        let url = folders.lazy.compactMap {
            workspace.urlForApplication(toOpen: URL(fileURLWithPath: "\($0)/\(identifier).app"))
        }.first
        found = url.map { ($0, Bundle(url: $0)?.bundleIdentifier) }
    }
    guard let (url, bundleID) = found else { throw AppOpenerError.appNotFound(identifier: identifier) }

    let bundle = Bundle(url: url)
    let name = bundle?.localizedInfoDictionary?["CFBundleName"] as? String ?? bundle?.bundleIdentifier ?? identifier
    let running: NSRunningApplication?
    if let bundleID {
        running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    } else {
        let target = url.standardizedFileURL
        running = workspace.runningApplications.first {
            $0.bundleURL?.standardizedFileURL == target || $0.executableURL?.standardizedFileURL == target
        }
    }
    func result(_ pid: pid_t) -> AppOpenerResult {
        AppOpenerResult(
            pid: pid, appName: name, processingTimeSeconds: String(format: "%.3f", Date().timeIntervalSince(start)))
    }
    do {
        let opened = try await workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            .processIdentifier
        return result(running?.processIdentifier ?? opened)
    } catch {
        // Already running: the app is there to be read even though it could not be brought forward
        guard let pid = running?.processIdentifier else {
            throw AppOpenerError.activationFailed(identifier: identifier, underlying: error)
        }
        return result(pid)
    }
}
