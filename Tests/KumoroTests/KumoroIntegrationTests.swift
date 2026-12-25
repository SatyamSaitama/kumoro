import AppKit
import Testing
@testable import Kumoro

@MainActor
@Suite struct KumoroIntegrationTests {
    @Test func cancelCorrectionCannotStrandRunningWork() async {
        let planner = FakePlanner(["t - leaked\ncontinue"])
        planner.delays[0] = 0.3
        let actor = RecordingActor()
        let session = await makeSession(planner, actor: actor)
        session.submit("Find the panda")
        await waitUntil { !planner.turns.isEmpty }
        let token = session.beginCorrection()
        #expect(!session.submitCorrection(token: token, text: "no focus"))
        session.updateComposerDraft("giant panda")
        session.cancelCorrection(token: token)
        #expect(session.goal == nil)
        #expect(session.composerDraft == "giant panda")
        #expect(!session.isComposerOwned)
        session.pause()
        #expect(session.composerDraft.isEmpty)
        session.submit("stop")
        #expect(session.phase == .paused)
        await session.end(reason: nil)
        #expect(actor.ran.isEmpty)
    }

    @Test func explicitQueueBlocksOnFailureAndPurgesOnPause() async {
        let planner = FakePlanner([])
        let session = await makeSession(planner, actor: RecordingActor())
        session.addNext("First")
        session.addNext("Second")
        session.moveQueuedTask(from: 1, to: 0)
        #expect(session.taskQueue.map(\.text) == ["Second", "First"])
        session.stopTask()
        session.runNextQueuedTaskIfAllowed()
        #expect(session.goal == nil)
        session.continueQueue()
        #expect(session.goal == "Second")
        session.stopTask()
        session.pause()
        #expect(session.taskQueue.isEmpty)
        await session.end(reason: nil)
    }

    @Test func confirmationMustMatchWholeValueAndPage() {
        let previous = "Order AB42"
        #expect(KumoroTransferProof.matchesConfirmation(previous: previous, current: "Order found QX-123 AB42", value: "QX-123"))
        for text in ["Error QX-123", "Order found QX-1234 AB42", "Order found QX-123 AB41", "Order not found QX-123 AB42"] {
            #expect(!KumoroTransferProof.matchesConfirmation(previous: previous, current: text, value: "QX-123"))
        }
    }

    @Test func receiptReviewOnlySuggestsUniqueValues() {
        let lines = ["Date: 03/04/2026", "Merchant: A", "Merchant: B", "Subtotal: 40", "Tax: 2", "Total: 42"]
        let draft = KumoroReceiptDraft.review(lines.enumerated().map {
            ScreenElement(id: $0.offset, text: $0.element, rect: .zero)
        }, locale: Locale(identifier: "en_US"))
        #expect(draft.totalsValid())
        #expect(draft.fields.first(where: { $0.id == "date" })?.ambiguous == true)
        #expect(!draft.fields.contains(where: { $0.id == "merchant" || $0.filledInDraft }))
        #expect(!draft.submitted)
    }

    @Test func compactScreenKeepsRelevantControlAndHeader() {
        let look = fakeLook([("e1", String(repeating: "x", count: 8000), "text"), ("e2", "[button] Confirm", "button")])
        let full = KumoroScreenUpdate.describe(look, goal: "Confirm")
        let small = KumoroScreenUpdate.describe(look, goal: "Confirm", byteBudget: 500)
        #expect(small.utf8.count < full.utf8.count)
        #expect(small.contains("App:") && small.contains("e2 [button] Confirm"))
        #expect(small.contains("1 less relevant"))
    }

    @Test func heldKeyLedgerTracksRealReleases() {
        let keys = KumoroHeldKeys()
        keys.post = { _, _ in }
        keys.focusProblem = { _ in "Focus changed" }
        keys.down(["a","d"], lock: KumoroInputLock(pid: 10, app: "Mock", window: 1))
        keys.up(["a"])
        #expect(!keys.ledger.releaseBalanced)
        keys.check()
        #expect(keys.ledger.keyDowns == 2)
        #expect(keys.ledger.releaseBalanced && keys.ledger.partialAttempt)
    }
}

extension KumoroIntegrationTests {
    @Test func batchedFieldsRequireUnambiguousNoSubmitBoundary() {
        let edits = KumoroFieldBatch.assignments("Set City to Lyon; set State to Maharashtra without submitting")
        #expect(edits?.map(\.label) == ["City", "State"])
        #expect(edits?.map(\.value) == ["Lyon", "Maharashtra"])
        #expect(KumoroFieldBatch.assignments("Set City to Lyon; set city to Mumbai without submitting") == nil)
        #expect(KumoroFieldBatch.assignments("Set City to Lyon; set State to Maharashtra then submit") == nil)
        #expect(KumoroFieldBatch.assignments("Set City to Lyon; set Password to ABC without submitting") == nil)
    }

    @Test func queueDoesNotConsumeApproval() async {
        let session = await makeSession(FakePlanner(["k cmd+return\ncontinue"]), actor: RecordingActor())
        session.submit("Send it")
        await waitUntil { session.approval != nil }
        let prior = session.approval?.id
        session.submit("Queue: Open Finder")
        #expect(session.taskQueue.first?.text == "Open Finder")
        #expect(prior != nil && session.approval?.id == prior)
        session.submit("stop")
        #expect(session.approval == nil)
        #expect(session.goal == nil)
        await session.end(reason: nil)
        #expect(session.taskQueue.isEmpty)
    }

    @Test func browserOverrideIsSteering() {
        #expect(KumoroSession.isCorrection("Use Chrome"))
        #expect(KumoroSession.isCorrection("In Safari"))
        #expect(!KumoroSession.isCorrection("Open Chrome"))
    }
}

extension KumoroIntegrationTests {
    @Test func pausedQueueHasIndependentResumeAndProgress() async {
        let session = await makeSession(FakePlanner([]), actor: RecordingActor())
        session.addNext("Review last result")
        session.submit("Pause queue")
        session.submit("Queue: Open Contacts")
        #expect(session.taskQueue.count == 2)
        #expect(session.queuePaused)
        session.runNextQueuedTaskIfAllowed()
        #expect(session.goal == nil)
        #expect(session.progressSummary().contains("2 waiting"))
        session.submit("Resume queue")
        #expect(session.goal == "Review last result")
        #expect(!session.queuePaused)
        session.stopTask()
        await session.end(reason: nil)
    }
}
