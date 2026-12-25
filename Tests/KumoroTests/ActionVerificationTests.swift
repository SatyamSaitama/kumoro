import Testing
@testable import Kumoro

@Suite @MainActor struct ActionVerificationTests {
    @Test func completedClickStillNeedsAnObservation() {
        #expect(AppState.shouldCheckCompletedActions([["do": "click", "element": 24]], reportedDone: true))
        #expect(AppState.shouldCheckCompletedActions([["do": "type", "text": "Ready for review"]], reportedDone: true))
    }

    @Test func completedDrawingStillNeedsAnObservation() {
        #expect(AppState.shouldCheckCompletedActions([["do": "shape", "shape": "rectangle"]], reportedDone: true))
        #expect(AppState.shouldCheckCompletedActions([["action": "DRAW"]], reportedDone: true))
    }

    @Test func navigationAndContextMenuAlsoNeedFreshEvidence() {
        for action in ["open", "right_click", "screen", "wait"] {
            #expect(AppState.shouldCheckCompletedActions([["do": action]], reportedDone: true))
        }
        #expect(!AppState.shouldCheckCompletedActions([["do": "code"]], reportedDone: true))
    }

    @Test func observedCompletionStopsWithoutAnotherAction() {
        #expect(!AppState.shouldCheckCompletedActions([], reportedDone: true))
        #expect(!AppState.shouldCheckCompletedActions([["do": "read_page"]], reportedDone: true))
    }

    @Test func unfinishedActionsUseTheExistingContinuation() {
        #expect(!AppState.shouldCheckCompletedActions([["do": "click", "element": 24]], reportedDone: false))
        #expect(!AppState.shouldCheckCompletedActions([["do": "click", "element": 24]], reportedDone: nil))
    }
}
