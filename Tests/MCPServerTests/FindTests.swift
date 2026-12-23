import MCP
import Testing

@testable import handsfree_mac

struct FindTests {
    private func element(_ role: String, _ text: String?, id: String) -> EnrichedElementData {
        EnrichedElementData(
            role: role, text: text, x: 10, y: 10, width: 20, height: 20, in_viewport: true, state: [], id: id)
    }

    private let elements: [EnrichedElementData] = [
        EnrichedElementData(
            role: "AXButton (botão)", text: "Format", x: 1, y: 1, width: 5, height: 5, in_viewport: true, state: [],
            id: "e1"),
        EnrichedElementData(
            role: "AXMenuItem", text: "Format Text", x: 1, y: 1, width: 5, height: 5, in_viewport: true, state: [],
            id: "e2"),
        EnrichedElementData(
            role: "AXButton", text: "Save", x: 1, y: 1, width: 5, height: 5, in_viewport: true, state: [], id: "e3"),
    ]

    @Test func test_text_matchesPartsWithoutCase() throws {
        let found = try findLines(in: elements, text: "format", role: nil, limit: 10)
        #expect(found.total == 2)
        #expect(found.lines.first?.contains("#e1") == true)  // exact text first
    }

    @Test func test_role_matchesThePrefixOfTheRoleDescription() throws {
        let found = try findLines(in: elements, text: nil, role: "AXButton", limit: 10)
        #expect(found.total == 2)
    }

    @Test func test_textAndRole_bothApply() throws {
        let found = try findLines(in: elements, text: "format", role: "AXMenuItem", limit: 10)
        #expect(found.total == 1)
        #expect(found.lines.first?.hasSuffix("#e2") == true)
    }

    @Test func test_limit_cutsTheLinesButNotTheTotal() throws {
        let found = try findLines(in: elements, text: "format", role: nil, limit: 1)
        #expect(found.lines.count == 1)
        #expect(found.total == 2)
    }

    @Test func test_noFilter_isAnError() {
        #expect(throws: MCPError.self) { try findLines(in: elements, text: nil, role: nil, limit: 10) }
    }

    @Test func test_emptyText_countsAsMissing() {
        #expect(throws: MCPError.self) { try findLines(in: elements, text: "", role: "", limit: 10) }
        #expect((try? findLines(in: elements, text: "", role: "AXButton", limit: 10))?.total == 2)
    }

    @Test func test_response_countsAndHints() {
        #expect(findResponseText(lines: ["a", "b"], total: 5) == "found: 2 of 5\na\nb")
        #expect(findResponseText(lines: [], total: 0).contains("onlyVisible: false"))
    }

    @Test func test_runFind_saysThePidIsOutOfRange() async {
        do {
            _ = try await runFind(arguments: ["pid": 5_000_000_000, "text": "x"])
            Issue.record("expected an error")
        } catch {
            #expect("\(error)".contains("out of range"))
        }
    }
}
