import Testing

@testable import handsfree_mac

struct InputGuardTests {
    @Test func test_overlayMessage_offersEscOnlyWhenTapActive() {
        #expect(
            InputGuard.overlayMessage("AI: Typing in app…", tapActive: true)
                == "AI: Typing in app… — press Esc to cancel")
        #expect(InputGuard.overlayMessage("AI: Typing in app…", tapActive: false) == "AI: Typing in app…")
    }

    @Test func test_isOwnEvent_matchesOnlyThisProcess() {
        #expect(InputGuard.isOwnEvent(sourcePID: 4242, ownPID: 4242))
        #expect(!InputGuard.isOwnEvent(sourcePID: 0, ownPID: 4242))  // hardware
        #expect(!InputGuard.isOwnEvent(sourcePID: 77, ownPID: 4242))  // another process
    }
}
