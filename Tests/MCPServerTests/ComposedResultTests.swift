import Testing

@testable import handsfree_mac

struct ComposedResultTests {
    @Test func test_merge_keepsPrimaryError() {
        let r = mergeComposedResults(
            primary: ActionOutcome(primaryActionError: "click failed"),
            additional: [ActionOutcome(primaryActionError: "type failed")],
            final: ActionOutcome())
        #expect(r.primaryActionError == "click failed")
    }

    @Test func test_merge_surfacesAdditionalError() {
        let r = mergeComposedResults(
            primary: ActionOutcome(),
            additional: [ActionOutcome(), ActionOutcome(primaryActionError: "type failed")],
            final: ActionOutcome(traversalAfterError: "t"))
        #expect(r.primaryActionError == "type failed")
        #expect(r.traversalAfterError == "t")
    }

    @Test func test_merge_keepsBeforeTraversalFromPrimary() {
        let before = response([element(#"{"role":"AXButton","text":"Old"}"#)])
        let r = mergeComposedResults(
            primary: ActionOutcome(traversalBefore: before), additional: [], final: ActionOutcome())
        #expect(r.traversalBefore?.elements.first?.text == "Old")
    }

    @Test func test_merge_takesAfterTraversalFromFinal() {
        let after = response([element(#"{"role":"AXButton","text":"Sent"}"#)])
        let r = mergeComposedResults(
            primary: ActionOutcome(traversalPid: 42),
            additional: [],
            final: ActionOutcome(traversalAfter: after))
        #expect(r.traversalPid == 42)
        #expect(r.traversalAfter?.elements.first?.text == "Sent")
        #expect(r.primaryActionError == nil)
    }
}
