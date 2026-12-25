import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroLatencyTests {
    @Test func fieldBatchSharesEquivalentKeyBatchesReadsAndNeverRestartsPartialPlan() {
        let k1 = KumoroFieldBatch.equivalentKey(for: "Enter Lyon 42 in City without submitting")
        let k2 = KumoroFieldBatch.equivalentKey(for: "Set City to Lyon 42 without submitting")
        #expect(k1 == k2)

        let ops: [KumoroTypedFormOp] = [
            .init(kind: .textField, label: "City", value: "Lyon", dependsOnPrevious: false),
            .init(kind: .radioSelect, label: "Weekly", value: "true", dependsOnPrevious: false),
            .init(kind: .dialogApply, label: "Apply", value: "Sam", dependsOnPrevious: true),
        ]
        var readCalls = 0
        let ok = KumoroFieldBatch.execute(
            ops,
            batchRead: { labels in readCalls += 1; return Dictionary(uniqueKeysWithValues: labels.map { ($0, Optional("ok")) }) },
            applyAndVerify: { _ in true }
        )
        #expect(readCalls == 1)
        #expect(ok == .completed(applied: 3, readBatches: 1))

        // Unknown/missing control falls back before any mutation
        var mutations = 0
        let fallback = KumoroFieldBatch.execute(
            ops,
            batchRead: { _ in ["City": "ok", "Weekly": nil] },
            applyAndVerify: { _ in mutations += 1; return true }
        )
        #expect(mutations == 0)
        #expect(fallback == .fallbackBeforeMutation(reason: "missing_control_before_mutation"))

        // Failure on dependent edit stops partially without restarting
        var appliedLabels: [String] = []
        let partial = KumoroFieldBatch.execute(
            ops,
            batchRead: { labels in Dictionary(uniqueKeysWithValues: labels.map { ($0, Optional("ok")) }) },
            applyAndVerify: { op in
                appliedLabels.append(op.label)
                return op.kind != .dialogApply
            }
        )
        #expect(partial == .stoppedPartial(applied: 2, failedAt: 2, reason: "dependent_edit_unverified"))
        #expect(appliedLabels == ["City", "Weekly", "Apply"])
    }

    @Test func settleWaitHandlesDelayedPaintEndlessSpinnerAndCancellation() {
        // Delayed paint finishes as soon as proof arrives
        var t = 0
        var calls = 0
        let paint = KumoroSettleWait.wait(
            timeoutMs: 900, pollStepMs: 30, maxUnchanged: 5,
            nowMs: { t }, isCancelled: { false },
            sample: { calls += 1; return (proofReady: calls == 3, viewportSignature: "v\(calls)", spinnerOnly: false) },
            advance: { t += $0 }
        )
        #expect(paint.reason == .targetProof)
        #expect(paint.polls == 3)
        #expect(paint.elapsedMs == 60)

        // Endless spinner stops promptly via unchangedViewport instead of spinning to deadline
        t = 0
        let spinner = KumoroSettleWait.wait(
            timeoutMs: 900, pollStepMs: 30, maxUnchanged: 4,
            nowMs: { t }, isCancelled: { false },
            sample: { (proofReady: false, viewportSignature: "spin-\(t)", spinnerOnly: true) },
            advance: { t += $0 }
        )
        #expect(spinner.reason == .unchangedViewport)
        #expect(spinner.elapsedMs < 900)

        // Cancellation exits immediately
        t = 0
        let cancelled = KumoroSettleWait.wait(
            timeoutMs: 900, pollStepMs: 30, maxUnchanged: 5,
            nowMs: { t }, isCancelled: { true },
            sample: { (false, "a", false) }, advance: { t += $0 }
        )
        #expect(cancelled.reason == .cancelled)
        #expect(cancelled.polls == 0)
    }

    @Test func observationCacheReusesStableRevisionAndNeverCrossesPrivacyBoundary() {
        var cache = KumoroObservationCache()
        let key = KumoroObservationKey(revision: 4, scopeID: "w1", windowID: 10, focusID: 99, displayID: 1,
                                        privacyEpoch: 2, permission: .pauseOnRisk, contentStamp: 7)
        #expect(cache.fetch(for: key, privacyPaused: false) == nil)
        cache.store(.init(key: key, byteCount: 42_000, labelsUncertain: false, usedSharpCrop: false), privacyPaused: false)

        // Stable revision hits cache and saves bytes
        #expect(cache.fetch(for: key, privacyPaused: false) != nil)
        #expect(cache.hits == 1 && cache.savedBytes == 42_000)

        // Changing content/focus/privacy invalidates immediately
        var changed = key; changed.contentStamp = 8
        #expect(cache.fetch(for: changed, privacyPaused: false) == nil)
        #expect(cache.fetch(for: key, privacyPaused: true) == nil)
        #expect(cache.current == nil)
        #expect(KumoroObservationCache.needsSharpCrop(labelsUncertain: true))
        #expect(!KumoroObservationCache.needsSharpCrop(labelsUncertain: false))
    }

    @Test func contextTrimKeepsRelevantControlsAndBlocksStreamedIrreversibleActions() {
        let lines = (0..<120).map { "e\($0) Static filler row \($0)" } + [
            "e200 [text field] City @ 200,120",
            "e201 [button] Submit @ 200,180",
        ]
        let trimmed = KumoroContextTrim.trim(lines: lines, goal: "Enter Lyon in City without submitting", maxBytes: 500)
        #expect(trimmed.lines.contains { $0.contains("City") })
        #expect(trimmed.dropped > 0)
        #expect(!KumoroContextTrim.allowsIrreversibleAction(isFinalTranscript: false, isStreamedFragment: false))
        #expect(!KumoroContextTrim.allowsIrreversibleAction(isFinalTranscript: true, isStreamedFragment: true))
        #expect(KumoroContextTrim.allowsIrreversibleAction(isFinalTranscript: true, isStreamedFragment: false))
    }

    @Test func resourceBudgetBoundsFramesAndSurvivesTwentyOpenCloseCycles() {
        var budget = KumoroResourceBudget(maxRetainedFrames: 6)
        #expect(!budget.optionalWorkInitialized)
        for _ in 0..<20 {
            budget.openSession()
            for _ in 0..<15 { budget.retainFrame() }
            #expect(budget.retainedFrames == 6)
            budget.closeSession()
            #expect(budget.activeStreams == 0)
            #expect(budget.activeWatchers == 0)
            #expect(budget.retainedFrames == 0)
        }
        #expect(budget.peakStreams == 1)
        #expect(!KumoroResourceBudget.mayTerminateProcess(pid: 9999, ownedPIDs: [1234]))
        #expect(KumoroResourceBudget.mayTerminateProcess(pid: 1234, ownedPIDs: [1234]))
    }

    @Test func syntheticLatencyMicroBenchmeetsWarmTargets() {
        // Synthetic in-process micro-benchmark only (NOT a live desktop measurement).
        var ackSamplesMs: [Double] = []
        var stopSamplesMs: [Double] = []
        var fieldParseSamplesMs: [Double] = []

        for i in 0..<25 {
            var guardState = KumoroDispatchGuard()
            let t0 = ProcessInfo.processInfo.systemUptime
            guardState.beginTask(at: t0)
            _ = guardState.beginCorrection(target: nil, at: t0)
            ackSamplesMs.append((ProcessInfo.processInfo.systemUptime - t0) * 1000)

            let t1 = ProcessInfo.processInfo.systemUptime
            guardState.holdKey("w")
            guardState.stop()
            stopSamplesMs.append((ProcessInfo.processInfo.systemUptime - t1) * 1000)

            let t2 = ProcessInfo.processInfo.systemUptime
            _ = KumoroFieldCommand.parse("Enter Lyon \(i) in City without submitting")
            fieldParseSamplesMs.append((ProcessInfo.processInfo.systemUptime - t2) * 1000)
        }
        func p95(_ xs: [Double]) -> Double {
            let s = xs.sorted()
            return s[Int(ceil(0.95 * Double(s.count))) - 1]
        }
        #expect(p95(ackSamplesMs) <= 100.0)
        #expect(p95(stopSamplesMs) <= 150.0)
        #expect(fieldParseSamplesMs.sorted()[fieldParseSamplesMs.count / 2] <= 1000.0)
    }
}
