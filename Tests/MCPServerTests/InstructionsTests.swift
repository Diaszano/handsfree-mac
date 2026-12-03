import Testing

@testable import handsfree_mac

struct InstructionsTests {
    @Test func test_instructions_areClientNeutralAndScreenshotOptional() {
        #expect(!serverInstructions.contains("Read tool"))
        #expect(!serverInstructions.contains("Grep/Read"))
        #expect(!serverInstructions.contains("Always check the screenshot"))
        #expect(serverInstructions.contains("screenshot: true"))
        #expect(serverInstructions.contains("content:"))
    }
}
