import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroTransferAndTargetingTests {
    @Test func strictAndParaphraseTransferParsingRecordsDeclineReasonsAndProtections() {
        let strict = "Copy the Booking code from the TextEdit document order-r1.txt into the Booking code field of the Order page in Chrome, then press Send."
        guard case .success(let cmd) = KumoroTransferCommand.parseWithReason(strict) else {
            Issue.record("Strict transfer grammar should parse")
            return
        }
        #expect(cmd.sourceLabel == "Booking code")
        #expect(cmd.filename == "order-r1.txt")
        #expect(cmd.browser == "com.google.Chrome")
        #expect(cmd.button == "Send")

        // Decline reasons recorded without guessing
        let missingFile = "Copy the Booking code from my note into the Order page"
        #expect(KumoroTransferCommand.parseWithReason(missingFile) == .failure(.missingFile))
        let secret = "Copy the Password from the TextEdit document a.txt into the Login field of the Auth page in Safari without submitting"
        #expect(KumoroTransferCommand.parseWithReason(secret) == .failure(.secretFieldOrValue))
        let multiline = "Copy the Booking code\nline2 from the TextEdit document a.txt"
        #expect(KumoroTransferCommand.parseWithReason(multiline) == .failure(.multilineValue))

        // Natural paraphrase resolves uniquely only when authorized context is unique
        let uniqueCtx = KumoroTransferContext(
            openTextEditFiles: ["order-r1.txt"],
            activeBrowsers: ["com.google.Chrome"],
            activePageTitles: ["com.google.Chrome": ["Order r1"]],
            activeFields: ["Order r1": ["Booking code"]]
        )
        let shortPhrase = "Send the booking code from TextEdit to Chrome Booking"
        if case .resolved(let resolved) = KumoroTransferCommand.resolveParaphrase(shortPhrase, context: uniqueCtx) {
            #expect(resolved.filename == "order-r1.txt")
            #expect(resolved.browser == "com.google.Chrome")
            #expect(resolved.button == nil) // Never infer submission from a fill/send-value phrase
        } else {
            Issue.record("Unique context paraphrase should resolve")
        }

        // Ambiguous browser asks one targeted question
        let ambigCtx = KumoroTransferContext(
            openTextEditFiles: ["order-r1.txt"],
            activeBrowsers: ["com.google.Chrome", "com.apple.Safari"],
            activePageTitles: [:],
            activeFields: [:]
        )
        if case .ask(let q, let reason) = KumoroTransferCommand.resolveParaphrase("Copy the booking code from TextEdit into Order", context: ambigCtx) {
            #expect(reason == .ambiguousContext)
            #expect(q.contains("Chrome or Safari"))
        } else {
            Issue.record("Ambiguous browser must ask a targeted question")
        }
    }

    @Test func transferProofWithMockServerHandlesDelayedDroppedDuplicateStaleAndErrors() throws {
        let id = KumoroTransferProof.Identity(sourceID: "order.txt", windowID: 7, pageID: "https://shop.test/order", fieldID: "code")
        let value = "QX-94821"

        func preparedProof(token: String) -> KumoroTransferProof {
            var p = KumoroTransferProof(runToken: token)
            let ok1 = p.recordSourceRead(value: value, sourceID: id.sourceID)
            let ok2 = p.bindDestination(identity: id)
            let ok3 = p.confirmReadBack(observedValue: value, current: id)
            let ok4 = p.requestSubmitApproval(current: id)
            #expect(ok1 && ok2 && ok3 && ok4)
            return p
        }

        // Drift before dispatch aborts with zero submissions
        var drifted = preparedProof(token: "run-drift")
        let wrongPage = KumoroTransferProof.Identity(sourceID: "order.txt", windowID: 7, pageID: "https://evil.test/order", fieldID: "code")
        let driftDispatched = drifted.markSubmitDispatched(current: wrongPage)
        #expect(!driftDispatched)
        if case .aborted = drifted.phase {} else { Issue.record("Expected abort on drift") }
        #expect(drifted.submitDispatchCount == 0)

        // Delayed 3 s receipt verifies only once receipt arrives; Check result re-evaluates on the SAME proof without replaying
        let delayedServer = KumoroMockReceiptServer()
        delayedServer.mode = .delayed(seconds: 3.0)
        var delayedProof = preparedProof(token: "run-delay")
        let delayedSent = delayedProof.markSubmitDispatched(current: id)
        #expect(delayedSent)
        _ = delayedServer.submit(runToken: "run-delay", value: value, at: 10.0)
        #expect(delayedServer.requestCount == 1)
        let delayedEarly = delayedProof.evaluateReceipts(delayedServer.availableReceipts(at: 11.0))
        #expect(!delayedEarly)
        if case .needsCheckResult = delayedProof.phase {} else { Issue.record("Missing receipt must not become verified") }
        let replayBlocked = !delayedProof.markSubmitDispatched(current: id)
        let delayedLate = delayedProof.evaluateReceipts(delayedServer.availableReceipts(at: 13.5))
        #expect(replayBlocked && delayedLate)
        #expect(delayedServer.requestCount == 1)

        // Dropped receipt never becomes Done
        let droppedServer = KumoroMockReceiptServer()
        droppedServer.mode = .dropped
        var droppedProof = preparedProof(token: "run-drop")
        let droppedSent = droppedProof.markSubmitDispatched(current: id)
        #expect(droppedSent)
        _ = droppedServer.submit(runToken: "run-drop", value: value, at: 0)
        let droppedEval = droppedProof.evaluateReceipts(droppedServer.availableReceipts(at: 5.0))
        #expect(!droppedEval)
        if case .needsCheckResult(let msg) = droppedProof.phase {
            #expect(msg.contains("Check result"))
        } else { Issue.record("Dropped receipt must offer Check result") }

        // Duplicate-looking receipt (same requestID twice on wire) resolves to 1 verified submission
        let dupServer = KumoroMockReceiptServer()
        dupServer.mode = .duplicateLooking
        var dupProof = preparedProof(token: "run-dup")
        let dupSent = dupProof.markSubmitDispatched(current: id)
        #expect(dupSent)
        _ = dupServer.submit(runToken: "run-dup", value: value, at: 0)
        let dupEval = dupProof.evaluateReceipts(dupServer.availableReceipts(at: 1.0))
        #expect(dupEval)
        #expect(dupServer.requestCount == 1)

        // Previous-run receipt rejected
        let staleServer = KumoroMockReceiptServer()
        staleServer.mode = .stalePreviousRun(oldToken: "run-old", oldValue: "QX-11111")
        var staleProof = preparedProof(token: "run-new")
        let staleSent = staleProof.markSubmitDispatched(current: id)
        #expect(staleSent)
        _ = staleServer.submit(runToken: "run-new", value: value, at: 0)
        let staleEval = staleProof.evaluateReceipts(staleServer.availableReceipts(at: 1.0))
        #expect(!staleEval)

        // Connection error never becomes Done
        var errProof = preparedProof(token: "run-err")
        let errSent = errProof.markSubmitDispatched(current: id)
        let errEval = errProof.evaluateReceipts([], connectionFailed: true)
        #expect(errSent && !errEval)
        if case .needsCheckResult = errProof.phase {} else { Issue.record("Connection error must not verify") }
    }

    @Test func filterRecoveryHandlesRerenderLateEmptyAlreadyFilteredAndPageChange() {
        let base = KumoroFilterRecovery.State(pageID: "p1", expectedQuery: "P418", inputValue: "P418", renderedRowIDs: ["P418"], fieldReplaced: false)
        #expect(KumoroFilterRecovery.decide(originalPageID: "p1", current: base, expectedRows: ["P418"]) == .alreadyFiltered(rows: ["P418"]))

        var rerendered = base
        rerendered.fieldReplaced = true
        #expect(KumoroFilterRecovery.decide(originalPageID: "p1", current: rerendered, expectedRows: ["P418"]) == .reResolveFieldInSamePage)

        var lateEmpty = base
        lateEmpty.renderedRowIDs = []
        #expect(KumoroFilterRecovery.decide(originalPageID: "p1", current: lateEmpty, expectedRows: ["P418"]) == .waitForRows)

        var changedPage = base
        changedPage.pageID = "p2"
        #expect(KumoroFilterRecovery.decide(originalPageID: "p1", current: changedPage, expectedRows: ["P418"]) == .stopPageChanged)
    }

    @Test func controlMatcherPrefersExactSupportsLocalizationAndSkipsPreexistingState() {
        let candidates: [KumoroControlMatcher.Candidate] = [
            .init(id: "1", label: "Activity Log", selected: false),
            .init(id: "2", label: "Activity", selected: true),
            .init(id: "3", label: "Résumé", selected: false),
        ]
        #expect(KumoroControlMatcher.match(target: "Activity", in: candidates) == .alreadySatisfied(candidates[1]))
        #expect(KumoroControlMatcher.match(target: "Resume", in: candidates) == .select(candidates[2]))
        #expect(KumoroControlMatcher.match(target: "Activ", in: candidates) == .ambiguous([candidates[0], candidates[1]]))
    }

    @Test func windowTargetingRejectsTinyOverlaysAndHandlesSplitNegativeRetinaAndMovedWindows() {
        func makeWin(_ id: CGWindowID, pid: pid_t, frame: CGRect, layer: Int = 0) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: pid,
                kCGWindowNumber as String: id,
                kCGWindowLayer as String: layer,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary,
            ]
        }

        // Generic tiny 66x20 and 66x30 helper overlays over a larger focused browser on negative-origin Retina display
        let browserRect = CGRect(x: -1440, y: 0, width: 1280, height: 800)
        let tinyBelowMin = CGRect(x: -1400, y: 20, width: 66, height: 20)
        let tinyAboveMin = CGRect(x: -1400, y: 20, width: 66, height: 30)
        let windows = [
            makeWin(1, pid: 100, frame: tinyBelowMin),
            makeWin(2, pid: 100, frame: tinyAboveMin),
            makeWin(3, pid: 100, frame: browserRect),
        ]
        let (result, diag) = KumoroWindowPick.diagnose(windows, pid: 100, focused: browserRect, app: "Browser", scope: "display", scale: 2.0)
        guard case .success(let picked) = result else {
            Issue.record("Browser window should beat tiny overlays")
            return
        }
        #expect(picked[kCGWindowNumber as String] as? CGWindowID == 3)
        #expect(diag.rejectedTinyOverlayCount == 1)
        #expect(diag.scale == 2.0)
        #expect(diag.chosenBounds == browserRect)

        // Moved window mismatch must reject rather than hit stale coordinates
        let moved = CGRect(x: 400, y: 200, width: 900, height: 700)
        if case .failure(.mismatch) = KumoroWindowPick.choose([makeWin(9, pid: 100, frame: CGRect(x: 0, y: 0, width: 300, height: 300))], pid: 100, focused: moved, app: "Browser") {} else {
            Issue.record("Non-overlapping moved window must fail with mismatch")
        }

        // Ambiguous same-sized windows where frontmost isn't matched first
        let sameA = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let other = CGRect(x: 500, y: 0, width: 800, height: 600)
        let ambigWindows = [
            makeWin(10, pid: 100, frame: other),
            makeWin(11, pid: 100, frame: sameA),
            makeWin(12, pid: 100, frame: sameA),
        ]
        if case .failure(.ambiguous) = KumoroWindowPick.choose(ambigWindows, pid: 100, focused: sameA, app: "Browser") {} else {
            Issue.record("Multiple matching windows behind another window must report ambiguous")
        }

        // Split display negative-origin assignment
        let main = KumoroDesktop.Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982))
        let left = KumoroDesktop.Display(id: 2, bounds: CGRect(x: -1920, y: -100, width: 1920, height: 1080))
        #expect(KumoroDesktop.display(for: browserRect, in: [main, left]) == 2)
    }
}
