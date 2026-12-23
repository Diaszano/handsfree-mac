// Adapted from MacosUseSDK (MIT, © 2025 mediar): see LICENSES/MacosUseSDK.txt
import CoreGraphics
import Foundation

struct AppOpenerResult: Codable, Sendable {
    let pid: pid_t
    let appName: String
    let processingTimeSeconds: String
}

/// Mouse and keyboard input posted to the HID stream: it lands in the app in front.
enum InputAction: Sendable {
    case click(point: CGPoint)
    case doubleClick(point: CGPoint)
    case rightClick(point: CGPoint)
    case type(text: String)
    case press(keyName: String, flags: CGEventFlags = [])
    case move(to: CGPoint)
    case scroll(point: CGPoint, deltaY: Int32, deltaX: Int32 = 0)
}

enum PrimaryAction: Sendable {
    case open(identifier: String)
    case input(action: InputAction)
    case traverseOnly
}

struct ActionOptions: Sendable {
    var traverseBefore = false
    var traverseAfter = false
    var onlyVisibleElements = false
    var pidForTraversal: pid_t?
    /// Seconds to wait after the action, for the app to react before the tree is read again (see `settle`).
    var delayAfterAction: Double?
}
