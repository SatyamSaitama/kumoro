import Foundation

/// One unified presentation state derived from the session across launcher, orb, workspace, menu, and voice.
/// Keeps the collapsed view to one action, target, and interrupt affordance, with non-color status cues.
enum KumoroPresentationState: Equatable, Sendable {
    case ready
    case working(action: String, target: String)
    case waiting(reason: String, elapsedSeconds: Int) // No fake percentage
    case needsChoice(question: String, candidates: [String])
    case review(destination: String, effect: String)
    case takeover(originalTarget: String)
    case partial(filled: Int, total: Int, submitted: Bool)
    case complete(summary: String, fileVerified: Bool, revealURL: URL?)

    var title: String {
        switch self {
        case .ready: "Ask Kumoro"
        case .working(let action, let target):
            target.isEmpty ? action : "\(action) · \(target)"
        case .waiting(let reason, let elapsed):
            elapsed > 0 ? "\(reason) (\(elapsed)s)" : reason
        case .needsChoice(let question, _): question
        case .review(let destination, _):
            destination.isEmpty ? "Review this action?" : "Submit this form to \(destination)?"
        case .takeover: "Paused because you switched windows"
        case .partial(let filled, let total, let submitted):
            submitted ? "\(filled) of \(total) fields filled." : "\(filled) of \(total) fields filled. Nothing submitted."
        case .complete(let summary, _, _): summary
        }
    }

    /// Non-color status indicator symbol name (usable by VoiceOver and high-contrast themes).
    var symbolName: String {
        switch self {
        case .ready: "sparkles"
        case .working: "arrow.triangle.2.circlepath"
        case .waiting: "clock"
        case .needsChoice: "questionmark.circle"
        case .review: "exclamationmark.shield"
        case .takeover: "hand.raised"
        case .partial: "checklist"
        case .complete: "checkmark.circle"
        }
    }

    /// Primary affordances exposed in this state. Stop remains reachable while active.
    var actions: [String] {
        switch self {
        case .ready: ["Type", "Speak", "Recent"]
        case .working: ["Change", "Pause", "Stop"]
        case .waiting: ["Check result", "Stop"]
        case .needsChoice: ["Choose", "Cancel"]
        case .review: ["Review changes", "Approve once", "Decline"]
        case .takeover: ["Recheck", "Resume", "Stop"]
        case .partial: ["Review remaining", "Finish manually"]
        case .complete(_, let fileVerified, let revealURL):
            (fileVerified && revealURL != nil) ? ["Reveal"] : ["Done"]
        }
    }

    var canRevealFile: Bool {
        if case .complete(_, let verified, let url) = self {
            return verified && url != nil
        }
        return false
    }

    static func derive(
        phase: KumoroPhase,
        goal: String?,
        scopeTitle: String,
        approval: KumoroApproval?,
        takeoverFrozen: Bool,
        pendingReceiptCheck: String?,
        elapsedSeconds: Int,
        reply: String?,
        partialProgress: (filled: Int, total: Int, submitted: Bool)? = nil,
        verifiedFileURL: URL? = nil
    ) -> Self {
        if let approval {
            return .review(destination: approval.destination.isEmpty ? scopeTitle : approval.destination,
                           effect: approval.effect.isEmpty ? approval.reason : approval.effect)
        }
        if takeoverFrozen {
            return .takeover(originalTarget: scopeTitle)
        }
        if let pendingReceiptCheck, !pendingReceiptCheck.isEmpty {
            return .waiting(reason: pendingReceiptCheck, elapsedSeconds: max(0, elapsedSeconds))
        }
        if let partialProgress {
            return .partial(filled: partialProgress.filled, total: partialProgress.total, submitted: partialProgress.submitted)
        }
        if phase == .working || phase == .thinking || phase == .pointing {
            return .working(action: goal ?? phase.pill, target: scopeTitle)
        }
        if let reply, reply.hasSuffix("?") {
            return .needsChoice(question: reply, candidates: [])
        }
        if let reply, !reply.isEmpty {
            return .complete(summary: reply, fileVerified: verifiedFileURL != nil, revealURL: verifiedFileURL)
        }
        return .ready
    }
}

/// Recoverable error record retained in session history after dismissal.
/// Never permits blind retry of a possibly completed write.
struct KumoroErrorRecord: Identifiable, Equatable, Sendable {
    enum RecoveryAction: String, Equatable, Sendable {
        case retry
        case checkResult
        case openSettings
        case dismissOnly
    }

    var id = UUID()
    var reason: String
    var at: Date = Date()
    var possiblyCompletedWrite: Bool
    var recovery: RecoveryAction
    var dismissed = false

    static func make(reason: String, possiblyCompletedWrite: Bool, needsPermission: Bool = false) -> Self {
        let action: RecoveryAction
        if possiblyCompletedWrite {
            action = .checkResult // NEVER blindly retry a possibly completed write!
        } else if needsPermission {
            action = .openSettings
        } else {
            action = .retry
        }
        return Self(reason: reason, possiblyCompletedWrite: possiblyCompletedWrite, recovery: action)
    }
}

/// Collapses duplicate banners so captions and warnings never stack or shift the input field.
enum KumoroBannerDeduper {
    static func collapse(_ messages: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for msg in messages {
            let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = KumoroControlMatcher.normalize(trimmed)
            if seen.insert(key).inserted {
                out.append(trimmed)
            }
        }
        return out
    }
}

/// Prevents double Return, repeated hotkey, and stale speech finals from creating duplicate tasks.
struct KumoroSubmitDeduper: Equatable, Sendable {
    let windowSeconds: TimeInterval
    private(set) var lastNormalized: String?
    private(set) var lastAt: TimeInterval = -.infinity

    init(windowSeconds: TimeInterval = 0.45) {
        self.windowSeconds = windowSeconds
    }

    mutating func shouldAccept(_ raw: String, at now: TimeInterval) -> Bool {
        let norm = KumoroControlMatcher.normalize(raw)
        guard !norm.isEmpty else { return false }
        if lastNormalized == norm, now - lastAt < windowSeconds, now >= lastAt {
            return false
        }
        lastNormalized = norm
        lastAt = now
        return true
    }
}
