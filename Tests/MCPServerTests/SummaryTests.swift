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
}
