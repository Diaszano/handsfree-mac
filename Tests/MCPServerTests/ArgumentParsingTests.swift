import CoreGraphics
import MCP
import Testing

@testable import handsfree_mac

struct ArgumentParsingTests {
    @Test func test_hitPoint_centersWhenSizeGiven() throws {
        let args: [String: Value] = ["x": 10, "y": 20, "width": 100, "height": 40]
        #expect(try hitPoint(from: args) == CGPoint(x: 60, y: 40))
    }

    @Test func test_hitPoint_rawWhenNoSize() throws {
        let args: [String: Value] = ["x": "10", "y": 20.0]
        #expect(try hitPoint(from: args) == CGPoint(x: 10, y: 20))
    }

    @Test func test_hitPoint_throwsWithoutY() {
        #expect(throws: MCPError.self) { try hitPoint(from: ["x": 10]) }
    }

    @Test func test_optionalPoint_defaultsToZero() {
        #expect(optionalPoint(from: ["x": 12.7]) == (x: 12, y: 0))
    }

    // Converting such a number to Int ends the process
    @Test(arguments: ["inf", "-inf", "nan", "1e300", 1e300, 2e9] as [Value])
    func test_getOptionalDouble_rejectsUnusableNumbers(value: Value) {
        #expect(throws: MCPError.self) { try getOptionalDouble(from: ["x": value], key: "x") }
        #expect(optionalPoint(from: ["x": value, "y": 5]) == (x: 0, y: 5))
    }

    @Test func test_getOptionalDouble_acceptsScreensOnTheLeft() throws {
        #expect(try getOptionalDouble(from: ["x": -3840], key: "x") == -3840)
    }

    @Test func test_getPid_tellsAbsentFromOutOfRange() throws {
        #expect(try getPid(from: [:]) == nil)
        #expect(try getPid(from: ["pid": 42]) == 42)
        #expect(throws: MCPError.self) { try getPid(from: ["pid": 5_000_000_000]) }
    }

    @Test func test_getOptionalString_absentNullAndString() throws {
        #expect(try getOptionalString(from: [:], key: "k") == nil)
        #expect(try getOptionalString(from: ["k": .null], key: "k") == nil)
        #expect(try getOptionalString(from: ["k": "Return"], key: "k") == "Return")
    }

    @Test func test_getOptionalString_rejectsOtherTypes() {
        #expect(throws: MCPError.self) { try getOptionalString(from: ["k": 13], key: "k") }
        #expect(throws: MCPError.self) { try getOptionalString(from: ["k": true], key: "k") }
    }

    @Test func test_getRequiredInt_rejectsMissing() {
        #expect(throws: MCPError.self) { try getRequiredInt(from: [:], key: "pid") }
    }

    @Test func test_requiredArgTypeError_doesNotSayOptional() {
        do {
            _ = try getRequiredDouble(from: ["x": true], key: "x")
            Issue.record("expected an error")
        } catch {
            #expect(!"\(error)".contains("optional"))
        }
    }

    @Test func test_parseFlags_acceptsKnownAndMissing() throws {
        #expect(try parseFlags(from: ["Command", "shift"]) == [.maskCommand, .maskShift])
        #expect(try parseFlags(from: nil) == [])
    }

    @Test func test_parseFlags_rejectsUnknownModifier() {
        // Ignoring it would press the bare key: q instead of Command+q
        #expect(throws: MCPError.self) { try parseFlags(from: ["Meta"]) }
        #expect(throws: MCPError.self) { try parseFlags(from: "Command") }
    }

    @Test func test_formatElementLine_keepsMultilineTextOnOneLine() {
        let element = EnrichedElementData(
            role: "AXTextArea", text: "one\ntwo", x: 1, y: 2, width: 3, height: 4, in_viewport: true)
        #expect(formatElementLine(element) == #" [AXTextArea] "one\ntwo" x:1 y:2 w:3 h:4 visible"#)
    }

    @Test func test_scrollPointError_onlyWhenOutsideEveryWindow() {
        let windows = [CGRect(x: 0, y: 30, width: 1080, height: 960)]
        #expect(scrollPointError(CGPoint(x: 540, y: 500), windows: windows) == nil)
        #expect(scrollPointError(CGPoint(x: 540, y: 500), windows: []) == nil)
        #expect(
            scrollPointError(CGPoint(x: 549, y: -58), windows: windows)
                == "Scroll point (549,-58) is outside every window of the app. Windows: (0,30 1080×960)")
    }
}
