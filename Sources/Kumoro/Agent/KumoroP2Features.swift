import Foundation

// MARK: - G3.1 (P2): User-approved repeatable workflows (never saves credentials or bypasses approvals)

struct KumoroRepeatableRoutine: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var templateSteps: [String] // Parameterized with {{key}} placeholders
    var requiredParameters: [String]
    var requiresApprovalEachRun: Bool = true
    var layoutSignature: String

    func preview(with values: [String: String]) -> Result<[String], KumoroRoutineError> {
        var rendered: [String] = []
        for param in requiredParameters {
            guard let v = values[param]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else {
                return .failure(.missingParameter(param))
            }
            if KumoroGate.looksLikeSecret(v) {
                return .failure(.secretRejected(param))
            }
        }
        for step in templateSteps {
            var line = step
            for (k, v) in values {
                line = line.replacingOccurrences(of: "{{\(k)}}", with: v)
            }
            if line.contains("{{") { return .failure(.missingParameter("unresolved placeholder")) }
            rendered.append(line)
        }
        return .success(rendered)
    }

    func canRun(currentLayoutSignature: String, approvalGrantedForRun: Bool) -> Result<Void, KumoroRoutineError> {
        guard currentLayoutSignature == layoutSignature else {
            return .failure(.layoutChangedPaused)
        }
        if requiresApprovalEachRun && !approvalGrantedForRun {
            return .failure(.approvalRequired)
        }
        return .success(())
    }
}

enum KumoroRoutineError: Error, Equatable, Sendable {
    case missingParameter(String)
    case secretRejected(String)
    case layoutChangedPaused
    case approvalRequired
    case credentialNotAllowed
}

struct KumoroRoutineLibrary: Equatable, Sendable {
    private(set) var routines: [KumoroRepeatableRoutine] = []
    private(set) var verifiedRunCounts: [String: Int] = [:]

    mutating func recordVerifiedRun(key: String) {
        verifiedRunCounts[key, default: 0] += 1
    }

    func shouldOfferSave(key: String) -> Bool {
        (verifiedRunCounts[key] ?? 0) >= 2
    }

    mutating func save(name: String, steps: [String], parameters: [String], layoutSignature: String) -> Result<KumoroRepeatableRoutine, KumoroRoutineError> {
        if steps.contains(where: { step in KumoroGate.secretWords.contains(where: { step.lowercased().contains($0) }) || KumoroGate.looksLikeSecret(step) }) {
            return .failure(.credentialNotAllowed)
        }
        let routine = KumoroRepeatableRoutine(
            id: UUID(), name: name, templateSteps: steps, requiredParameters: parameters,
            requiresApprovalEachRun: true, layoutSignature: layoutSignature
        )
        routines.append(routine)
        return .success(routine)
    }

    mutating func delete(id: UUID) {
        routines.removeAll { $0.id == id }
    }
}

// MARK: - G3.3 (P2): Continuous input & Reflex lab isolation metrics

struct KumoroReflexLedger: Equatable, Sendable {
    var cueLatenciesMs: [Double] = []
    var misses = 0
    var keyDowns = 0
    var keyUps = 0
    var buttonDowns = 0
    var buttonUps = 0
    var relativeMoves = 0
    var drags = 0
    var scrolls = 0
    var activeKeys: Set<String> = []
    var activeButtons: Set<String> = []
    var partialAttempt = false
    /// Kept strictly separate from human WPM!
    var syntheticCharsPerSecond: Double? = nil

    var releaseBalanced: Bool {
        keyDowns == keyUps && buttonDowns == buttonUps && activeKeys.isEmpty && activeButtons.isEmpty
    }

    var medianCueLatencyMs: Double? {
        guard !cueLatenciesMs.isEmpty else { return nil }
        let sorted = cueLatenciesMs.sorted()
        return sorted[sorted.count / 2]
    }

    mutating func holdChord(_ keys: [String]) {
        for k in keys where activeKeys.insert(k).inserted {
            keyDowns += 1
        }
    }

    mutating func releaseKey(_ key: String) {
        if activeKeys.remove(key) != nil { keyUps += 1 }
    }

    mutating func beginDrag(button: String = "left") {
        if activeButtons.insert(button).inserted {
            buttonDowns += 1
            drags += 1
        }
    }

    mutating func relativeMove() { relativeMoves += 1 }
    mutating func scroll() { scrolls += 1 }

    mutating func recordCueHit(latencyMs: Double) { cueLatenciesMs.append(max(0, latencyMs)) }
    mutating func recordMiss() { misses += 1 }

    mutating func stopMidHoldOrLostFocus(completedAllLevels: Bool = false) {
        keyUps += activeKeys.count
        activeKeys.removeAll()
        buttonUps += activeButtons.count
        activeButtons.removeAll()
        if !completedAllLevels {
            partialAttempt = true
        }
    }
}
