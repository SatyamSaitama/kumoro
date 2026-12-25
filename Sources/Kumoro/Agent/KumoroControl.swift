import CryptoKit
import Foundation

/// Distinguishes changing the active task, queueing a follow-up, and stopping immediately.
enum KumoroTaskIntent: Equatable, Sendable {
    case stop
    case addNext(String)
    case changeCurrent(String)

    static func classify(_ raw: String, hasActiveTask: Bool) -> Self {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = KumoroGate.normalized(trimmed)
        if ["stop", "stop please", "please stop", "cancel", "halt", "abort", "never mind", "nevermind"].contains(norm) {
            return .stop
        }
        let queuePrefixes = ["add next:", "add next ", "queue:", "queue ", "after this,", "after this ", "next task:"]
        let lower = trimmed.lowercased()
        for prefix in queuePrefixes {
            if lower.hasPrefix(prefix) {
                let body = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    return .addNext(body)
                }
            }
        }
        if !hasActiveTask {
            return .changeCurrent(trimmed)
        }
        return .changeCurrent(trimmed)
    }
}

/// An explicit follow-up task queued by the user. Stop always prevents automatic start.
struct KumoroQueuedTask: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var text: String
    var createdAt: Date = Date()
    var sensitive: Bool = false
}

/// Non-content focus trace for debugging and deterministic race tests.
/// Never records typed characters, window titles, URLs, or clipboard text.
struct KumoroFocusEvent: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case beginCorrection
        case focusConfirmed
        case focusRejected
        case passThroughBlocked
        case passThroughAllowed
        case released
        case draftPreserved
        case userAppSwitch
        case submitRestored
        case submitRejected
        case cancelled
        case deferredFocusDropped
    }

    var at: TimeInterval
    var kind: Kind
    var revision: Int
    var token: UInt64
    var panelKey: Bool
    var editorFocused: Bool
    var firstResponderClass: String
}

struct KumoroFocusTrace: Equatable, Sendable {
    static let maxEvents = 256
    private(set) var events: [KumoroFocusEvent] = []

    mutating func append(_ event: KumoroFocusEvent) {
        if events.count >= Self.maxEvents {
            events.removeFirst(events.count - Self.maxEvents + 1)
        }
        events.append(event)
    }

    mutating func clear() { events.removeAll() }
}

/// Exclusive composer ownership for mid-task corrections.
/// While owned, outgoing dispatch and pass-through focus release are suspended so correction typing
/// cannot leak into the target app. Deferred focus checks are bound to `token`.
struct KumoroComposerState: Equatable {
    private(set) var isOwned = false
    private(set) var token: UInt64 = 0
    private(set) var ownerRevision = 0
    private(set) var targetAnchor: KumoroAnchor?
    private(set) var draft = ""
    private(set) var panelKey = false
    private(set) var editorFocused = false
    private(set) var userSwitchedAway = false
    var trace = KumoroFocusTrace()

    /// Only show "Type a correction" when BOTH the panel and actual editor hold focus.
    var readyForTyping: Bool { isOwned && panelKey && editorFocused && !userSwitchedAway }

    var promptHint: String {
        if !isOwned { return "Ask Kumoro" }
        return readyForTyping ? "Type a correction" : "Click to focus correction"
    }

    @discardableResult
    mutating func beginCorrection(target: KumoroAnchor?, revision: Int, at now: TimeInterval) -> UInt64 {
        token &+= 1
        isOwned = true
        ownerRevision = revision
        targetAnchor = target
        panelKey = false
        editorFocused = false
        userSwitchedAway = false
        trace.append(.init(at: now, kind: .beginCorrection, revision: revision, token: token,
                           panelKey: false, editorFocused: false, firstResponderClass: ""))
        return token
    }

    /// Confirms actual panel and editor focus for `token`. Stale tokens are ignored.
    @discardableResult
    mutating func confirmFocus(token candidate: UInt64, panelKey: Bool, editorFocused: Bool,
                               firstResponderClass: String, at now: TimeInterval) -> Bool {
        guard isOwned, candidate == token, !userSwitchedAway else {
            trace.append(.init(at: now, kind: .deferredFocusDropped, revision: ownerRevision, token: candidate,
                               panelKey: panelKey, editorFocused: editorFocused, firstResponderClass: firstResponderClass))
            return false
        }
        self.panelKey = panelKey
        self.editorFocused = editorFocused
        trace.append(.init(at: now, kind: (panelKey && editorFocused) ? .focusConfirmed : .focusRejected,
                           revision: ownerRevision, token: token, panelKey: panelKey,
                           editorFocused: editorFocused, firstResponderClass: firstResponderClass))
        return readyForTyping
    }

    mutating func saveDraft(_ text: String, at now: TimeInterval) {
        draft = text
        if !text.isEmpty {
            trace.append(.init(at: now, kind: .draftPreserved, revision: ownerRevision, token: token,
                               panelKey: panelKey, editorFocused: editorFocused, firstResponderClass: ""))
        }
    }

    /// Pass-through focus release must never run while the composer owns keyboard input.
    mutating func canPassThrough(at now: TimeInterval) -> Bool {
        let allowed = !isOwned
        trace.append(.init(at: now, kind: allowed ? .passThroughAllowed : .passThroughBlocked,
                           revision: ownerRevision, token: token, panelKey: panelKey,
                           editorFocused: editorFocused, firstResponderClass: ""))
        return allowed
    }

    /// Called when the user intentionally switches to another app. Drops ownership without stealing focus back.
    mutating func noteUserAppSwitch(at now: TimeInterval) {
        guard isOwned else { return }
        userSwitchedAway = true
        panelKey = false
        editorFocused = false
        isOwned = false
        token &+= 1 // invalidates any pending deferred focus retries
        trace.append(.init(at: now, kind: .userAppSwitch, revision: ownerRevision, token: token,
                           panelKey: false, editorFocused: false, firstResponderClass: ""))
    }

    /// Cancels correction ownership while preserving the draft.
    @discardableResult
    mutating func cancel(token candidate: UInt64? = nil, at now: TimeInterval) -> Bool {
        if let candidate, candidate != token {
            trace.append(.init(at: now, kind: .deferredFocusDropped, revision: ownerRevision, token: candidate,
                               panelKey: panelKey, editorFocused: editorFocused, firstResponderClass: ""))
            return false
        }
        let prev = token
        isOwned = false
        panelKey = false
        editorFocused = false
        userSwitchedAway = false
        token &+= 1
        trace.append(.init(at: now, kind: .cancelled, revision: ownerRevision, token: prev,
                           panelKey: false, editorFocused: false, firstResponderClass: ""))
        return true
    }

    enum SubmitResult: Equatable {
        case accepted(text: String, target: KumoroAnchor?)
        case rejectedTargetDrifted(String)
        case staleToken
        case empty
    }

    /// Validates token and target anchor before releasing ownership and resuming dispatch.
    /// Keeps `draft` intact on target drift or stale token.
    mutating func submit(token candidate: UInt64, text: String, currentAnchor: KumoroAnchor?,
                         requireSameTarget: Bool, at now: TimeInterval) -> SubmitResult {
        guard isOwned, candidate == token else {
            trace.append(.init(at: now, kind: .deferredFocusDropped, revision: ownerRevision, token: candidate,
                               panelKey: panelKey, editorFocused: editorFocused, firstResponderClass: ""))
            return .staleToken
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return .empty }
        draft = text
        if requireSameTarget, let target = targetAnchor, let problem = target.drift(to: currentAnchor, strict: true) {
            trace.append(.init(at: now, kind: .submitRejected, revision: ownerRevision, token: token,
                               panelKey: panelKey, editorFocused: editorFocused, firstResponderClass: ""))
            return .rejectedTargetDrifted(problem)
        }
        let target = targetAnchor
        draft = ""
        isOwned = false
        panelKey = false
        editorFocused = false
        userSwitchedAway = false
        token &+= 1
        trace.append(.init(at: now, kind: .submitRestored, revision: ownerRevision, token: token,
                           panelKey: false, editorFocused: false, firstResponderClass: ""))
        return .accepted(text: clean, target: target)
    }
}

/// Non-secret approval payload digest and validity verifier (30s expiry, target, payload, revision, privacy, permission).
enum KumoroApprovalGuard {
    static let expirySeconds: TimeInterval = 30

    static func digest(step: KumoroStep?, destination: String, effect: String, label: String) -> String {
        let canonical = [
            step.map { String(describing: $0) } ?? "none",
            destination,
            effect,
            label,
        ].joined(separator: "\u{1F}")
        let hash = SHA256.hash(data: Data(canonical.utf8))
        return hash.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func isStillAuthorized(
        requestedAt: TimeInterval,
        now: TimeInterval,
        approvalRevision: Int,
        currentRevision: Int,
        approvalPermission: KumoroPermission,
        currentPermission: KumoroPermission,
        approvalPrivacyEpoch: Int,
        currentPrivacyEpoch: Int,
        privacyPaused: Bool,
        approvalDigest: String,
        currentDigest: String,
        approvalAnchor: KumoroAnchor?,
        currentAnchor: KumoroAnchor?,
        approvalFocus: Int?,
        currentFocus: Int?,
        requireAnchor: Bool
    ) -> Bool {
        guard now - requestedAt < expirySeconds, now >= requestedAt else { return false }
        guard approvalRevision == currentRevision else { return false }
        guard approvalPermission == currentPermission, currentPermission != .observeOnly else { return false }
        guard approvalPrivacyEpoch == currentPrivacyEpoch, !privacyPaused else { return false }
        guard !approvalDigest.isEmpty, approvalDigest == currentDigest else { return false }
        if let approvalFocus, approvalFocus != currentFocus { return false }
        if requireAnchor {
            guard let approvalAnchor, approvalAnchor.window != nil,
                  approvalAnchor.drift(to: currentAnchor, strict: true) == nil else { return false }
        } else if let approvalAnchor, approvalAnchor.drift(to: currentAnchor, strict: true) != nil {
            return false
        }
        return true
    }
}

/// Deterministic coordinator for fake-clock interleaving tests covering corrections, stop, takeover, and releases.
struct KumoroDispatchGuard {
    private(set) var revision = 0
    private(set) var heldKeys: Set<String> = []
    private(set) var heldButtons: Set<String> = []
    private(set) var releaseCount = 0
    private(set) var dispatchedAfterStop = 0
    private(set) var stopped = false
    private(set) var takeoverFrozen = false
    var composer = KumoroComposerState()

    mutating func beginTask(at now: TimeInterval) {
        revision &+= 1
        stopped = false
        takeoverFrozen = false
        _ = now
    }

    mutating func holdKey(_ key: String) {
        guard !stopped, !takeoverFrozen, !composer.isOwned else { return }
        heldKeys.insert(key)
    }

    mutating func holdButton(_ button: String) {
        guard !stopped, !takeoverFrozen, !composer.isOwned else { return }
        heldButtons.insert(button)
    }

    /// Drains all held keys and buttons exactly once per held set.
    mutating func drainHeldOnce() {
        guard !heldKeys.isEmpty || !heldButtons.isEmpty else { return }
        heldKeys.removeAll()
        heldButtons.removeAll()
        releaseCount += 1
    }

    @discardableResult
    mutating func beginCorrection(target: KumoroAnchor?, at now: TimeInterval) -> UInt64 {
        revision &+= 1
        drainHeldOnce()
        return composer.beginCorrection(target: target, revision: revision, at: now)
    }

    mutating func stop() {
        stopped = true
        revision &+= 1
        drainHeldOnce()
        composer.cancel(at: 0)
    }

    mutating func takeover() {
        takeoverFrozen = true
        revision &+= 1
        drainHeldOnce()
    }

    mutating func canDispatch(revision candidate: Int) -> Bool {
        if stopped || takeoverFrozen || composer.isOwned || candidate != revision {
            if stopped { dispatchedAfterStop += 1 }
            return false
        }
        return true
    }
}
