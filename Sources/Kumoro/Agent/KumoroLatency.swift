import Foundation

// MARK: - D1: Typed field / list / radio / dialog batching with partial-plan safety

struct KumoroTypedFormOp: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case textField
        case listSelect
        case radioSelect
        case dialogApply
        case checkboxSet
    }

    let kind: Kind
    let label: String
    let value: String
    let dependsOnPrevious: Bool
}

enum KumoroFieldBatch {
    struct Plan: Equatable, Sendable {
        let ops: [KumoroTypedFormOp]
        let equivalentKey: String
    }

    enum Outcome: Equatable, Sendable {
        case completed(applied: Int, readBatches: Int)
        case fallbackBeforeMutation(reason: String)
        case stoppedPartial(applied: Int, failedAt: Int, reason: String)
    }

    /// Normalizes equivalent paraphrases (e.g. "set City to Lyon" / "enter Lyon in City") to share safe resolution.
    /// Actual target binding is ALWAYS rechecked before mutation.
    static func equivalentKey(for raw: String) -> String {
        if let field = KumoroFieldCommand.parse(raw) {
            return "field|\(KumoroControlMatcher.normalize(field.label))|\(KumoroControlMatcher.normalize(field.value))"
        }
        return "raw|\(KumoroControlMatcher.normalize(raw))"
    }

    /// Runs independent reads in one batch, then executes each edit verifying success.
    /// Never restarts a partially executed plan; unknown intents fall back before mutation.
    static func execute(
        _ ops: [KumoroTypedFormOp],
        batchRead: ([String]) -> [String: String?],
        applyAndVerify: (KumoroTypedFormOp) -> Bool
    ) -> Outcome {
        guard !ops.isEmpty else { return .fallbackBeforeMutation(reason: "empty_plan") }
        let independentLabels = ops.filter { !$0.dependsOnPrevious }.map(\.label)
        let snapshot = independentLabels.isEmpty ? [:] : batchRead(independentLabels)
        for label in independentLabels {
            guard let entry = snapshot[label], entry != nil else {
                return .fallbackBeforeMutation(reason: "missing_control_before_mutation")
            }
        }
        var applied = 0
        for (idx, op) in ops.enumerated() {
            guard applyAndVerify(op) else {
                if applied == 0 {
                    return .fallbackBeforeMutation(reason: "first_op_unverified")
                }
                // Never restart a partially executed plan!
                return .stoppedPartial(applied: applied, failedAt: idx, reason: "dependent_edit_unverified")
            }
            applied += 1
        }
        return .completed(applied: applied, readBatches: independentLabels.isEmpty ? 0 : 1)
    }
}

// MARK: - D2: Event-driven bounded settle wait (replaces idle sleeps)

struct KumoroSettleResult: Equatable, Sendable {
    enum StopReason: String, Equatable, Sendable {
        case targetProof
        case cancelled
        case deadline
        case unchangedViewport
    }

    let reason: StopReason
    let polls: Int
    let frameChanges: Int
    let elapsedMs: Int
}

enum KumoroSettleWait {
    /// Stops immediately on fresh target proof, cancellation, deadline, or repeated unchanged viewport.
    /// Handles delayed paint, endless spinners, and recycled rows without burning CPU in blind sleeps.
    static func wait(
        timeoutMs: Int = 900,
        pollStepMs: Int = 30,
        maxUnchanged: Int = 5,
        nowMs: () -> Int,
        isCancelled: () -> Bool,
        sample: () -> (proofReady: Bool, viewportSignature: String, spinnerOnly: Bool),
        advance: (Int) -> Void
    ) -> KumoroSettleResult {
        let start = nowMs()
        var polls = 0
        var frameChanges = 0
        var unchangedStreak = 0
        var lastSignature: String?

        while true {
            if isCancelled() {
                return KumoroSettleResult(reason: .cancelled, polls: polls, frameChanges: frameChanges, elapsedMs: max(0, nowMs() - start))
            }
            let obs = sample()
            polls += 1
            if obs.proofReady {
                return KumoroSettleResult(reason: .targetProof, polls: polls, frameChanges: frameChanges, elapsedMs: max(0, nowMs() - start))
            }
            if let last = lastSignature, last == obs.viewportSignature || obs.spinnerOnly {
                unchangedStreak += 1
            } else if lastSignature != nil {
                frameChanges += 1
                unchangedStreak = 0
            }
            lastSignature = obs.viewportSignature

            if unchangedStreak >= maxUnchanged {
                return KumoroSettleResult(reason: .unchangedViewport, polls: polls, frameChanges: frameChanges, elapsedMs: max(0, nowMs() - start))
            }
            if nowMs() - start >= timeoutMs {
                return KumoroSettleResult(reason: .deadline, polls: polls, frameChanges: frameChanges, elapsedMs: max(0, nowMs() - start))
            }
            advance(pollStepMs)
        }
    }
}

// MARK: - D3: Authorized observation cache per stable revision

struct KumoroObservationKey: Equatable, Sendable {
    var revision: Int
    var scopeID: String
    var windowID: UInt32?
    var focusID: Int
    var displayID: UInt32
    var privacyEpoch: Int
    var permission: KumoroPermission
    var contentStamp: Int
}

struct KumoroObservationEntry: Equatable, Sendable {
    let key: KumoroObservationKey
    let byteCount: Int
    let labelsUncertain: Bool
    let usedSharpCrop: Bool
}

struct KumoroObservationCache: Equatable, Sendable {
    private(set) var current: KumoroObservationEntry?
    private(set) var hits = 0
    private(set) var misses = 0
    private(set) var savedBytes = 0
    private(set) var staleRejections = 0

    /// Returns a cached observation only when every revision/focus/display/permission/privacy field matches.
    mutating func fetch(for key: KumoroObservationKey, privacyPaused: Bool) -> KumoroObservationEntry? {
        guard !privacyPaused else {
            invalidate()
            staleRejections += 1
            return nil
        }
        if let current, current.key == key, !current.labelsUncertain {
            hits += 1
            savedBytes += current.byteCount
            return current
        }
        if current != nil { staleRejections += 1 }
        misses += 1
        return nil
    }

    mutating func store(_ entry: KumoroObservationEntry, privacyPaused: Bool) {
        guard !privacyPaused else { invalidate(); return }
        current = entry
    }

    /// Requests a sharper crop only when labels were uncertain.
    static func needsSharpCrop(labelsUncertain: Bool) -> Bool {
        labelsUncertain
    }

    mutating func invalidate() {
        current = nil
    }
}

// MARK: - D4: Context trimming & streaming safety

enum KumoroContextTrim {
    /// Retains only controls matching task keywords, interactive roles, or recently changed lines,
    /// capped to `maxBytes`. Never drops interactive fields or buttons with matching tokens.
    static func trim(lines: [String], goal: String, previousLines: [String] = [], maxBytes: Int = 6000) -> (lines: [String], dropped: Int) {
        let keywords = Set(KumoroControlMatcher.normalize(goal)
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count >= 3 })
        let previousSet = Set(previousLines)

        var prioritized: [String] = []
        var secondary: [String] = []
        for line in lines {
            let norm = KumoroControlMatcher.normalize(line)
            let isRelevant = !keywords.isEmpty && keywords.contains { norm.contains($0) }
            let isChanged = !previousSet.isEmpty && !previousSet.contains(line)
            let isInteractive = line.contains("[button]") || line.contains("[text") || line.contains("[search") || line.contains("[checkbox]") || line.contains("[radio]")
            if isRelevant || isChanged {
                prioritized.append(line)
            } else if isInteractive || previousSet.isEmpty {
                secondary.append(line)
            }
        }
        var kept: [String] = []
        var bytes = 0
        for line in prioritized + secondary {
            let cost = line.utf8.count + 1
            if bytes + cost > maxBytes { continue }
            kept.append(line)
            bytes += cost
        }
        return (kept, max(0, lines.count - kept.count))
    }

    /// Partial speech or streamed model fragments may NEVER trigger irreversible actions.
    static func allowsIrreversibleAction(isFinalTranscript: Bool, isStreamedFragment: Bool) -> Bool {
        isFinalTranscript && !isStreamedFragment
    }
}

// MARK: - D5: Bounded frame retention & stream/watcher lifecycle accounting

struct KumoroResourceBudget: Equatable, Sendable {
    let maxRetainedFrames: Int
    private(set) var retainedFrames = 0
    private(set) var activeStreams = 0
    private(set) var activeWatchers = 0
    private(set) var peakStreams = 0
    private(set) var optionalWorkInitialized = false

    init(maxRetainedFrames: Int = 6) {
        self.maxRetainedFrames = max(1, maxRetainedFrames)
    }

    mutating func retainFrame() {
        retainedFrames = min(maxRetainedFrames, retainedFrames + 1)
    }

    mutating func openSession() {
        activeStreams += 1
        activeWatchers += 1
        peakStreams = max(peakStreams, activeStreams)
    }

    mutating func closeSession() {
        activeStreams = max(0, activeStreams - 1)
        activeWatchers = max(0, activeWatchers - 1)
        retainedFrames = 0
    }

    mutating func requestOptionalWork() {
        optionalWorkInitialized = true
    }

    /// Never quit an unrelated external model server (only PIDs explicitly spawned and owned by Kumoro).
    static func mayTerminateProcess(pid: Int32, ownedPIDs: Set<Int32>) -> Bool {
        pid > 0 && ownedPIDs.contains(pid)
    }
}

extension KumoroFieldBatch {
    /// Only complete assignments with an explicit no-submit boundary can
    /// use this path. Reject repeated labels, compound values and secrets.
    static func assignments(_ raw: String) -> [KumoroFieldCommand]? {
        guard let suffix = raw.range(of: #"(?i) without submitting[.!]?$"#, options: .regularExpression) else { return nil }
        let parts = raw[..<suffix.lowerBound].components(separatedBy: ";")
        guard (2...8).contains(parts.count) else { return nil }
        var seen = Set<String>()
        var edits: [KumoroFieldCommand] = []
        for part in parts {
            guard let edit = KumoroFieldCommand.parse(String(part) + " without submitting"),
                  seen.insert(edit.label.lowercased()).inserted,
                  !KumoroGate.secretWords.contains(where: { KumoroGate.mentions(edit.label, $0) }) else { return nil }
            edits.append(edit)
        }
        return edits
    }
}
