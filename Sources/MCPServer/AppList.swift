import AppKit
import ApplicationServices

struct AppWindowInfo {
    let title: String
    let frame: CGRect
}

struct AppInfo {
    let pid: pid_t
    let name: String
    let bundleID: String?
    let frontmost: Bool
    let windows: [AppWindowInfo]
}

/// One line per app, then one indented line per window, in the dump's coordinate notation.
func formatAppList(_ apps: [AppInfo]) -> String {
    guard !apps.isEmpty else { return "No regular apps running." }
    return apps.flatMap { app -> [String] in
        let header = "pid:\(app.pid) \"\(app.name)\" \(app.bundleID ?? "-")" + (app.frontmost ? " [frontmost]" : "")
        let windows = app.windows.map { window in
            "  window \"\(window.title)\" x:\(Int(window.frame.origin.x)) y:\(Int(window.frame.origin.y)) w:\(Int(window.frame.width)) h:\(Int(window.frame.height))"
        }
        return [header] + windows
    }.joined(separator: "\n")
}

/// Apps with a Dock icon, by name, with their windows. Reads only: nothing is activated or raised.
func collectApps() -> [AppInfo] {
    NSWorkspace.shared.runningApplications
        .filter { $0.activationPolicy == .regular }
        .sorted {
            ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending
        }
        .map { app in
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 1.0)  // an unresponsive app must not stall the whole list
            var windowsRef: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windowsRef)
            let windows = (windowsRef as? [AXUIElement] ?? []).compactMap { window -> AppWindowInfo? in
                guard let frame = currentFrame(window, allowEmpty: true) else { return nil }
                var titleRef: CFTypeRef?
                AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef)
                return AppWindowInfo(title: titleRef as? String ?? "", frame: frame)
            }
            return AppInfo(
                pid: app.processIdentifier, name: app.localizedName ?? "", bundleID: app.bundleIdentifier,
                frontmost: app.isActive, windows: windows)
        }
}
