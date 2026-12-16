import Testing

@testable import handsfree_mac

struct InstructionsTests {
    @Test func test_instructions_areClientNeutralAndScreenshotOptional() {
        #expect(!serverInstructions.contains("Read tool"))
        #expect(!serverInstructions.contains("Grep/Read"))
        #expect(!serverInstructions.contains("Always check the screenshot"))
        #expect(serverInstructions.contains("includeScreenshot: true"))
        #expect(serverInstructions.contains("content:"))
    }

    @Test func test_instructions_explainStateTokens() {
        #expect(serverInstructions.contains("h:H visible [state]"))
        for token in ["disabled", "focused", "selected", "checked", "unchecked", "mixed", "expanded", "value:N"] {
            #expect(serverInstructions.contains(token))
        }
        #expect(!serverInstructions.contains("collapsed"))
    }

    @Test func test_instructions_explainMenus() {
        for expected in ["handsfree_menu_and_traverse", "`path`", "in the background"] {
            #expect(serverInstructions.contains(expected), "\(expected)")
        }
    }

    @Test func test_instructions_explainWindowsAndClipboard() {
        for expected in ["handsfree_window_and_traverse", "handsfree_clipboard", "confidential"] {
            #expect(serverInstructions.contains(expected), "\(expected)")
        }
    }

    @Test func test_instructions_explainRefs() {
        for expected in ["#e42", "`ref`", "synthetic: true", "method:", "ax-press"] {
            #expect(serverInstructions.contains(expected), "\(expected)")
        }
    }
}
