import MCP
import Testing

@testable import handsfree_mac

struct ScreenshotPolicyTests {
    private let open = "handsfree_open_application_and_traverse"
    private let click = "handsfree_click_and_traverse"

    @Test func test_policy_openCapturesByDefault() {
        #expect(shouldCaptureScreenshot(toolName: open, requested: nil, isError: false))
    }

    @Test func test_policy_clickSkipsByDefault() {
        #expect(!shouldCaptureScreenshot(toolName: click, requested: nil, isError: false))
    }

    @Test func test_policy_errorCaptures() {
        #expect(shouldCaptureScreenshot(toolName: click, requested: nil, isError: true))
    }

    @Test func test_policy_explicitTrueCaptures() {
        #expect(shouldCaptureScreenshot(toolName: click, requested: true, isError: false))
    }

    @Test func test_policy_explicitFalseWins() {
        #expect(!shouldCaptureScreenshot(toolName: open, requested: false, isError: true))
    }

    @Test func test_policy_inlineCapturesEvenWhenNotRequested() {
        #expect(shouldCaptureScreenshot(toolName: click, requested: nil, isError: false, inline: true))
        #expect(shouldCaptureScreenshot(toolName: click, requested: false, isError: false, inline: true))
    }

    @Test func test_commonProperties_exposeInlineScreenshot() {
        let properties = withCommonProperties(.object([:])).objectValue?["properties"]?.objectValue
        #expect(properties?["inlineScreenshot"] != nil)
    }

    @Test func test_withCommonProperties_addsScreenshotKeepsRequired() {
        let schema: Value = .object([
            "type": .string("object"),
            "properties": .object(["pid": .object(["type": .string("number")])]),
            "required": .array([.string("pid")]),
        ])
        let merged = withCommonProperties(schema).objectValue
        let properties = merged?["properties"]?.objectValue
        #expect(properties?["pid"] != nil)
        #expect(properties?["includeScreenshot"] != nil)
        #expect(merged?["required"]?.arrayValue?.compactMap(\.stringValue) == ["pid"])
    }

    @Test func test_withCommonProperties_keepsExistingKeys() {
        let custom: Value = .object(["type": .string("string")])
        let schema: Value = .object(["properties": .object(["includeScreenshot": custom])])
        let properties = withCommonProperties(schema).objectValue?["properties"]?.objectValue
        #expect(properties?["includeScreenshot"] == custom)
    }

    @Test func test_commonProperties_exposeVisibilityAndDelay() {
        let properties = withCommonProperties(.object([:])).objectValue?["properties"]?.objectValue
        #expect(properties?["includeScreenshot"] != nil)
        #expect(properties?["onlyVisibleElements"] != nil)
        #expect(properties?["delayAfterAction"] != nil)
    }
}
