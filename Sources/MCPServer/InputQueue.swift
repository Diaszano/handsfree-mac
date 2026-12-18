/// Lets one tool call at a time act on apps: overlapping calls would release each other's input guard and give
/// the focus back to each other's app. An actor alone does not do it: it admits another call at every await.
actor InputQueue {
    static let shared = InputQueue()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
