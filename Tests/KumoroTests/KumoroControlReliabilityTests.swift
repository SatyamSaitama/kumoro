import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroControlReliabilityTests {
    private func anchor(pid: pid_t = 42, app: String = "Safari", window: CGWindowID = 10, title: String = "Search") -> KumoroAnchor {
        KumoroAnchor(pid: pid, app: app, window: window, title: title, at: 0)
    }

    @Test func correctionOwnershipSuspendsPassThroughAndRequiresPanelAndEditorFocus() {
        var composer = KumoroComposerState()
        let target = anchor()
        #expect(composer.promptHint == "Ask Kumoro")

        let tok = composer.beginCorrection(target: target, revision: 3, at: 1.0)
        #expect(composer.isOwned)
        #expect(!composer.readyForTyping)
        #expect(composer.promptHint == "Click to focus correction")
        let passBlocked = !composer.canPassThrough(at: 1.01)
        #expect(passBlocked)

        // Panel focused alone is NOT enough to show "Type a correction".
        let onlyPanel = composer.confirmFocus(token: tok, panelKey: true, editorFocused: false, firstResponderClass: "KumoroPanel", at: 1.02)
        #expect(!onlyPanel)
        #expect(composer.promptHint == "Click to focus correction")

        // Stale deferred token is rejected.
        let staleConfirmed = composer.confirmFocus(token: tok - 1, panelKey: true, editorFocused: true, firstResponderClass: "NSTextView", at: 1.03)
        #expect(!staleConfirmed)
        #expect(!composer.readyForTyping)

        // Both panel and editor focused confirms typing readiness.
        let bothConfirmed = composer.confirmFocus(token: tok, panelKey: true, editorFocused: true, firstResponderClass: "NSTextView", at: 1.04)
        #expect(bothConfirmed)
        #expect(composer.promptHint == "Type a correction")

        // Draft persists on failed target validation (Safari navigated to a different page).
        let drifted = anchor(title: "Other tab")
        composer.saveDraft("giant panda", at: 1.05)
        let rejected = composer.submit(token: tok, text: "giant panda", currentAnchor: drifted, requireSameTarget: true, at: 1.06)
        #expect(rejected == .rejectedTargetDrifted("The Safari window changed (another tab or page) since Kumoro looked."))
        #expect(composer.draft == "giant panda")
        #expect(composer.isOwned)

        // Submitting on the matching target restores and clears ownership.
        let accepted = composer.submit(token: tok, text: "giant panda", currentAnchor: target, requireSameTarget: true, at: 1.07)
        #expect(accepted == .accepted(text: "giant panda", target: target))
        #expect(!composer.isOwned)
        #expect(composer.draft.isEmpty)
        let passAllowed = composer.canPassThrough(at: 1.08)
        #expect(passAllowed)

        // Trace contains no typed characters or window titles.
        let serialized = String(describing: composer.trace.events)
        #expect(!serialized.contains("giant panda"))
        #expect(!serialized.contains("Other tab"))
    }

    @Test func intentionalAppSwitchDropsOwnershipWithoutStealingFocusBack() {
        var composer = KumoroComposerState()
        let tok = composer.beginCorrection(target: anchor(), revision: 1, at: 0.1)
        composer.saveDraft("red panda -> giant panda", at: 0.2)
        composer.noteUserAppSwitch(at: 0.3)
        #expect(!composer.isOwned)
        #expect(composer.draft == "red panda -> giant panda")
        // Late deferred focus retry cannot reclaim focus after intentional app switch.
        let late = composer.confirmFocus(token: tok, panelKey: true, editorFocused: true, firstResponderClass: "NSTextView", at: 0.4)
        #expect(!late)
        #expect(!composer.readyForTyping)
    }

    @Test func randomizedFakeClockInterleavingsEnforceSafetyInvariants() {
        // 250 deterministic interleavings covering red panda -> giant panda, pass-through toggles, stop, and takeover.
        var rng = SeededRNG(state: 0x5F01_CA11)
        for trial in 0..<250 {
            var guardState = KumoroDispatchGuard()
            var now = 0.0
            let target = anchor(window: CGWindowID(100 + trial % 5), title: "Search \(trial)")
            guardState.beginTask(at: now)
            var activeToken: UInt64?
            var dispatchedDuringCorrection = 0
            var leakedAfterStop = 0
            var pendingRevision = guardState.revision
            var sawStop = false

            for _ in 0..<18 {
                now += Double(Int.random(in: 1...80, using: &rng)) / 1000.0
                let event = Int.random(in: 0...8, using: &rng)
                switch event {
                case 0:
                    guardState.holdKey("w")
                case 1:
                    guardState.holdButton("left")
                case 2:
                    if !sawStop {
                        activeToken = guardState.beginCorrection(target: target, at: now)
                        #expect(guardState.heldKeys.isEmpty && guardState.heldButtons.isEmpty)
                    }
                case 3:
                    let ok = guardState.composer.canPassThrough(at: now)
                    if guardState.composer.isOwned { #expect(!ok) }
                case 4:
                    if let tok = activeToken {
                        _ = guardState.composer.confirmFocus(token: tok, panelKey: true, editorFocused: true, firstResponderClass: "NSTextView", at: now)
                    }
                case 5:
                    if let tok = activeToken {
                        let same = Bool.random(using: &rng)
                        let res = guardState.composer.submit(token: tok, text: "giant panda",
                                                             currentAnchor: same ? target : anchor(title: "Drifted"),
                                                             requireSameTarget: true, at: now)
                        if case .accepted = res {
                            pendingRevision = guardState.revision
                            activeToken = nil
                        }
                    }
                case 6:
                    let canRun = guardState.canDispatch(revision: pendingRevision)
                    if canRun && guardState.composer.isOwned { dispatchedDuringCorrection += 1 }
                    if canRun && sawStop { leakedAfterStop += 1 }
                case 7:
                    guardState.takeover()
                    #expect(guardState.heldKeys.isEmpty && guardState.heldButtons.isEmpty)
                    let canAfterTakeover = guardState.canDispatch(revision: pendingRevision)
                    #expect(!canAfterTakeover)
                default:
                    sawStop = true
                    guardState.stop()
                    #expect(guardState.heldKeys.isEmpty && guardState.heldButtons.isEmpty)
                    let canAfterStop = guardState.canDispatch(revision: pendingRevision)
                    #expect(!canAfterStop)
                }
            }
            // Repeated stop drains nothing extra once already released.
            let releasesBefore = guardState.releaseCount
            guardState.stop()
            #expect(guardState.releaseCount == releasesBefore)
            #expect(dispatchedDuringCorrection == 0)
            #expect(leakedAfterStop == 0)
            #expect(guardState.dispatchedAfterStop >= 0)
        }
    }

    @Test func taskIntentSeparatesStopAddNextAndChangeCurrent() {
        #expect(KumoroTaskIntent.classify("stop", hasActiveTask: true) == .stop)
        #expect(KumoroTaskIntent.classify("never mind", hasActiveTask: true) == .stop)
        #expect(KumoroTaskIntent.classify("Add next: export CSV", hasActiveTask: true) == .addNext("export CSV"))
        #expect(KumoroTaskIntent.classify("after this, open Notes", hasActiveTask: true) == .addNext("open Notes"))
        #expect(KumoroTaskIntent.classify("giant panda instead", hasActiveTask: true) == .changeCurrent("giant panda instead"))
    }

    @Test func approvalGuardRejectsExpiryDriftPayloadRevisionPrivacyAndPermissionChanges() {
        let baseAnchor = anchor()
        let baseDigest = KumoroApprovalGuard.digest(step: .click(.element("b1"), button: "left", count: 1),
                                                     destination: "Safari", effect: "Submit order", label: "Send")
        func valid(
            now: TimeInterval = 5,
            revision: Int = 2,
            permission: KumoroPermission = .pauseOnRisk,
            privacyEpoch: Int = 1,
            privacyPaused: Bool = false,
            digest: String = baseDigest,
            currentAnchor: KumoroAnchor? = baseAnchor,
            currentFocus: Int? = 99
        ) -> Bool {
            KumoroApprovalGuard.isStillAuthorized(
                requestedAt: 0, now: now,
                approvalRevision: 2, currentRevision: revision,
                approvalPermission: .pauseOnRisk, currentPermission: permission,
                approvalPrivacyEpoch: 1, currentPrivacyEpoch: privacyEpoch,
                privacyPaused: privacyPaused,
                approvalDigest: baseDigest, currentDigest: digest,
                approvalAnchor: baseAnchor, currentAnchor: currentAnchor,
                approvalFocus: 99, currentFocus: currentFocus,
                requireAnchor: true
            )
        }
        #expect(valid())
        #expect(!valid(now: 30)) // 30s expiry = decline
        #expect(!valid(revision: 3))
        #expect(!valid(permission: .observeOnly))
        #expect(!valid(permission: .askEveryTime))
        #expect(!valid(privacyEpoch: 2))
        #expect(!valid(privacyPaused: true))
        #expect(!valid(digest: KumoroApprovalGuard.digest(step: .click(.element("b1"), button: "left", count: 1),
                                                           destination: "Safari", effect: "Delete account", label: "Send")))
        #expect(!valid(currentAnchor: anchor(title: "Checkout 2")))
        #expect(!valid(currentFocus: 100))
    }

    @Test func gateBlocksMisleadingLabelsSecretsBlockedAppsAndReturnShortcuts() {
        // Misleading label / consequential action
        let sendCtx = KumoroGate.Context(label: "Confirm & Archive", role: "button", app: "Safari")
        if case .pause = KumoroGate.check(.click(.element("x"), button: "left", count: 1), sendCtx, permission: .pauseOnRisk) {} else {
            Issue.record("Consequential button must pause")
        }
        // Return shortcut in terminal or consequential button pauses
        let termCtx = KumoroGate.Context(label: "", role: "text area", app: "Terminal")
        if case .pause = KumoroGate.check(.key("return"), termCtx, permission: .pauseOnRisk) {} else {
            Issue.record("Return in terminal must pause")
        }
        if case .pause = KumoroGate.check(.key("cmd+return"), sendCtx, permission: .pauseOnRisk) {} else {
            Issue.record("Cmd+Return must pause")
        }
        // Secure entry is always blocked and handed to user
        let pwCtx = KumoroGate.Context(label: "Password", role: "secure text field", app: "Safari")
        if case .block = KumoroGate.check(.type(.element("pw"), text: "abc", replace: true), pwCtx, permission: .pauseOnRisk) {} else {
            Issue.record("Secure field must be blocked")
        }
        // Blocked app (Citrix) never receives actions
        let citrixCtx = KumoroGate.Context(label: "OK", role: "button", app: "Citrix Viewer")
        if case .block = KumoroGate.check(.click(.element("ok"), button: "left", count: 1), citrixCtx, permission: .pauseOnRisk) {} else {
            Issue.record("Blocked private app must block")
        }
    }

    @MainActor @Test func stopWinsOverQueueAndVoiceAndDelayedModelOutput() async {
        let planner = FakePlanner(["t - should not run\ncontinue"])
        planner.delays[0] = 0.5
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.submit("Do the task")
        await waitUntil { !planner.turns.isEmpty }
        s.addNext("Follow-up task")
        #expect(s.taskQueue.count == 1)

        s.stopTask()
        #expect(s.queueAutoStartBlocked)
        s.runNextQueuedTaskIfAllowed()
        #expect(s.taskQueue.count == 1)
        #expect(s.goal == nil)

        try? await Task.sleep(for: .milliseconds(80))
        #expect(actor.ran.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func redPandaCorrectionWhileWaitingForModelCancelsOldRun() async {
        let planner = FakePlanner([])
        planner.respond = { turn in
            if turn.goal.contains("giant panda") {
                return ("done Searching giant panda.", 0)
            }
            return ("t - red panda\ncontinue", 0.4)
        }
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.submit("Search red panda")
        await waitUntil { !planner.turns.isEmpty }

        let tok = s.beginCorrection()
        #expect(s.isComposerOwned)
        #expect(KumoroControlController.composerOwned)
        KumoroControlController.passThrough(true) // Must NOT release composer focus
        #expect(KumoroControlController.composerOwned)

        #expect(s.confirmComposerFocus(token: tok, panelKey: true, editorFocused: true, firstResponderClass: "NSTextView"))
        #expect(s.composerPromptHint == "Type a correction")
        #expect(s.submitCorrection(token: tok, text: "Instead search giant panda", requireSameTarget: false))
        await waitUntil { s.goal == nil }
        try? await Task.sleep(for: .milliseconds(500))
        #expect(actor.ran.isEmpty)
        #expect(s.reply == "Searching giant panda.")
        await s.end(reason: nil)
    }

    @MainActor @Test func escapeDuringApprovalCancelsImmediately() async {
        let planner = FakePlanner(["k cmd+return\ncontinue"])
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.submit("Send it")
        await waitUntil { s.approval != nil }
        #expect(!(s.approval?.destination.isEmpty ?? true))
        #expect(!(s.approval?.effect.isEmpty ?? true))
        s.escape()
        await waitUntil { s.goal == nil }
        #expect(s.approval == nil && s.isActive)
        #expect(actor.ran.isEmpty)
        await s.end(reason: nil)
    }
}
