import MCP
import Testing

@testable import handsfree_mac

struct SummaryTests {
    private func lines(_ n: Int) -> String {
        (1...n).map { "+ [AXButton] \"b\($0)\"" }.joined(separator: "\n")
    }

    @Test func test_inline_twentyLinesInlined() {
        let out = inlineContent(lines(20))
        #expect(out.count == 21)
        #expect(out[0] == "content:")
        #expect(out[1] == "  + [AXButton] \"b1\"")
    }

    @Test func test_inline_twentyOneLinesNot() {
        #expect(inlineContent(lines(21)).isEmpty)
    }

    @Test func test_inline_emptyNot() {
        #expect(inlineContent("").isEmpty)
    }

    @Test func test_summary_inlineReplacesHintAndVisibleElements() {
        var response = ToolResponse()
        response.diff = EnrichedTraversalDiff(
            added: [
                DiffElementData(
                    role: "AXButton", text: "OK", in_viewport: true, x: 1, y: 2, width: 3, height: 4)
            ],
            removed: [], modified: [])
        let params = CallTool.Parameters(name: "handsfree_click_and_traverse", arguments: nil)
        let short = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt",
            fileSize: 10, fileText: lines(2))
        #expect(short.contains("content:"))
        #expect(!short.contains("hint:"))
        #expect(!short.contains("visible_elements:"))
        let long = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt",
            fileSize: 10, fileText: lines(30))
        #expect(!long.contains("content:"))
        #expect(long.contains("visible_elements:"))
    }

    @Test func test_inline_hugeLinesNotInlined() {
        let huge = "~ [AXTextArea] \"" + String(repeating: "x", count: 5000) + "\""
        #expect(inlineContent(huge).isEmpty)
    }

    @Test func test_flatText_truncatesLongTextChanges() {
        let old = String(repeating: "a", count: 500)
        let new = String(repeating: "b", count: 500)
        var response = ToolResponse()
        let before = DiffElementData(role: "AXTextArea", text: old)
        let after = DiffElementData(role: "AXTextArea", text: new)
        response.diff = EnrichedTraversalDiff(
            added: [], removed: [],
            modified: [
                DiffModifiedElement(
                    before: before, after: after,
                    changes: [
                        DiffAttributeChange(
                            attributeName: "text", addedText: nil, removedText: nil, oldValue: old, newValue: new)
                    ])
            ])
        let flat = buildFlatTextResponse(response)
        #expect(flat.count < 400)
        #expect(flat.contains("..."))
    }

    @Test func test_summary_hasElementCountWithoutHintOrSize() {
        var response = ToolResponse()
        let added = (1...3).map {
            DiffElementData(role: "AXButton", text: "b\($0)", in_viewport: true, x: 1, y: 2, width: 3, height: 4)
        }
        response.diff = EnrichedTraversalDiff(added: added, removed: [], modified: [])
        let params = CallTool.Parameters(name: "handsfree_click_and_traverse", arguments: nil)
        let summary = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt",
            fileSize: 99, fileText: lines(30))
        #expect(summary.contains("elements: 3"))
        #expect(!summary.contains("hint:"))
        #expect(!summary.contains("file_size:"))
    }

    @Test func test_formatElementLine_stateAfterVisible() {
        let e = EnrichedElementData(
            role: "AXCheckBox", text: "Wi-Fi", x: 1, y: 2, width: 3, height: 4, in_viewport: true,
            state: ["disabled", "checked"])
        #expect(formatElementLine(e) == #" [AXCheckBox] "Wi-Fi" x:1 y:2 w:3 h:4 visible disabled checked"#)
    }

    @Test func test_summary_axToolsNameTheRef() {
        func summary(_ tool: String, _ arguments: [String: Value]) -> String {
            let params = CallTool.Parameters(name: tool, arguments: arguments)
            return buildCompactSummary(
                toolName: tool, params: params, toolResponse: ToolResponse(), filepath: "/t/a.txt", fileSize: 1)
        }
        #expect(summary("handsfree_press_ax_and_traverse", ["ref": "#e42"]).contains("summary: AX pressed #e42."))
        #expect(
            summary("handsfree_set_value_and_traverse", ["ref": "e42", "value": "hi"])
                .contains("summary: AX set value 'hi' on #e42."))
        #expect(
            summary("handsfree_set_selected_and_traverse", ["ref": "e42"])
                .contains("summary: AX set selected=true on #e42."))
        #expect(
            summary("handsfree_press_ax_and_traverse", ["x": 1, "y": 2]).contains("AX pressed element at (1,2)."))
    }

    @Test func test_summary_screenshotNoteStandsInForThePath() {
        let params = CallTool.Parameters(name: "handsfree_refresh_traversal", arguments: [:])
        let summary = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: ToolResponse(), filepath: "/t/a.txt", fileSize: 1,
            screenshotNote: "unavailable — why")
        #expect(summary.contains("screenshot: unavailable — why"))
    }

    @Test func test_summary_window() {
        var response = ToolResponse()
        response.windowSummary = #"Window "T": minimized."#
        response.diff = EnrichedTraversalDiff(added: [], removed: [], modified: [])
        response.actionNote = "Asked for 200×100; the app kept 560×482."
        let params = CallTool.Parameters(name: "handsfree_window_and_traverse", arguments: [:])
        let summary = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt", fileSize: 1)
        #expect(summary.contains(#"summary: Window "T": minimized. No changes."#))
        #expect(summary.contains("note: Asked for 200×100"))
    }

    private func menuSummary(_ response: ToolResponse) -> String {
        let params = CallTool.Parameters(name: "handsfree_menu_and_traverse", arguments: [:])
        return buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt", fileSize: 1,
            fileText: response.menuListing ?? "")
    }

    @Test func test_summary_menuPressed() {
        var response = ToolResponse()
        response.menuPath = ["A", "B"]
        response.diff = EnrichedTraversalDiff(added: [], removed: [], modified: [])
        response.actionNote =
            "AXPress returned AXError -25204; it may have taken effect. Check the diff before retrying."
        let summary = menuSummary(response)
        #expect(summary.contains("summary: Menu: A > B. No changes."))
        #expect(summary.contains("note: AXPress returned AXError -25204"))
    }

    @Test func test_summary_menuListed() {
        var response = ToolResponse()
        response.menuPath = ["A"]
        response.menuListing = "x ⌘X\ny ▸"
        let summary = menuSummary(response)
        #expect(summary.contains("summary: Menu: A (2 items)"))
        #expect(summary.contains("x ⌘X") && !summary.contains("elements:"))
        response.menuPath = []
        #expect(menuSummary(response).contains("summary: Menu bar (2 items)"))
    }

    private func clickSummary(_ response: ToolResponse, _ arguments: [String: Value]) -> String {
        let params = CallTool.Parameters(name: "handsfree_click_and_traverse", arguments: arguments)
        return buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt", fileSize: 1)
    }

    @Test func test_summary_axPressWithoutChangeSuggestsSynthetic() {
        var response = ToolResponse()
        response.method = "ax-press"
        response.actionTarget = #"[AXButton] "Abrir""#
        let summary = clickSummary(response, ["ref": "e42"])
        #expect(summary.contains(#"summary: Clicked #e42 [AXButton] "Abrir"."#))
        #expect(summary.contains("method: ax-press"))
        #expect(summary.contains("No change after AXPress. If the click had no effect, repeat with synthetic: true."))
    }

    @Test func test_summary_axPressThatMovedThePageHasNoHint() {
        // The page changed (elements shifted), it is only not listed: "repeat" would click twice
        var response = ToolResponse()
        response.diff = EnrichedTraversalDiff(added: [], removed: [], modified: [])
        response.method = "ax-press"
        response.movedCount = 40
        #expect(!clickSummary(response, ["ref": "e42"]).contains("No change after AXPress"))
    }

    @Test func test_summary_pidTypingWithoutChangeSuggestsActivate() {
        var response = ToolResponse()
        response.method = "pid-event"
        let params = CallTool.Parameters(name: "handsfree_type_and_traverse", arguments: ["text": "hi"])
        let summary = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt", fileSize: 1)
        #expect(summary.contains("method: pid-event"))
        #expect(summary.contains("repeat with activate: true"))
    }

    @Test func test_summary_backgroundKeyWithoutChangeSuggestsRepeatingWithoutIt() {
        var response = ToolResponse()
        response.method = "pid-event"
        let params = CallTool.Parameters(
            name: "handsfree_press_key_and_traverse", arguments: ["keyName": "a", "background": true])
        let summary = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt", fileSize: 1)
        #expect(summary.contains("repeat without background"))
        #expect(!summary.contains("activate: true"))
    }

    @Test func test_summary_axPressWithUnlistedChangesHasNoHint() {
        var response = ToolResponse()
        response.diff = EnrichedTraversalDiff(added: [], removed: [], modified: [])
        response.method = "ax-press"
        response.unlistedStateChanges = 3
        #expect(!clickSummary(response, ["ref": "e42"]).contains("No change after AXPress"))
    }

    @Test func test_summary_axPressWithChangeHasNoHint() {
        var response = stateChangeResponse()
        response.method = "ax-press"
        let summary = clickSummary(response, ["ref": "e42"])
        #expect(summary.contains("method: ax-press") && !summary.contains("No change after AXPress"))
    }

    @Test func test_summary_ambiguousPressShowsTheNoteInsteadOfTheHint() {
        var response = ToolResponse()
        response.method = "ax-press"
        response.actionNote =
            "AXPress returned AXError -25204; it may have taken effect. Check the diff before retrying."
        let summary = clickSummary(response, ["ref": "e42"])
        #expect(summary.contains("AXPress returned AXError -25204; it may have taken effect."))
        #expect(!summary.contains("No change after AXPress"))
    }

    @Test func test_summary_onScreenChangesComeBeforeOffScreenOnes() {
        // Activating an app renames a dozen items of closed menus; the checkbox that was ticked must still show
        let item = DiffElementData(role: "AXMenuItem", text: "Undo")
        let noise = (1...6).map { n in
            DiffModifiedElement(
                before: item, after: item,
                changes: [
                    DiffAttributeChange(
                        attributeName: "text", addedText: nil, removedText: nil, oldValue: "Undo \(n)",
                        newValue: "Redo \(n)")
                ])
        }
        let box = DiffElementData(role: "AXCheckBox", text: "Wi-Fi", in_viewport: true)
        let ticked = DiffModifiedElement(
            before: box, after: box,
            changes: [
                DiffAttributeChange(
                    attributeName: "state", addedText: nil, removedText: nil, oldValue: "unchecked",
                    newValue: "checked")
            ])
        var response = ToolResponse()
        response.diff = EnrichedTraversalDiff(added: [], removed: [], modified: noise + [ticked])
        response.movedCount = 40
        let summary = clickSummary(response, ["x": 1, "y": 2])
        #expect(summary.contains("state: 'unchecked' -> 'checked'"))
        #expect(summary.contains("moved: 40 more elements (not listed)"))
    }

    @Test func test_summary_coordinateClickHasNoMethod() {
        let summary = clickSummary(ToolResponse(), ["x": 1, "y": 2])
        #expect(summary.contains("Clicked at (1,2).") && !summary.contains("method:"))
    }

    @Test func test_formatElementLine_idIsLast() {
        let e = EnrichedElementData(
            role: "AXCheckBox", text: "Wi-Fi", x: 1, y: 2, width: 3, height: 4, in_viewport: true, state: ["checked"],
            id: "e7")
        #expect(formatElementLine(e) == #" [AXCheckBox] "Wi-Fi" x:1 y:2 w:3 h:4 visible checked #e7"#)
    }

    @Test func test_visibleElements_idIsLast() {
        let e = EnrichedElementData(
            role: "AXCheckBox", text: "Wi-Fi", x: 1, y: 2, width: 3, height: 4, in_viewport: true, state: ["checked"],
            id: "e7")
        let lines = buildVisibleElementsSection(elements: [e], label: "visible_elements")
        #expect(lines.contains { $0.hasSuffix(" checked #e7") })
    }

    @Test func test_formatElementLine_noStateIsUnchanged() {
        let e = EnrichedElementData(role: "AXButton", text: "Open", x: 1, y: 2, width: 3, height: 4, in_viewport: true)
        #expect(formatElementLine(e) == #" [AXButton] "Open" x:1 y:2 w:3 h:4 visible"#)
    }

    private func stateChangeResponse() -> ToolResponse {
        var response = ToolResponse()
        let box = DiffElementData(role: "AXCheckBox", text: "Wi-Fi")
        response.diff = EnrichedTraversalDiff(
            added: [], removed: [],
            modified: [
                DiffModifiedElement(
                    before: box, after: box,
                    changes: [
                        DiffAttributeChange(
                            attributeName: "state", addedText: nil, removedText: nil, oldValue: "unchecked",
                            newValue: "checked")
                    ])
            ])
        return response
    }

    @Test func test_flatText_showsStateChange() {
        #expect(
            buildFlatTextResponse(stateChangeResponse())
                .contains(#"~ [AXCheckBox] "Wi-Fi" | state: 'unchecked' -> 'checked'"#))
    }

    @Test func test_summary_listsStateChange() {
        let params = CallTool.Parameters(name: "handsfree_click_and_traverse", arguments: nil)
        let summary = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: stateChangeResponse(), filepath: "/t/a.txt",
            fileSize: 10)
        #expect(summary.contains("text_changes:\n  state: 'unchecked' -> 'checked'"))
    }

    @Test func test_summary_stateChangeDoesNotPushOutTextChanges() {
        var response = stateChangeResponse()
        let state = response.diff!.modified[0]
        let texts = (1...3).map { n in
            DiffModifiedElement(
                before: state.before, after: state.after,
                changes: [
                    DiffAttributeChange(
                        attributeName: "text", addedText: nil, removedText: nil, oldValue: "old\(n)",
                        newValue: "new\(n)")
                ])
        }
        response.diff = EnrichedTraversalDiff(added: [], removed: [], modified: [state] + texts)
        let params = CallTool.Parameters(name: "handsfree_click_and_traverse", arguments: nil)
        let summary = buildCompactSummary(
            toolName: params.name, params: params, toolResponse: response, filepath: "/t/a.txt", fileSize: 10)
        #expect(summary.contains("text_changes:\n  'old1' -> 'new1'\n  'old2' -> 'new2'\n  'old3' -> 'new3'"))
        #expect(!summary.contains("'unchecked' -> 'checked'"))
    }

    @Test func test_visibleElements_showState() {
        let box = EnrichedElementData(
            role: "AXCheckBox", text: "Wi-Fi", x: 1, y: 2, width: 3, height: 4, in_viewport: true, state: ["checked"])
        #expect(
            buildVisibleElementsSection(elements: [box], label: "visible_elements")
                == ["visible_elements:", #"  [AXCheckBox] "Wi-Fi" (1,2 3×4) checked"#])
    }
}
