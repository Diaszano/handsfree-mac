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
}
