import Testing

@testable import handsfree_mac

private actor Log {
    var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}

struct InputQueueTests {
    @Test func test_secondCallWaitsForTheFirst() async {
        let queue = InputQueue()
        let log = Log()
        func call(_ name: String) async {
            await queue.acquire()
            await log.add("\(name)-start")
            try? await Task.sleep(nanoseconds: 50_000_000)
            await log.add("\(name)-end")
            await queue.release()
        }
        async let first: Void = call("a")
        async let second: Void = call("b")
        _ = await (first, second)
        let entries = await log.entries
        #expect(
            entries == ["a-start", "a-end", "b-start", "b-end"] || entries == ["b-start", "b-end", "a-start", "a-end"])
    }

    @Test func test_manyCallsInARowNeverHang() async {
        let queue = InputQueue()
        for _ in 0..<10 {
            await queue.acquire()
            await queue.release()
        }
        await queue.acquire()  // free again: would hang if a release had been lost
        await queue.release()
    }
}
