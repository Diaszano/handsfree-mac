import CoreGraphics
import MacosUseSDK
import Testing

@testable import handsfree_mac

struct BeforeStateTests {
    @MainActor @Test func test_runStep_failedOpenReportsOnlyTheOpenError() async {
        var options = ActionOptions()
        options.showAnimation = false
        let outcome = await runStep(.open(identifier: "NoSuchApp-zzz"), options: options, before: false, after: true)
        #expect(outcome.primaryActionError != nil)
        #expect(outcome.traversalAfterError == nil)
    }

    private let window = CGRect(x: 0, y: 0, width: 800, height: 600)

    @Test func test_composedFinalOptions_keepVisibilityAndPid() {
        var options = ActionOptions(onlyVisibleElements: true, pidForTraversal: 42)
        options.delayAfterAction = 3
        let final = composedFinalOptions(from: options)
        #expect(final.traverseAfter && !final.showAnimation)
        #expect(final.onlyVisibleElements)
        #expect(final.pidForTraversal == 42)
    }

    @Test func test_composedStepOptions_keepDelayAndPid() {
        var options = ActionOptions(pidForTraversal: 42)
        options.delayAfterAction = 2
        let step = composedStepOptions(from: options)
        #expect(step.delayAfterAction == 2)
        #expect(step.pidForTraversal == 42)
        #expect(!step.showAnimation)
    }

    @Test func test_searchTraversalValid_whenPointInWindowAndUnmoved() {
        let point = CGPoint(x: 100, y: 100)
        #expect(searchTraversalStillValid(rawPoint: point, adjustedPoint: point, windows: [window]))
    }

    @Test func test_searchTraversalInvalid_whenScrollMovedThePoint() {
        let raw = CGPoint(x: 100, y: 900)
        #expect(!searchTraversalStillValid(rawPoint: raw, adjustedPoint: CGPoint(x: 100, y: 300), windows: [window]))
    }

    @Test func test_searchTraversalInvalid_whenPointWasOutsideEveryWindow() {
        // a failed scroll returns the raw point unchanged, but the content may still have moved
        let raw = CGPoint(x: 100, y: 900)
        #expect(!searchTraversalStillValid(rawPoint: raw, adjustedPoint: raw, windows: [window]))
    }

    @Test func test_scrollStepLines_scalesAndStaysWithinHalfAViewport() {
        #expect(scrollStepLines(distance: 30, viewportHeight: 960) == 1)
        #expect(scrollStepLines(distance: 200, viewportHeight: 960) == 5)
        #expect(scrollStepLines(distance: 5000, viewportHeight: 960) == 12)
        #expect(scrollStepLines(distance: 5000, viewportHeight: 40) == 1)
    }

    // Scrolled-up content first enters the window under the app's toolbar: in the window, but not clickable yet.
    @Test func test_hitIsTarget_rejectsWhatCoversTheTarget() {
        #expect(hitIsTarget(hitText: "LINHA-001", insideTarget: false, targetText: "LINHA-001"))
        // a label inside the button is still the button
        #expect(hitIsTarget(hitText: nil, insideTarget: true, targetText: "LINHA-001"))
        #expect(!hitIsTarget(hitText: "Barra de ferramentas", insideTarget: false, targetText: "LINHA-001"))
        // a small toolbar icon whose frame fits inside the target's rectangle is not part of the target
        #expect(!hitIsTarget(hitText: nil, insideTarget: false, targetText: "LINHA-001"))
    }

    // With no window to scroll, a point off every display cannot be clicked: an error, not a blind click
    @Test func test_isOnADisplay() {
        let displays = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: -3840, y: 0, width: 3840, height: 2160),
        ]
        #expect(isOnADisplay(CGPoint(x: 150, y: 10), displays: displays))
        #expect(isOnADisplay(CGPoint(x: -100, y: 2000), displays: displays))
        #expect(!isOnADisplay(CGPoint(x: 1309, y: 200539), displays: displays))
    }
}
