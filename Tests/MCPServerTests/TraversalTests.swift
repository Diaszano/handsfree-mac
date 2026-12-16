import ApplicationServices
import Testing

@testable import handsfree_mac

struct TraversalTests {
    @Test func test_displayRole() {
        #expect(displayRole(role: "AXButton", roleDescription: "botão") == "AXButton (botão)")
        #expect(displayRole(role: "AXButton", roleDescription: "Button") == "AXButton")
        #expect(displayRole(role: "AXButton", roleDescription: nil) == "AXButton")
        #expect(displayRole(role: "AXButton", roleDescription: "") == "AXButton")
    }

    @Test func test_combinedText() {
        #expect(combinedText(["  ", nil, "Open", "file "]) == "Open file")
        #expect(combinedText([nil, " \n"]) == nil)
    }

    private func tokens(
        _ role: String, enabled: Bool? = nil, focused: Bool? = nil, selected: Bool? = nil, expanded: Bool? = nil,
        value: Double? = nil
    ) -> [String] {
        stateTokens(
            role: role, enabled: enabled, focused: focused, selected: selected, expanded: expanded, value: value)
    }

    @Test func test_stateTokens_defaultsPrintNothing() {
        #expect(tokens("AXButton", enabled: true, focused: false, selected: false).isEmpty)
        #expect(tokens("AXButton").isEmpty)
    }

    @Test func test_stateTokens_orderAndCheckbox() {
        #expect(
            tokens("AXCheckBox", enabled: false, focused: true, selected: true, expanded: false, value: 1)
                == ["disabled", "focused", "selected", "checked"])
        #expect(tokens("AXRadioButton", enabled: true, expanded: true, value: 0) == ["unchecked", "expanded"])
        #expect(tokens("AXSwitch", value: 2) == ["mixed"])
    }

    @Test func test_stateTokens_collapsedIsTheDefault() {
        // Apps answer AXExpanded = false for nearly every element (755 of 857 in a Safari window)
        #expect(tokens("AXDisclosureTriangle", expanded: false).isEmpty)
        #expect(tokens("AXDisclosureTriangle", expanded: true) == ["expanded"])
    }

    @Test func test_stateTokens_numericValue() {
        #expect(tokens("AXSlider", value: 0.5) == ["value:0.5"])
        #expect(tokens("AXSlider", value: 40) == ["value:40"])
        #expect(tokens("AXSlider", value: .nan).isEmpty)
        #expect(tokens("AXSlider", value: .infinity).isEmpty)
    }

    @MainActor @Test func test_store_idsStableAcrossReads() {
        let store = ElementStore()
        let a = AXUIElementCreateApplication(101)
        let b = AXUIElementCreateApplication(102)
        let c = AXUIElementCreateApplication(103)
        #expect(store.assign(pid: 1, elements: [a, b]) == ["e1", "e2"])
        #expect(store.assign(pid: 1, elements: [AXUIElementCreateApplication(102), c]) == ["e2", "e3"])
        #expect(store.element(pid: 1, id: "e1") == nil)  // only the last read is kept
        #expect(store.assign(pid: 1, elements: [a]) == ["e4"])  // gone and back: a new id, never reused
        #expect(store.assign(pid: 2, elements: [a]) == ["e1"])  // counted per PID
    }

    @MainActor @Test func test_store_evictsOldestPid() {
        let store = ElementStore(maxPids: 8)
        for pid in 1...9 { _ = store.assign(pid: pid_t(pid), elements: [AXUIElementCreateApplication(200)]) }
        #expect(store.element(pid: 1, id: "e1") == nil)
        #expect(store.element(pid: 9, id: "e1") != nil)
    }

    @MainActor @Test func test_traverseApp_unknownPidThrowsAppNotFound() {
        #expect(throws: TraversalError.self) { try traverseApp(pid: 2_000_000_000) }
        do { _ = try traverseApp(pid: 2_000_000_000) } catch {
            #expect(error.localizedDescription == "No running application found with PID 2000000000.")
        }
    }

    @Test func test_elementData_initDefaults() {
        let e = ElementData(role: "AXButton", text: "Open", x: 1, y: 2, width: 3, height: 4)
        #expect(e.id == nil && e.state.isEmpty)
    }
}
