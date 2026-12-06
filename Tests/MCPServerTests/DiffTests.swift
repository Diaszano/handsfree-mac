import MacosUseSDK
import Testing

@testable import handsfree_mac

struct DiffTests {
    private func field(_ text: String, x: Int = 0) -> ElementData {
        element(#"{"role":"AXTextField","text":"\#(text)","x":\#(x),"y":0,"width":100,"height":20}"#)
    }

    @Test func test_diff_textChangeIsModified() {
        let d = diffTraversals(before: response([field("")]), after: response([field("hello")]))
        #expect(d.modified.map(\.after.text) == ["hello"])
        #expect(d.added.isEmpty && d.removed.isEmpty)
    }

    @Test func test_diff_smallMoveSameTextIsNoChange() {
        let d = diffTraversals(before: response([field("a", x: 0)]), after: response([field("a", x: 3)]))
        #expect(d.added.isEmpty && d.removed.isEmpty && d.modified.isEmpty)
    }

    @Test func test_diff_bigMoveIsRemovedPlusAdded() {
        let d = diffTraversals(before: response([field("a", x: 0)]), after: response([field("a", x: 10)]))
        #expect(d.removed.count == 1 && d.added.count == 1 && d.modified.isEmpty)
    }

    @Test func test_diff_nearestWinsAndNoDoubleMatch() {
        let d = diffTraversals(
            before: response([field("a", x: 0)]),
            after: response([field("a", x: 4), field("a", x: 1)]))
        #expect(d.modified.isEmpty && d.removed.isEmpty)
        #expect(d.added.map(\.x) == [4])
    }

    @Test func test_diff_positionlessMatchByText() {
        let ok = element(#"{"role":"AXButton","text":"OK"}"#)
        let d = diffTraversals(before: response([ok]), after: response([ok]))
        #expect(d.added.isEmpty && d.removed.isEmpty && d.modified.isEmpty)
    }

    @Test func test_buildToolResponse_diffsWithoutSDKDiff() {
        let result = ActionResult(
            traversalBefore: response([field("")]),
            traversalAfter: response([
                field("hi"), element(#"{"role":"AXButton","text":"Sent","x":50,"y":50,"width":40,"height":20}"#),
            ]))
        let r = buildToolResponse(result, hasDiff: true)
        #expect(r.diff?.added.map(\.text) == ["Sent"])
        #expect(r.diff?.modified.first?.changes.first?.newValue == "hi")
    }
}
