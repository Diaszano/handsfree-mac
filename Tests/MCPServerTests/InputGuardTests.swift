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

    // A tap thread that finishes late must drop its tap: nobody is left to destroy it and input would stay blocked.
    @Test func test_tapStillWanted_onlyForTheEngagementThatStartedIt() {
        #expect(InputGuard.tapStillWanted(engaged: true, generation: 3, startedFor: 3))
        #expect(!InputGuard.tapStillWanted(engaged: false, generation: 3, startedFor: 3))  // already disengaged
        #expect(!InputGuard.tapStillWanted(engaged: true, generation: 4, startedFor: 3))  // a later call engaged
    }

    // The timer of a call that already ended must not stop the next one
    @Test func test_reasonAfter_onlyStopsTheCallThatStartedTheTimer() {
        #expect(
            InputGuard.reasonAfter(nil, new: .timedOut, engaged: true, generation: 2, startedFor: 2) == .timedOut)
        #expect(InputGuard.reasonAfter(nil, new: .timedOut, engaged: true, generation: 3, startedFor: 2) == nil)
        #expect(InputGuard.reasonAfter(nil, new: .timedOut, engaged: false, generation: 2, startedFor: 2) == nil)
        #expect(
            InputGuard.reasonAfter(.escPressed, new: .timedOut, engaged: true, generation: 2, startedFor: 2)
                == .escPressed)
    }

    @Test func test_cancelMessage_saysWhatStoppedTheCall() {
        #expect(cancelMessage(tool: "t", reason: .escPressed) == "Cancelled: user pressed Esc to abort 't'.")
        #expect(
            cancelMessage(tool: "t", reason: .timedOut)
                == "Stopped: 't' ran past the 30 s input limit. Part of the action may have been done: read the app before retrying."
        )
    }
}
