import CoreGraphics
import MacosUseSDK
import Testing

@testable import handsfree_mac

struct BeforeStateTests {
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
}
