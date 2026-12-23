import AppKit
import CoreGraphics
import Foundation
import MCP

/// Error thrown when a call must stop: `InputGuard.cancelReason` says why.
struct InputGuardCancelled: Error, LocalizedError {
    var errorDescription: String? { "Automation cancelled" }
}

enum CancelReason {
    case escPressed
    /// The watchdog gave the input back to the user while the call was still running.
    case timedOut
}

/// What the overlay says the call is doing.
func guardMessage(tool: String, arguments: [String: Value]?) -> String {
    switch tool {
    case openAppTool.name:
        let id = arguments?["identifier"]?.stringValue ?? "app"
        return "Opening \(id)…"
    case clickTool.name:
        return "Clicking in app…"
    case typeTool.name:
        return "Typing in app…"
    case pressKeyTool.name:
        let key = arguments?["keyName"]?.stringValue ?? "key"
        return "Pressing \(key)…"
    case scrollTool.name:
        return "Scrolling in app…"
    case setValueTool.name:
        return "Setting AX value in app…"
    case pressAXTool.name:
        return "AX-pressing element in app…"
    case setSelectedTool.name:
        return "AX-selecting element in app…"
    case menuTool.name:
        return "Choosing a menu item…"
    case dragTool.name:
        return "Dragging in app…"
    case hoverTool.name:
        return "Hovering in app…"
    default:
        return "Automating…"
    }
}

/// What a stopped call answers.
func cancelMessage(tool: String, reason: CancelReason) -> String {
    switch reason {
    case .escPressed: return "Cancelled: user pressed Esc to abort '\(tool)'."
    case .timedOut:
        return
            "Stopped: '\(tool)' ran past the 30 s input limit. Part of the action may have been done: read the app before retrying."
    }
}

/// Blocks user keyboard/mouse input during MCP automation and shows a floating overlay.
/// Press Esc (plain, no modifiers) to cancel and immediately release.
///
/// Usage:
///   InputGuard.shared.engage(message: "Clicking in Safari…") // " — press Esc to cancel" is appended when the tap is active
///   // … perform automation …
///   InputGuard.shared.disengage()
///
/// The guard automatically disengages after `watchdogTimeout` seconds to prevent lockout, and stops the call: what
/// it still posted would mix with what the user types.
final class InputGuard: @unchecked Sendable {
    static let shared = InputGuard()

    // MARK: - Configuration
    /// Maximum seconds the guard stays engaged before auto-releasing (safety net).
    var watchdogTimeout: TimeInterval = 30

    // MARK: - State
    // Everything below is shared by the handler, the main thread, the tap thread and the watchdog queue:
    // read and write it only while holding `lock`.
    private var eventTap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var watchdogTimer: DispatchSourceTimer?
    private let lock = NSLock()
    private var _engaged = false
    /// Counts engagements, so work started for one (tap thread, watchdog) can tell it has been superseded.
    private var generation = 0
    private var _cancelReason: CancelReason?

    /// Why the current automation must stop, nil while it may go on.
    /// Reset each time `engage()` is called.
    var cancelReason: CancelReason? {
        lock.lock()
        defer { lock.unlock() }
        return _cancelReason
    }

    var wasCancelled: Bool { cancelReason != nil }

    /// Throws if the automation must stop. Call this between automation steps.
    func throwIfCancelled() throws {
        if wasCancelled { throw InputGuardCancelled() }
    }

    /// The reason that stands after `new` arrives from the engagement `startedFor`: the first one wins, and one
    /// from an engagement that is over changes nothing.
    static func reasonAfter(
        _ current: CancelReason?, new: CancelReason, engaged: Bool, generation: Int, startedFor: Int
    ) -> CancelReason? {
        current ?? (tapStillWanted(engaged: engaged, generation: generation, startedFor: startedFor) ? new : nil)
    }

    // MARK: - Overlay
    private var overlayWindows: [NSWindow] = []

    /// Offer Esc only when the tap exists to catch it.
    static func overlayMessage(_ base: String, tapActive: Bool) -> String {
        tapActive ? "\(base) — press Esc to cancel" : base
    }

    // MARK: - Engage / Disengage

    /// Start blocking user input and show the overlay banner.
    /// Blocks until the event tap is active and the overlay is shown.
    func engage(message: String = "AI is controlling your computer") {
        lock.lock()
        guard !_engaged else {
            lock.unlock()
            return
        }
        _engaged = true
        _cancelReason = nil
        generation += 1
        let startedFor = generation
        lock.unlock()

        fputs("log: InputGuard: engaging — \(message)\n", stderr)

        // The overlay is AppKit, so it is built on the main thread; the tap runs on its own (see createEventTap).
        if Thread.isMainThread {
            createEventTap(startedFor: startedFor)
            buildAndShowOverlay(message: Self.overlayMessage(message, tapActive: currentTap() != nil))
        } else {
            DispatchQueue.main.sync {
                self.createEventTap(startedFor: startedFor)
                self.buildAndShowOverlay(message: Self.overlayMessage(message, tapActive: self.currentTap() != nil))
            }
        }

        // Start watchdog timer
        startWatchdog(startedFor: startedFor)

        fputs(
            "log: InputGuard: engaged — tap \(currentTap() != nil ? "active" : "unavailable, input not blocked"), overlay visible\n",
            stderr)
    }

    /// Stop blocking user input and hide the overlay. With `startedFor`, only if that engagement is still the current
    /// one: a timer or an Esc that arrives late must not end the next call's.
    func disengage(startedFor: Int? = nil) {
        lock.lock()
        guard
            Self.tapStillWanted(
                engaged: _engaged, generation: generation, startedFor: startedFor ?? generation)
        else {
            lock.unlock()
            return
        }
        _engaged = false
        // Taken in the same critical section that ends the engagement, so a tap or timer set up for the next
        // engagement is never torn down by this one.
        let tap = eventTap
        let loop = tapRunLoop
        let timer = watchdogTimer
        eventTap = nil
        tapRunLoop = nil
        watchdogTimer = nil
        lock.unlock()

        fputs("log: InputGuard: disengaging\n", stderr)

        // Safe from the tap's own callback (the Esc path): stopping the run loop ends the thread once it returns.
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let loop { CFRunLoopStop(loop) }
        timer?.cancel()
        hideOverlay()
    }

    // MARK: - CGEventTap

    /// True for events this process posted. Hardware events carry PID 0, other apps' events their own PID.
    static func isOwnEvent(sourcePID: Int64, ownPID: Int32) -> Bool {
        sourcePID == Int64(ownPID)
    }

    /// True while the engagement that started a tap thread or watchdog is still the current one.
    static func tapStillWanted(engaged: Bool, generation: Int, startedFor: Int) -> Bool {
        engaged && generation == startedFor
    }

    private func currentTap() -> CFMachPort? {
        lock.lock()
        defer { lock.unlock() }
        return eventTap
    }

    /// The tap is served by its own thread: posting input blocks the main thread (usleep between posted events), and a
    /// tap waiting on a blocked run loop is disabled by the system and cannot see Esc until the action ends.
    private func createEventTap(startedFor: Int) {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            // Build mask incrementally to avoid Swift type-checker timeout.
            var mask: CGEventMask = 0
            mask |= (1 << CGEventType.keyDown.rawValue)
            mask |= (1 << CGEventType.keyUp.rawValue)
            mask |= (1 << CGEventType.leftMouseDown.rawValue)
            mask |= (1 << CGEventType.leftMouseUp.rawValue)
            mask |= (1 << CGEventType.rightMouseDown.rawValue)
            mask |= (1 << CGEventType.rightMouseUp.rawValue)
            mask |= (1 << CGEventType.mouseMoved.rawValue)
            mask |= (1 << CGEventType.leftMouseDragged.rawValue)
            mask |= (1 << CGEventType.rightMouseDragged.rawValue)
            mask |= (1 << CGEventType.scrollWheel.rawValue)
            mask |= (1 << CGEventType.flagsChanged.rawValue)

            // kCGHeadInsertEventTap = 0 (Swift overlay doesn't expose the enum case name)
            guard
                let tap = CGEvent.tapCreate(
                    tap: .cghidEventTap,
                    place: CGEventTapPlacement(rawValue: 0)!,
                    options: .defaultTap,
                    eventsOfInterest: mask,
                    callback: inputGuardCallback,
                    userInfo: Unmanaged.passUnretained(self).toOpaque()
                )
            else {
                fputs("error: InputGuard: failed to create CGEventTap (check Accessibility permissions)\n", stderr)
                // keep _engaged so disengage() still removes the overlay
                ready.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            lock.lock()
            let wanted = Self.tapStillWanted(engaged: _engaged, generation: generation, startedFor: startedFor)
            if wanted {
                eventTap = tap
                tapRunLoop = CFRunLoopGetCurrent()
            }
            lock.unlock()
            guard wanted else {
                // The call ended while this thread was starting: nobody is left to destroy the tap
                CFMachPortInvalidate(tap)
                fputs("log: InputGuard: engagement already over, CGEventTap dropped\n", stderr)
                ready.signal()
                return
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "handsfree.input-guard"
        thread.start()
        // engage() reports whether the tap is active, so wait for the thread to say
        _ = ready.wait(timeout: .now() + 1)
    }

    // MARK: - Watchdog

    private func startWatchdog(startedFor: Int) {
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + watchdogTimeout)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            lock.lock()
            let wasRunning = _cancelReason == nil
            _cancelReason = Self.reasonAfter(
                _cancelReason, new: .timedOut, engaged: _engaged, generation: generation, startedFor: startedFor)
            let stops = wasRunning && _cancelReason != nil
            lock.unlock()
            guard stops else { return }
            fputs("warning: InputGuard: watchdog fired after \(watchdogTimeout)s — auto-disengaging\n", stderr)
            disengage(startedFor: startedFor)
        }
        timer.resume()
        lock.lock()
        let wanted = Self.tapStillWanted(engaged: _engaged, generation: generation, startedFor: startedFor)
        if wanted { watchdogTimer = timer }
        lock.unlock()
        if !wanted { timer.cancel() }  // Esc arrived while engaging
    }

    // MARK: - Overlay Window

    private func buildAndShowOverlay(message: String) {
        // Ensure NSApplication is set up (no-op if already initialized)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)  // Don't show in dock or Cmd+Tab

        // The input block covers every screen, so the banner does too
        let frames = NSScreen.screens.map(\.frame)
        let windows = (frames.isEmpty ? [NSRect(x: 0, y: 0, width: 1920, height: 1080)] : frames).map {
            makeOverlayWindow(message: message, screenFrame: $0)
        }
        for old in overlayWindows { old.orderOut(nil) }
        for window in windows { window.orderFrontRegardless() }
        overlayWindows = windows
    }

    /// One full-screen transparent window with the pill centered on it.
    private func makeOverlayWindow(message: String, screenFrame: NSRect) -> NSWindow {
        let window = NSWindow(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = NSColor.black.withAlphaComponent(0.15)
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // Container for the centered pill
        let contentView = NSView(frame: NSRect(origin: .zero, size: screenFrame.size))

        // Centered pill — solid dark background for strong contrast
        let pillWidth: CGFloat = min(720, screenFrame.width * 0.5)
        let pillHeight: CGFloat = 80
        let pillX = (screenFrame.width - pillWidth) / 2
        let pillY = (screenFrame.height - pillHeight) / 2

        let pill = NSView(frame: NSRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight))
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.92).cgColor
        pill.layer?.cornerRadius = pillHeight / 2
        pill.layer?.masksToBounds = true

        // Pulsing orange dot — vertically centered
        let dotSize: CGFloat = 16
        let dotView = NSView(frame: NSRect(x: 28, y: (pillHeight - dotSize) / 2, width: dotSize, height: dotSize))
        dotView.wantsLayer = true
        dotView.layer?.backgroundColor = NSColor.systemOrange.cgColor
        dotView.layer?.cornerRadius = dotSize / 2

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.3
        pulse.duration = 0.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        dotView.layer?.add(pulse, forKey: "pulse")

        // Text label — large white font, single line, vertically centered via intrinsic sizing
        let font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        let label = NSTextField(labelWithString: message)
        label.font = font
        label.textColor = NSColor.white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        // Size to fit the text height, then center vertically in the pill
        label.sizeToFit()
        let labelX: CGFloat = 54
        let labelWidth = pillWidth - labelX - 28
        let labelHeight = label.frame.height
        let labelY = (pillHeight - labelHeight) / 2
        label.frame = NSRect(x: labelX, y: labelY, width: labelWidth, height: labelHeight)

        pill.addSubview(dotView)
        pill.addSubview(label)
        contentView.addSubview(pill)
        window.contentView = contentView
        return window
    }

    private func hideOverlay() {
        DispatchQueue.main.async { [weak self] in
            for window in self?.overlayWindows ?? [] { window.orderOut(nil) }
            self?.overlayWindows = []
        }
    }

    // MARK: - Esc handling

    fileprivate func handleEscPressed() {
        lock.lock()
        // Runs on the tap's own thread: a tap that is no longer the current one belongs to a call that ended
        guard let loop = tapRunLoop, loop === CFRunLoopGetCurrent() else {
            lock.unlock()
            return
        }
        _cancelReason = .escPressed
        let startedFor = generation
        lock.unlock()
        fputs("log: InputGuard: Esc pressed — user cancelled\n", stderr)
        disengage(startedFor: startedFor)
    }

    /// Re-enable the tap if macOS auto-disabled it.
    fileprivate func reEnableTapIfNeeded(type: CGEventType) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = currentTap() {
                CGEvent.tapEnable(tap: tap, enable: true)
                fputs(
                    "warning: InputGuard: re-enabled CGEventTap after system disabled it (\(type == .tapDisabledByTimeout ? "timeout" : "user input"))\n",
                    stderr)
            }
        }
    }
}

// MARK: - C callback (must be a free function)

private func inputGuardCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
    let inputGuard = Unmanaged<InputGuard>.fromOpaque(refcon).takeUnretainedValue()

    // Handle system tap-disable events
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        inputGuard.reEnableTapIfNeeded(type: type)
        return Unmanaged.passUnretained(event)
    }

    // Let our own events through; everything else is the user (or another process) and is blocked.
    if InputGuard.isOwnEvent(sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID), ownPID: getpid()) {
        return Unmanaged.passUnretained(event)
    }

    // Check for plain Esc key (keycode 53, no modifiers)
    if type == .keyDown {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let modifierMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        if keyCode == 53 && flags.isDisjoint(with: modifierMask) {
            inputGuard.handleEscPressed()
            return nil  // Suppress the Esc event
        }
    }

    // Block all other hardware user events
    return nil
}
