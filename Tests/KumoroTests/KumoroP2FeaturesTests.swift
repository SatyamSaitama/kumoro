import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroP2FeaturesTests {
    @Test func repeatableWorkflowsRequireRepeatSuccessParameterizeRejectSecretsAndRecheckLayout() {
        var library = KumoroRoutineLibrary()
        library.recordVerifiedRun(key: "expense-export")
        #expect(!library.shouldOfferSave(key: "expense-export"))
        library.recordVerifiedRun(key: "expense-export")
        #expect(library.shouldOfferSave(key: "expense-export"))

        // Rejects saving credentials
        if case .failure(.credentialNotAllowed) = library.save(name: "Bad", steps: ["Enter password in login"], parameters: [], layoutSignature: "v1") {} else {
            Issue.record("Must reject saving credential steps")
        }

        guard case .success(let saved) = library.save(
            name: "Create Report",
            steps: ["Set City to {{city}}", "Save {{file}}"],
            parameters: ["city", "file"],
            layoutSignature: "layout-v1"
        ) else {
            Issue.record("Valid routine should save")
            return
        }

        // Preview substitutes safe parameters and rejects secrets/missing values
        #expect(saved.preview(with: ["city": "Lyon", "file": "q4.txt"]) == .success(["Set City to Lyon", "Save q4.txt"]))
        if case .failure(.missingParameter) = saved.preview(with: ["city": "Lyon"]) {} else { Issue.record("Missing parameter must fail") }
        if case .failure(.layoutChangedPaused) = saved.canRun(currentLayoutSignature: "layout-v2", approvalGrantedForRun: true) {} else {
            Issue.record("Changed layout must pause")
        }
        if case .failure(.approvalRequired) = saved.canRun(currentLayoutSignature: "layout-v1", approvalGrantedForRun: false) {} else {
            Issue.record("Must re-approve each run")
        }
        if case .success = saved.canRun(currentLayoutSignature: "layout-v1", approvalGrantedForRun: true) {} else {
            Issue.record("Matching layout with approval should run")
        }

        library.delete(id: saved.id)
        #expect(library.routines.isEmpty)
    }

    @Test func reflexLedgerTracksBalanceMidHoldStopAndKeepsSyntheticRateSeparate() {
        var ledger = KumoroReflexLedger()
        ledger.holdChord(["w", "d"])
        ledger.beginDrag()
        ledger.relativeMove()
        ledger.scroll()
        ledger.recordCueHit(latencyMs: 92)
        ledger.recordCueHit(latencyMs: 118)
        ledger.recordMiss()
        #expect(!ledger.releaseBalanced)
        ledger.syntheticCharsPerSecond = 28.0 // Explicitly separate from human WPM

        // Stop mid-hold releases every held key and button and marks partial attempt
        ledger.stopMidHoldOrLostFocus(completedAllLevels: false)
        #expect(ledger.releaseBalanced)
        #expect(ledger.partialAttempt)
        #expect(ledger.medianCueLatencyMs == 118)
        #expect(ledger.misses == 1)
    }
}
