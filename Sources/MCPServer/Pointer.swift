import CoreGraphics
import Foundation
import MCP

/// Points the pointer passes through on the way to `to`, evenly spaced; the origin itself is not included.
func dragPath(from: CGPoint, to: CGPoint, steps: Int = 20) -> [CGPoint] {
    let count = max(steps, 1)
    return (1...count).map { step in
        let progress = CGFloat(step) / CGFloat(count)
        return CGPoint(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress)
    }
}

/// Presses the left button at `from`, moves to `to` over `duration` seconds and releases.
func dragMouse(from: CGPoint, to: CGPoint, duration: Double) async throws {
    let source = CGEventSource(stateID: .hidSystemState)
    func post(_ type: CGEventType, at point: CGPoint) throws {
        guard
            let event = CGEvent(
                mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        else { throw MCPError.internalError("Could not create the mouse event for the drag") }
        event.post(tap: .cghidEventTap)
    }
    let path = dragPath(from: from, to: to)
    try post(.leftMouseDown, at: from)
    do {
        // Apps start a drag only after the button has been down for a moment
        try await Task.sleep(nanoseconds: 100_000_000)
        for point in path {
            try post(.leftMouseDragged, at: point)
            try await Task.sleep(nanoseconds: UInt64(duration / Double(path.count) * 1_000_000_000))
        }
    } catch {
        try? post(.leftMouseUp, at: to)  // never leave the button held
        throw error
    }
    try post(.leftMouseUp, at: to)
}
