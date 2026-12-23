import CoreGraphics
import MCP
import Testing

@testable import handsfree_mac

struct ToolRequestsTests {
    private func message(_ body: () throws -> Void) -> String {
        do {
            try body()
            return ""
        } catch { return "\(error)" }
    }

    @Test func test_requirePid_namesTheTool() {
        #expect(message { _ = try requirePid(nil, for: "scroll") }.contains("Missing required 'pid' for scroll tool"))
        #expect((try? requirePid(7, for: "scroll")) == 7)
    }

    @Test func test_planRefresh_onlyReads() throws {
        let plan = try planRefresh(pid: 42)
        #expect(plan.pid == 42 && !plan.traverseBefore && !plan.hasDiff)
        if case .traverseOnly = plan.action {} else { Issue.record("expected traverseOnly") }
    }

    @Test func test_planHover_movesToTheCenterAndMarksIt() throws {
        let plan = try planHover(["x": 10, "y": 20, "width": 100, "height": 40], pid: 42)
        #expect(plan.lastClickPoint == CGPoint(x: 60, y: 40))
        #expect(plan.traverseBefore && plan.hasDiff)
        if case .input(.move(let point)) = plan.action {
            #expect(point == CGPoint(x: 60, y: 40))
        } else {
            Issue.record("expected a move")
        }
    }

    @Test func test_planDrag_clampsTheDurationAndReadsTheTreeAroundTheDrag() throws {
        let args: [String: Value] = ["fromX": 1, "fromY": 2, "toX": 30, "toY": 40, "duration": 99]
        let plan = try planDrag(args, pid: 42)
        #expect(plan.dragRequest?.from == CGPoint(x: 1, y: 2) && plan.dragRequest?.to == CGPoint(x: 30, y: 40))
        #expect(plan.dragRequest?.duration == 5)
        #expect(plan.lastClickPoint == CGPoint(x: 30, y: 40))
        #expect(!plan.traverseBefore && plan.hasDiff)
    }

    @Test func test_planDrag_missingCoordinateIsAnError() {
        #expect(message { _ = try planDrag(["fromX": 1, "fromY": 2, "toX": 3], pid: 42) }.contains("toY"))
    }

    @Test func test_planScroll_deltaOutOfRangeIsRejectedBeforeTouchingTheApp() {
        let args: [String: Value] = ["x": 1, "y": 1, "deltaY": 5_000_000_000]
        #expect(message { _ = try planScroll(args, pid: 42) }.contains("Scroll delta out of Int32 range"))
    }

    @Test func test_planSetValue_pidIsCheckedBeforeTheValue() {
        #expect(message { _ = try planSetValue([:], pid: nil) }.contains("Missing required 'pid' for set value tool"))
        #expect(message { _ = try planSetValue(["x": 1, "y": 1], pid: 42) }.contains("'value'"))
    }

    @Test func test_planSetValue_byRefAndByPoint() throws {
        let byRef = try planSetValue(["ref": "#e5", "value": "hi"], pid: 42)
        #expect(byRef.axRequest?.ref == "e5" && byRef.lastClickPoint == nil)
        let byPoint = try planSetValue(["x": 3, "y": 4, "value": "hi"], pid: 42)
        #expect(byPoint.axRequest?.point == CGPoint(x: 3, y: 4) && byPoint.lastClickPoint == CGPoint(x: 3, y: 4))
    }

    @Test func test_planSetSelected_defaultsToSelected() throws {
        let plan = try planSetSelected(["ref": "e1"], pid: 42)
        if case .setSelected(let selected)? = plan.axRequest?.operation {
            #expect(selected)
        } else {
            Issue.record("expected setSelected")
        }
    }

    @Test func test_planPressAX_needsRefOrPoint() {
        #expect(message { _ = try planPressAX([:], pid: 42) }.contains("Either 'ref' or both 'x' and 'y'"))
    }

    @Test func test_planMenu_readsThePath() throws {
        #expect(try planMenu(["path": ["File", "Open…"]], pid: 42).menuPath == ["File", "Open…"])
    }

    @MainActor @Test func test_planPressKey_marksModifiers() throws {
        #expect(try planPressKey(["keyName": "Return"], pid: 42).pressedWithModifiers == false)
        let plan = try planPressKey(["keyName": "Return", "modifierFlags": ["Command"]], pid: 42)
        #expect(plan.pressedWithModifiers)
    }

    @MainActor @Test func test_planPressKey_backgroundPostsToTheProcess() throws {
        let plan = try planPressKey(["keyName": "a", "modifierFlags": ["Command"], "background": true], pid: 42)
        #expect(plan.pidKey?.code == 0)
        #expect(plan.pidKey?.flags.contains(.maskCommand) == true)
        #expect(plan.method == "pid-event")
        #expect(!plan.pressedWithModifiers)  // nothing is held globally: there is nothing to release
        #expect(try planPressKey(["keyName": "a"], pid: 42).pidKey == nil)
        #expect(try planPressKey(["keyName": "a", "background": false], pid: 42).pidKey == nil)
    }

    @MainActor @Test func test_planPressKey_backgroundWithAnUnknownKeyIsAnError() {
        #expect(throws: MCPError.self) { try planPressKey(["keyName": "NoSuchKey", "background": true], pid: 42) }
    }

    @MainActor @Test func test_planPressKey_unknownModifierIsAnError() {
        #expect(throws: MCPError.self) { try planPressKey(["keyName": "a", "modifierFlags": ["Hyper"]], pid: 42) }
    }

    @Test func test_planOpen_requiresAnIdentifier() {
        #expect(message { _ = try planOpen([:]) }.contains("identifier"))
    }
}

@MainActor
struct TypePlanTests {
    @Test func test_planType_plainTextGoesByPid() throws {
        let plan = try planType(["text": "hello"], pid: 42)
        #expect(plan.pidText == "hello" && plan.method == "pid-event" && plan.textEntry == nil)
        #expect(plan.additionalActions.isEmpty && !plan.pressedWithModifiers)
    }

    @Test func test_planType_otherCasesEnterThroughTheFrontApp() throws {
        let cases: [[String: Value]] = [
            ["text": "hello", "activate": true], ["text": "hello", "paste": true], ["text": "a\nb"],
            ["text": "hello", "pressKey": "Return"],
        ]
        for args in cases {
            let plan = try planType(args, pid: 42)
            #expect(plan.pidText == nil && plan.method == nil && plan.textEntry?.text == args["text"]?.stringValue)
        }
    }

    @Test func test_planType_chainedKeyCarriesItsModifiers() throws {
        let plan = try planType(["text": "x", "pressKey": "a", "pressKeyModifiers": ["Command"]], pid: 42)
        #expect(plan.additionalActions.count == 1 && plan.pressedWithModifiers)
    }

    @Test func test_planType_badModifierFailsBeforeAnyText() {
        #expect(throws: MCPError.self) {
            try planType(["text": "x", "pressKey": "a", "pressKeyModifiers": ["Hyper"]], pid: 42)
        }
    }

    @Test func test_planType_wrongTypesAndMissingArguments() {
        #expect(throws: MCPError.self) { try planType(["text": "x", "pressKey": 13], pid: 42) }
        #expect(throws: MCPError.self) { try planType([:], pid: 42) }
        #expect(throws: MCPError.self) { try planType(["text": "x"], pid: nil) }
    }
}

@MainActor
struct ClickArgumentsTests {
    @Test func test_parseClick_targetPrecedenceIsRefThenElementThenPoint() throws {
        if case .ref(let ref) = try parseClick(["ref": "#e7", "element": "OK", "x": 1, "y": 2]).target {
            #expect(ref == "e7")
        } else {
            Issue.record("expected ref")
        }
        if case .element(let text, let role) = try parseClick(["element": "OK", "role": "AXButton", "x": 1, "y": 2])
            .target
        {
            #expect(text == "OK" && role == "AXButton")
        } else {
            Issue.record("expected element")
        }
        if case .point(let point) = try parseClick(["x": 10, "y": 20, "width": 100, "height": 40]).target {
            #expect(point == CGPoint(x: 60, y: 40))
        } else {
            Issue.record("expected point")
        }
    }

    @Test func test_parseClick_emptyRefFallsBackToTheNextTarget() throws {
        if case .element = try parseClick(["ref": "", "element": "OK"]).target {
        } else {
            Issue.record("expected element")
        }
    }

    @Test func test_parseClick_noTargetIsAnError() {
        #expect(throws: MCPError.self) { try parseClick([:]) }
        #expect(throws: MCPError.self) { try parseClick(["x": 1]) }
    }

    @Test func test_parseClick_requireUniqueNeedsAnElementSearch() throws {
        #expect(throws: MCPError.self) { try parseClick(["ref": "e1", "requireUniqueMatch": true]) }
        #expect(throws: MCPError.self) { try parseClick(["x": 1, "y": 2, "requireUniqueMatch": true]) }
        #expect(try parseClick(["element": "OK", "requireUniqueMatch": true]).requireUniqueMatch)
    }

    @Test func test_parseClick_chainedArgumentsAreCheckedBeforeAnyPress() {
        #expect(throws: MCPError.self) {
            try parseClick(["x": 1, "y": 2, "pressKey": "a", "pressKeyModifiers": ["Hyper"]])
        }
        #expect(throws: MCPError.self) { try parseClick(["x": 1, "y": 2, "pressKey": 13]) }
        #expect(throws: MCPError.self) { try parseClick(["x": 1, "y": 2, "text": "a", "paste": "yes"]) }
    }

    @Test func test_parseClick_carriesFlagsAndChainedText() throws {
        let click = try parseClick(
            [
                "x": 1, "y": 2, "doubleClick": true, "synthetic": true, "text": "hi", "paste": false,
                "pressKey": "Return",
            ])
        #expect(click.doubleClick && click.synthetic && !click.rightClick)
        #expect(click.text?.text == "hi" && click.text?.paste == false)
        #expect(click.chainedPress != nil && click.chainedPress?.withModifiers == false)
        #expect(try parseClick(["x": 1, "y": 2, "text": ""]).text == nil)
    }
}

struct ScrollByRefTests {
    @Test func test_planScroll_refNeedsNoCoordinates() throws {
        let plan = try planScroll(["ref": "#e9"], pid: 42)
        #expect(plan.axRequest?.ref == "e9" && plan.axRequest?.point == nil)
        #expect(plan.method == "ax-scroll" && plan.hasDiff && plan.traverseBefore)
        if case .scrollToVisible? = plan.axRequest?.operation {} else { Issue.record("expected scrollToVisible") }
    }

    @Test func test_planScroll_withoutRefKeepsTheOldRequirements() {
        func message(_ args: [String: Value]) -> String {
            do {
                _ = try planScroll(args, pid: 42)
                return ""
            } catch { return "\(error)" }
        }
        #expect(message([:]).contains("'x'"))
        #expect(message(["x": 1, "y": 1]).contains("'deltaY'"))
        #expect(message(["ref": ""]).contains("'x'"), "an empty ref is no ref")
    }

    // Typing it would outlast the input guard and stop half-way
    @MainActor @Test func test_longTextWithoutPaste_isRefusedOnlyInTheFrontApp() throws {
        func args(_ count: Int, _ extra: [String: Value]) -> [String: Value] {
            ["text": .string(String(repeating: "a", count: count))].merging(extra) { a, _ in a }
        }
        #expect(throws: MCPError.self) { try planType(args(601, ["paste": false, "activate": true]), pid: 42) }
        #expect(try planType(args(600, ["paste": false, "activate": true]), pid: 42).textEntry != nil)
        #expect(try planType(args(601, ["paste": false]), pid: 42).pidText != nil)
        #expect(try planType(args(601, ["activate": true]), pid: 42).textEntry != nil)
        #expect(throws: MCPError.self) { try parseClick(args(601, ["paste": false, "ref": "e1"])) }
        #expect(try parseClick(args(601, ["ref": "e1"])).text != nil)
    }
}
