import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroPresentationTests {
    @Test func presentationStateCoversAllEightUnifiedStatesAndRevealGuard() {
        let ready = KumoroPresentationState.derive(
            phase: .ready, goal: nil, scopeTitle: "This Mac", approval: nil,
            takeoverFrozen: false, pendingReceiptCheck: nil, elapsedSeconds: 0, reply: nil
        )
        #expect(ready == .ready)
        #expect(ready.title == "Ask Kumoro")
        #expect(ready.symbolName == "sparkles")

        let working = KumoroPresentationState.derive(
            phase: .working, goal: "Entering City", scopeTitle: "Safari", approval: nil,
            takeoverFrozen: false, pendingReceiptCheck: nil, elapsedSeconds: 0, reply: nil
        )
        #expect(working.title == "Entering City · Safari")
        #expect(working.actions.contains("Stop"))

        let waiting = KumoroPresentationState.derive(
            phase: .working, goal: "Transfer", scopeTitle: "Chrome", approval: nil,
            takeoverFrozen: false, pendingReceiptCheck: "Waiting for the order receipt", elapsedSeconds: 4, reply: nil
        )
        #expect(waiting.title == "Waiting for the order receipt (4s)")
        #expect(!waiting.title.contains("%")) // Never shows fake percentage
        #expect(waiting.actions == ["Check result", "Stop"])

        let approval = KumoroApproval(step: .click(.element("s"), button: "left", count: 1),
                                       reason: "Submit order", label: "Send",
                                       destination: "shop.test", effect: "Submits form")
        let review = KumoroPresentationState.derive(
            phase: .awaitingApproval, goal: "Send", scopeTitle: "Safari", approval: approval,
            takeoverFrozen: false, pendingReceiptCheck: nil, elapsedSeconds: 0, reply: nil
        )
        #expect(review.title == "Submit this form to shop.test?")
        #expect(review.actions.contains("Approve once"))

        let takeover = KumoroPresentationState.derive(
            phase: .ready, goal: nil, scopeTitle: "Safari", approval: nil,
            takeoverFrozen: true, pendingReceiptCheck: nil, elapsedSeconds: 0, reply: nil
        )
        #expect(takeover.title == "Paused because you switched windows")

        let partial = KumoroPresentationState.derive(
            phase: .ready, goal: nil, scopeTitle: "Safari", approval: nil,
            takeoverFrozen: false, pendingReceiptCheck: nil, elapsedSeconds: 0, reply: nil,
            partialProgress: (filled: 4, total: 6, submitted: false)
        )
        #expect(partial.title == "4 of 6 fields filled. Nothing submitted.")

        // Reveal ONLY after file verification
        let unverified = KumoroPresentationState.complete(summary: "Saved panda.png", fileVerified: false, revealURL: URL(fileURLWithPath: "/tmp/panda.png"))
        #expect(!unverified.canRevealFile)
        #expect(!unverified.actions.contains("Reveal"))
        let verified = KumoroPresentationState.complete(summary: "Saved panda.png in Documents", fileVerified: true, revealURL: URL(fileURLWithPath: "/tmp/panda.png"))
        #expect(verified.canRevealFile)
        #expect(verified.actions == ["Reveal"])
    }

    @Test func errorRecoveryBannerDedupeAndSubmitDedupe() {
        let writeErr = KumoroErrorRecord.make(reason: "Receipt missing", possiblyCompletedWrite: true)
        #expect(writeErr.recovery == .checkResult) // Never blind retry!
        let permErr = KumoroErrorRecord.make(reason: "Screen Recording denied", possiblyCompletedWrite: false, needsPermission: true)
        #expect(permErr.recovery == .openSettings)

        let collapsed = KumoroBannerDeduper.collapse(["Paused", "paused", "Mic muted", ""])
        #expect(collapsed == ["Paused", "Mic muted"])

        var deduper = KumoroSubmitDeduper(windowSeconds: 0.45)
        let first = deduper.shouldAccept("Open Finder", at: 10.0)
        let dup = deduper.shouldAccept("open  finder", at: 10.2)
        let later = deduper.shouldAccept("Open Finder", at: 10.6)
        #expect(first && !dup && later)
    }
}
