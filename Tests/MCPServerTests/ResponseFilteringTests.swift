import Foundation
import Testing

@testable import handsfree_mac

/// An element from literal JSON, the notation the fixtures were written in.
func element(_ json: String) -> ElementData {
    // swiftlint:disable:next force_try force_cast
    let fields = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    func number(_ key: String) -> Double? { (fields[key] as? NSNumber)?.doubleValue }
    return ElementData(
        role: fields["role"] as? String ?? "", text: fields["text"] as? String, x: number("x"), y: number("y"),
        width: number("width"), height: number("height"))
}

func response(_ elements: [ElementData]) -> ResponseData {
    ResponseData(app_name: "T", elements: elements, stats: Statistics(), processing_time_seconds: "0")
}

struct ResponseFilteringTests {
    @Test func test_findTextForElement_usesChildTextInsideBounds() {
        let row = element(#"{"role":"AXRow","x":0,"y":0,"width":100,"height":20}"#)
        let child = element(#"{"role":"AXStaticText","text":"Inbox","x":5,"y":5,"width":40,"height":10}"#)
        #expect(findTextForElement(row, in: response([row, child])) == "Inbox")
    }

    @Test func test_isStructuralNoise_keepsRowsWithText() {
        #expect(isStructuralNoise("AXRow", text: nil))
        #expect(!isStructuralNoise("AXRow", text: "Inbox"))
        #expect(!isStructuralNoise("AXButton", text: nil))
    }

    @Test func test_buildToolResponse_dropsScrollBarAndCoordinateOnlyChanges() throws {
        let scrollBar = element(#"{"role":"AXScrollBar","x":0,"y":0,"width":10,"height":100}"#)
        let ok = element(#"{"role":"AXButton","text":"OK","x":20,"y":20,"width":40,"height":20}"#)
        let movedBefore = element(#"{"role":"AXButton","text":"Move","x":0,"y":50,"width":40,"height":20}"#)
        let movedAfter = element(#"{"role":"AXButton","text":"Move","x":5,"y":50,"width":40,"height":20}"#)
        let result = ActionOutcome(
            traversalBefore: response([movedBefore]),
            traversalAfter: response([scrollBar, ok, movedAfter]))
        let toolResponse = buildToolResponse(result, hasDiff: true)
        #expect(toolResponse.diff?.added.map(\.text) == ["OK"])
        #expect(toolResponse.diff?.modified.isEmpty == true)
    }

    @Test func test_onScreenOnly_keepsWindowContentAndMenus() {
        let elements = [
            EnrichedElementData(role: "AXButton", text: "in", x: 10, y: 10, width: 5, height: 5, in_viewport: true),
            EnrichedElementData(
                role: "AXButton", text: "below", x: 10, y: 5000, width: 5, height: 5, in_viewport: false),
            EnrichedElementData(
                role: "AXMenuBarItem", text: "File", x: 40, y: 0, width: 30, height: 24, in_viewport: false),
            EnrichedElementData(role: "AXStaticText", text: "no frame", in_viewport: nil),
        ]
        #expect(onScreenOnly(elements).compactMap(\.text) == ["in", "File"])
    }

    // An app without windows (Dock, menu bar extras) gives no viewport to judge by: keep the dump whole.
    @Test func test_onScreenOnly_keepsEverythingWhenTheAppHasNoWindows() {
        let elements = [
            EnrichedElementData(role: "AXDockItem", text: "Finder", x: 10, y: 900, width: 50, height: 50),
            EnrichedElementData(role: "AXList", text: "dock", x: 0, y: 900, width: 800, height: 60),
        ]
        #expect(onScreenOnly(elements).count == 2)
    }

    @Test func test_sheetBounds_fromTraversal() {
        let sheet = ElementData(role: "AXSheet (sheet)", text: nil, x: 10, y: 20, width: 300, height: 200)
        let button = ElementData(role: "AXButton", text: "OK", x: 15, y: 25, width: 50, height: 20)
        #expect(sheetBounds(in: response([button, sheet])) == CGRect(x: 10, y: 20, width: 300, height: 200))
        #expect(sheetBounds(in: response([button])) == nil)
        #expect(sheetBounds(in: nil) == nil)
    }

    @Test func test_sheetBounds_ignoresSheetWithoutFrame() {
        #expect(sheetBounds(in: response([ElementData(role: "AXSheet", text: nil, x: 10, y: 20)])) == nil)
    }
}
