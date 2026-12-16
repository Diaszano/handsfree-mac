import MCP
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
        let result = ActionOutcome(
            traversalBefore: response([field("")]),
            traversalAfter: response([
                field("hi"), element(#"{"role":"AXButton","text":"Sent","x":50,"y":50,"width":40,"height":20}"#),
            ]))
        let r = buildToolResponse(result, hasDiff: true)
        #expect(r.diff?.added.map(\.text) == ["Sent"])
        #expect(r.diff?.modified.first?.changes.first?.newValue == "hi")
    }

    @Test func test_newlyVisible_ignoresElementsThatOnlyMoved() {
        func el(_ text: String, y: Double, visible: Bool) -> EnrichedElementData {
            EnrichedElementData(role: "AXButton", text: text, x: 10, y: y, width: 75, height: 19, in_viewport: visible)
        }
        let before = [
            el("LINHA-001", y: 100, visible: true), el("LINHA-002", y: 140, visible: true),
            el("LINHA-030", y: 1260, visible: false),
        ]
        let after = [
            el("LINHA-001", y: -300, visible: false), el("LINHA-002", y: -260, visible: false),
            el("LINHA-030", y: 860, visible: true),
        ]
        #expect(newlyVisible(before: before, after: after).compactMap(\.text) == ["LINHA-030"])
    }

    @Test func test_newlyVisible_emptyWhenNothingMoved() {
        let same = [
            EnrichedElementData(role: "AXButton", text: "fim", x: 1, y: 1, width: 5, height: 5, in_viewport: true)
        ]
        #expect(newlyVisible(before: same, after: same).isEmpty)
    }

    @Test func test_newlyVisible_countsDuplicatesAsMultiset() {
        let one = EnrichedElementData(
            role: "AXButton", text: "Comprar", x: 1, y: 1, width: 5, height: 5, in_viewport: true)
        #expect(newlyVisible(before: [one], after: [one, one, one]).count == 2)
    }

    private func el(_ id: String?, _ text: String, x: Double = 0, state: [String] = []) -> ElementData {
        ElementData(role: "AXCheckBox", text: text, x: x, y: 0, width: 100, height: 20, id: id, state: state)
    }

    @Test func test_diff_stateChangeIsModified() {
        let d = diffTraversals(
            before: response([el("e1", "Wi-Fi", state: ["unchecked"])]),
            after: response([el("e1", "Wi-Fi", state: ["checked"])]))
        #expect(d.modified.count == 1 && d.added.isEmpty && d.removed.isEmpty)
    }

    @Test func test_diff_sameIdBigMoveIsModified() {
        // The agent's coordinates for it are stale: the diff must carry the new ones
        let d = diffTraversals(before: response([el("e1", "a", x: 0)]), after: response([el("e1", "a", x: 300)]))
        #expect(d.added.isEmpty && d.removed.isEmpty && d.modified.count == 1)
    }

    @Test func test_diff_gainingAFrameIsAdded() {
        // A menu item exists unplaced while its menu is closed; opening the menu puts it on screen
        let closed = ElementData(role: "AXMenuItem", text: "New Window", id: "e1")
        let open = ElementData(role: "AXMenuItem", text: "New Window", x: 10, y: 36, width: 200, height: 24, id: "e1")
        let d = diffTraversals(before: response([closed]), after: response([open]))
        #expect(d.added.map(\.x) == [10] && d.removed.count == 1 && d.modified.isEmpty)
    }

    @Test func test_diff_sameIdSmallMoveIsNoChange() {
        let d = diffTraversals(before: response([el("e1", "a", x: 0)]), after: response([el("e1", "a", x: 3)]))
        #expect(d.added.isEmpty && d.removed.isEmpty && d.modified.isEmpty)
    }

    @Test func test_buildToolResponse_movedElementCarriesNewFrame() {
        let result = ActionOutcome(
            traversalBefore: response([el("e1", "a", x: 0)]), traversalAfter: response([el("e1", "a", x: 300)]))
        let response = buildToolResponse(result, hasDiff: true)
        let changes = response.diff?.modified.first?.changes ?? []
        #expect(changes.map(\.attributeName) == ["frame"])
        #expect(changes.first?.oldValue == "x:0 y:0 w:100 h:20" && changes.first?.newValue == "x:300 y:0 w:100 h:20")
        #expect(
            buildFlatTextResponse(response)
                .contains(#"~ [AXCheckBox] "a" #e1 | frame: 'x:0 y:0 w:100 h:20' -> 'x:300 y:0 w:100 h:20'"#))
        let params = CallTool.Parameters(name: "handsfree_click_and_traverse", arguments: nil)
        let summary = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt", fileSize: 1)
        #expect(!summary.contains("text_changes:"))  // a move is not a text change
    }

    @Test func test_diff_recreatedElementFallsBackToPosition() {
        // The app rebuilt the element (new id) in the same place
        let d = diffTraversals(before: response([el("e1", "a")]), after: response([el("e7", "b")]))
        #expect(d.modified.count == 1 && d.added.isEmpty && d.removed.isEmpty)
    }

    @Test func test_diff_idMatchWinsOverNearerNeighbour() {
        let d = diffTraversals(
            before: response([el("e1", "a", x: 0)]),
            after: response([el("e2", "a", x: 1), el("e1", "a2", x: 200)]))
        #expect(d.modified.map(\.after.text) == ["a2"])
        #expect(d.added.map(\.id) == ["e2"])
    }

    @Test func test_diff_stateChangeWithoutAFrameIsNoise() {
        // Items of closed menus are enabled and disabled as focus moves: hundreds of lines nobody can act on
        func item(_ state: [String]) -> ElementData {
            ElementData(role: "AXMenuItem", text: "Copy", id: "e1", state: state)
        }
        let d = diffTraversals(before: response([item([])]), after: response([item(["disabled"])]))
        #expect(d.modified.isEmpty && d.added.isEmpty && d.removed.isEmpty)
        #expect(d.unlistedStateChanges == 1)  // not listed, but something did change
        let built = buildToolResponse(
            ActionOutcome(traversalBefore: response([item([])]), traversalAfter: response([item(["disabled"])])),
            hasDiff: true)
        #expect(built.unlistedStateChanges == 1)
    }

    @Test func test_buildToolResponse_manyMovesAreCountedNotListed() {
        // Content inserted above shifts a whole page: one line per element would bury the real change
        func page(shift: Double, boxState: String) -> ResponseData {
            response(
                (1...12).map { el("e\($0)", "row\($0)", x: Double($0) * 200 + shift) }
                    + [el("e99", "Wi-Fi", x: 9000 + shift, state: [boxState])])
        }
        let result = ActionOutcome(
            traversalBefore: page(shift: 0, boxState: "unchecked"), traversalAfter: page(shift: 34, boxState: "checked")
        )
        let built = buildToolResponse(result, hasDiff: true)
        #expect(built.movedCount == 12)
        #expect(built.diff?.modified.map(\.after.text) == ["Wi-Fi"])  // it moved too, but it also changed
        let text = buildFlatTextResponse(built)
        #expect(text.contains("# 12 more elements moved (not listed)"))
    }

    @Test func test_buildToolResponse_fewMovesAreListed() {
        let result = ActionOutcome(
            traversalBefore: response([el("e1", "a", x: 0), el("e2", "b", x: 500)]),
            traversalAfter: response([el("e1", "a", x: 300), el("e2", "b", x: 800)]))
        let built = buildToolResponse(result, hasDiff: true)
        #expect(built.movedCount == nil && built.diff?.modified.count == 2)
    }

    @Test func test_flatText_diffLinesCarryIds() {
        let result = ActionOutcome(
            traversalBefore: response([el("e1", "Wi-Fi", state: ["unchecked"]), el("e2", "Gone", x: 500)]),
            traversalAfter: response([el("e1", "Wi-Fi", state: ["checked"]), el("e3", "New", x: 900)]))
        let text = buildFlatTextResponse(buildToolResponse(result, hasDiff: true))
        #expect(text.contains(#"~ [AXCheckBox] "Wi-Fi" #e1 | state: 'unchecked' -> 'checked'"#))
        #expect(text.contains(#"+ [AXCheckBox] "New" x:900 y:0 w:100 h:20 #e3"#))
        #expect(text.contains(#"- [AXCheckBox] "Gone" x:500 y:0 w:100 h:20 #e2"#))
    }

    @Test func test_buildToolResponse_reportsStateChange() {
        let result = ActionOutcome(
            traversalBefore: response([el("e1", "Wi-Fi", state: ["unchecked"])]),
            traversalAfter: response([el("e1", "Wi-Fi", state: ["focused", "checked"])]))
        let changes = buildToolResponse(result, hasDiff: true).diff?.modified.first?.changes ?? []
        #expect(changes.map(\.attributeName) == ["state"])
        #expect(changes.first?.oldValue == "unchecked" && changes.first?.newValue == "focused checked")
    }
}
