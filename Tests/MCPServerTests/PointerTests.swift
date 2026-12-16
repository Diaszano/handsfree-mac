import CoreGraphics
import Testing

@testable import handsfree_mac

struct PointerTests {
    @Test func test_dragPath_endsOnTargetAndSkipsOrigin() {
        let path = dragPath(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 50), steps: 4)
        #expect(
            path == [CGPoint(x: 25, y: 12.5), CGPoint(x: 50, y: 25), CGPoint(x: 75, y: 37.5), CGPoint(x: 100, y: 50)])
    }

    @Test func test_dragPath_samePointAndBadSteps() {
        let point = CGPoint(x: 7, y: 7)
        #expect(dragPath(from: point, to: point, steps: 3) == [point, point, point])
        #expect(dragPath(from: .zero, to: point, steps: 0) == [point])
    }
}
