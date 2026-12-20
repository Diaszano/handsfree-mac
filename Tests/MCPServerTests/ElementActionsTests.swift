import ApplicationServices
import Testing

@testable import handsfree_mac

struct ElementActionsTests {
    @Test func test_normalizeRef() {
        #expect(normalizeRef("#e42") == "e42" && normalizeRef(" e42 ") == "e42")
    }

    @MainActor @Test func test_resolveRef_unknownIsStale() {
        do {
            _ = try resolveRef(pid: 2_000_000_001, ref: "#e42")
            Issue.record("no throw")
        } catch {
            #expect(
                error.localizedDescription
                    == "ref e42 is not in the last read of PID 2000000001. Read the app again (handsfree_refresh_traversal) and use a ref from that read."
            )
        }
    }

    @MainActor @Test func test_resolveRef_findsStoredElement() throws {
        let element = AXUIElementCreateApplication(301)
        let id = ElementStore.shared.assign(pid: 2_000_000_002, elements: [element])[0]
        #expect(try resolveRef(pid: 2_000_000_002, ref: id) == element)
        // The same id under another app's PID is not that element
        #expect(throws: RefError.self) { try resolveRef(pid: 2_000_000_003, ref: id) }
    }

    @Test func test_isGone() {
        #expect(isGone(.invalidUIElement))
        for error: AXError in [.success, .attributeUnsupported, .cannotComplete, .noValue] { #expect(!isGone(error)) }
    }

    @Test func test_pressFailureMessage() {
        #expect(pressFailureMessage(.pressed, ref: "e42", pid: 7) == nil)
        #expect(
            pressFailureMessage(.ambiguous("AXError -25204"), ref: "e42", pid: 7)
                == "AXPress returned AXError -25204 on ref e42; it may have taken effect. Check the diff before retrying."
        )
        #expect(pressFailureMessage(.unsupported, ref: "e42", pid: 7) == "ref e42 does not accept AXPress.")
        #expect(pressFailureMessage(.stale, ref: "e42", pid: 7)?.contains("is not in the last read of PID 7") == true)
    }

    @Test func test_clickAfterPress_neverClicksAfterAnAmbiguousPress() throws {
        // nil = nothing was pressed, click with the mouse; anything else = the press counts as done
        #expect(try clickAfterPress(.unsupported, ref: "e42", pid: 7) == nil)
        #expect(try clickAfterPress(.pressed, ref: "e42", pid: 7) == .some(nil))
        #expect(
            try clickAfterPress(.ambiguous("AXError -25204"), ref: "e42", pid: 7)
                == .some("AXPress returned AXError -25204; it may have taken effect. Check the diff before retrying."))
        #expect(throws: RefError.self) { try clickAfterPress(.stale, ref: "e42", pid: 7) }
    }

    @Test func test_takesOverInput() {
        // Only a call that posts mouse or keyboard events activates the app, engages the guard and can be cancelled
        #expect(takesOverInput(isRefresh: true, accessibilityOnly: false, pressed: false, chained: false) == false)
        #expect(takesOverInput(isRefresh: false, accessibilityOnly: true, pressed: false, chained: false) == false)
        #expect(takesOverInput(isRefresh: false, accessibilityOnly: false, pressed: true, chained: false) == false)
        #expect(takesOverInput(isRefresh: false, accessibilityOnly: false, pressed: true, chained: true))
        #expect(takesOverInput(isRefresh: false, accessibilityOnly: false, pressed: false, chained: false))
    }

    @Test func test_noPositionMessage() {
        #expect(
            RefError.noPosition(ref: "e42").localizedDescription
                == "ref e42 has no position on screen and does not accept AXPress.")
    }

    @Test func test_nearestAccepting() {
        let parents = [1: 2, 2: 3, 3: 4]  // 1 -> 2 -> 3 -> 4
        func find(_ accepted: Int, _ levels: Int) -> Int? {
            nearestAccepting(1, maxLevels: levels, parent: { parents[$0] }, accepts: { $0 == accepted })
        }
        #expect(find(1, 2) == 1 && find(3, 2) == 3 && find(4, 2) == nil && find(4, 5) == 4)
    }

    @Test func test_classifyPress() {
        #expect(classifyPress(.success) == .pressed)
        for error: AXError in [.actionUnsupported, .notImplemented, .attributeUnsupported] {
            #expect(classifyPress(error) == .unsupported)
        }
        #expect(classifyPress(.invalidUIElement) == .stale)
        #expect(classifyPress(.cannotComplete) == .ambiguous("AXError -25204"))
    }
}

struct WalkBudgetTests {
    // The app's own process is an element that always exists; two distinct ones are enough for the budget
    private func elements(_ count: Int) -> [AXUIElement] {
        (0..<count).map { AXUIElementCreateApplication(pid_t(1000 + $0)) }
    }

    @Test func test_walkBudget_visitsEachElementOnce() {
        let budget = WalkBudget()
        let element = elements(1)[0]
        #expect(budget.visit(element))
        #expect(!budget.visit(element))
    }

    @Test func test_walkBudget_stopsAtTheLimit() {
        let budget = WalkBudget(limit: 3)
        let all = elements(5)
        #expect(all.map { budget.visit($0) } == [true, true, true, false, false])
    }
}
