import Foundation
import Testing

@testable import handsfree_mac

struct ActivationTests {
    @Test func test_waitUntil_returnsImmediatelyWhenTrue() async {
        let start = Date()
        #expect(await waitUntil(timeout: 1) { true })
        #expect(Date().timeIntervalSince(start) < 0.05)
    }

    @Test func test_waitUntil_timesOut() async {
        let start = Date()
        #expect(!(await waitUntil(timeout: 0.1) { false }))
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed >= 0.1 && elapsed < 0.3)
    }

    @Test func test_waitUntil_seesLateTrue() async {
        var calls = 0
        #expect(
            await waitUntil(timeout: 1) {
                calls += 1
                return calls >= 3
            })
        #expect(calls == 3)
    }
}
