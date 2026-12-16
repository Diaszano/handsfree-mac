import MacosUseSDK
import Testing

@testable import handsfree_mac

struct WaitTests {
    private let empty = response([])
    private let loaded = response([element(#"{"role":"AXButton","text":"Finalizar compra"}"#)])

    @Test func test_containsElement_isCaseInsensitiveSubstring() {
        #expect(containsElement(loaded, text: "finalizar"))
        #expect(!containsElement(loaded, text: "Cancelar"))
    }

    @Test func test_clampedWaitTimeout() {
        #expect(clampedWaitTimeout(nil) == 5)
        #expect(clampedWaitTimeout(60) == 15)
        #expect(clampedWaitTimeout(0) == 0.5)
    }

    @Test func test_waitForElement_returnsWhenItAppears() async {
        var calls = 0
        let result = await waitForElement(text: "Finalizar", timeout: 2, pollNanoseconds: 1_000_000) {
            calls += 1
            return calls < 3 ? empty : loaded
        }
        #expect(result.found)
        #expect(calls == 3)
    }

    @Test func test_waitForElement_timesOutWithLastTraversal() async {
        let result = await waitForElement(text: "Nunca", timeout: 0.05, pollNanoseconds: 1_000_000) { loaded }
        #expect(!result.found)
        #expect(result.last?.elements.count == 1)
    }

    @Test func test_waitForElement_stopsWhenAsked() async {
        var calls = 0
        let result = await waitForElement(
            text: "Nunca", timeout: 5, pollNanoseconds: 1_000_000, shouldStop: { calls >= 2 },
            traverse: {
                calls += 1
                return loaded
            })
        #expect(!result.found)
        #expect(calls == 2)
    }
}
