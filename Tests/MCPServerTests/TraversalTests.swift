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
        #expect(store.assign(pid: 2, elements: [a]) == ["e5"])  // one count for every app
    }

    @MainActor @Test func test_store_idsNeverRepeatAcrossAppsOrEviction() {
        let store = ElementStore(maxPids: 1)
        let a = store.assign(pid: 1, elements: [AXUIElementCreateApplication(201)])
        let b = store.assign(pid: 2, elements: [AXUIElementCreateApplication(202)])  // evicts pid 1
        let c = store.assign(pid: 1, elements: [AXUIElementCreateApplication(203)])
        #expect(Set(a + b + c).count == 3)
        #expect(store.element(pid: 1, id: a[0]) == nil)
    }

    @MainActor @Test func test_store_evictsLeastRecentlyReadPid() {
        let store = ElementStore(maxPids: 8)
        var ids: [Int: String] = [:]
        func read(_ pid: Int) {
            ids[pid] = store.assign(pid: pid_t(pid), elements: [AXUIElementCreateApplication(200)])[0]
        }
        for pid in 1...8 { read(pid) }
        read(1)  // pid 1 is now the most recent, pid 2 the oldest
        read(9)
        #expect(store.element(pid: 2, id: ids[2]!) == nil)
        for pid in [1, 3, 8, 9] { #expect(store.element(pid: pid_t(pid), id: ids[pid]!) != nil) }
    }

    @Test func test_elementAttributes_mapBatchedValuesByPosition() {
        var point = CGPoint(x: 10, y: 20)
        var size = CGSize(width: 30, height: 40)
        let missing = NSNull()  // stands for the error object AX returns for an absent attribute
        let values: [AnyObject] = [
            "AXCheckBox" as NSString, "caixa" as NSString, 1 as NSNumber, "Title" as NSString, "Desc" as NSString,
            "Label" as NSString, "Help" as NSString, AXValueCreate(.cgPoint, &point)!, AXValueCreate(.cgSize, &size)!,
            false as NSNumber, true as NSNumber, missing, true as NSNumber,
        ]
        let attributes = ElementAttributes(values: values)
        #expect(attributes.role == "AXCheckBox" && attributes.roleDescription == "caixa")
        #expect(attributes.textParts == [nil, "Title", "Desc", "Label", "Help"])  // a number is not text
        #expect(attributes.position == point && attributes.size == size)
        #expect(attributes.state == ["disabled", "focused", "checked", "expanded"])
    }

    // Such a number would end the server when the dump line is written
    @Test func test_elementAttributes_dropsUnusableGeometry() {
        var point = CGPoint(x: CGFloat.infinity, y: 0)
        var size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: 40)
        var values = [AnyObject](repeating: NSNull(), count: 13)
        values[7] = AXValueCreate(.cgPoint, &point)!
        values[8] = AXValueCreate(.cgSize, &size)!
        let attributes = ElementAttributes(values: values)
        #expect(attributes.position == nil && attributes.size == nil)
    }

    @Test func test_elementAttributes_wrongCountReadsNothing() {
        #expect(ElementAttributes(values: ["AXButton" as NSString]).role == "AXUnknown")
    }

    @Test func test_stateTokens_valueHasNoExponentAndFewDecimals() {
        #expect(tokens("AXSlider", value: 1_234_567) == ["value:1234567"])
        #expect(tokens("AXSlider", value: 0.5) == ["value:0.5"])
        #expect(tokens("AXSlider", value: 1.0 / 3) == ["value:0.3333"])
    }

    // An Electron app builds its tree about a second after being asked: growth, then two equal reads
    @Test func test_treeSettled() {
        #expect(!treeSettled(counts: [12]))
        #expect(!treeSettled(counts: [12, 12, 12]))  // never grew: only the deadline ends the wait
        #expect(!treeSettled(counts: [12, 13, 189]))  // still growing
        #expect(treeSettled(counts: [12, 13, 189, 189]))
    }

    // macOS grants permissions to the app at the top of the process chain (the terminal, the editor)
    @Test func test_hostApp() {
        let chain = [("zsh", false), ("claude", false), ("WezTerm", true), ("launchd", false)]
        #expect(hostApp(ancestors: chain) == HostApp(name: "WezTerm", isApp: true))
        // No app up the chain (tmux, a daemon): the parent is a clue, not the answer
        #expect(hostApp(ancestors: [("node", false), ("launchd", false)]) == HostApp(name: "node", isApp: false))
        #expect(hostApp(ancestors: []) == HostApp(name: "this process", isApp: false))
    }

    @Test func test_permissionTexts() {
        let wezterm = HostApp(name: "WezTerm", isApp: true)
        let node = HostApp(name: "node", isApp: false)
        #expect(
            TraversalError.accessibilityDenied(app: wezterm).localizedDescription
                == #"Accessibility access is denied for "WezTerm". Grant it in System Settings > Privacy & Security > Accessibility, then restart WezTerm."#
        )
        #expect(
            TraversalError.accessibilityDenied(app: node).localizedDescription
                == #"Accessibility access is denied for the app that started this server (its parent process is "node"). Grant it in System Settings > Privacy & Security > Accessibility, then restart that app."#
        )
        #expect(screenRecordingNote(granted: true, app: wezterm) == nil)
        #expect(
            screenRecordingNote(granted: false, app: wezterm)
                == #"unavailable — Screen Recording is not granted to "WezTerm" (System Settings > Privacy & Security > Screen Recording; restart "WezTerm" afterwards)"#
        )
        #expect(
            screenRecordingNote(granted: false, app: node)
                == #"unavailable — Screen Recording is not granted to the app that started this server (its parent process is "node") (System Settings > Privacy & Security > Screen Recording; restart that app afterwards)"#
        )
    }

    // Bruno's first read already has its 110 positioned elements: only a nearly empty window is worth a wait
    @Test func test_looksUnbuilt() {
        #expect(looksUnbuilt(positioned: 12))
        #expect(!looksUnbuilt(positioned: 110))
    }

    @Test func test_preparedApps_firstTimeOnlyAndBounded() {
        let apps = PreparedApps(maxPids: 2)
        let launched = Date(timeIntervalSince1970: 1)
        #expect(apps.insert(1, launched: launched))
        #expect(!apps.insert(1, launched: launched))
        // the same pid, another app: the system reused the number
        #expect(apps.insert(1, launched: Date(timeIntervalSince1970: 2)))
        #expect(apps.insert(3, launched: nil))
        #expect(apps.insert(1, launched: launched))  // forgotten: only two are kept
        // an app whose switch could not be written is tried again on the next read
        apps.forget(1, launched: launched)
        #expect(apps.insert(1, launched: launched))
    }

    @MainActor @Test func test_traverseApp_pidZeroAndNegativeAreNotApps() {
        // kill(0, 0) and kill(-1, 0) succeed: they address process groups, not an app
        for pid: pid_t in [0, -1] { #expect(throws: TraversalError.self) { try traverseApp(pid: pid) } }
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
