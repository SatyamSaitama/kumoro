import AppKit
import Foundation

/// Distinguishes completed, deliberately skipped, and interrupted onboarding across launches.
enum KumoroOnboardingStatus: Equatable, Sendable {
    case notStarted
    case inProgress(step: Int)
    case deliberatelySkipped
    case completed
}

/// Persistent onboarding state compatible with legacy `kumoro.onboarding.done` and `launchedBefore`.
struct KumoroOnboardingStore {
    static let doneKey = "kumoro.onboarding.done"
    static let statusKey = "kumoro.onboarding.status"
    static let stepKey = "kumoro.onboarding.step"
    static let launchedKey = "launchedBefore"

    private var lastStep: Int { KumoroOnboardingStep.allCases.count - 1 }
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var status: KumoroOnboardingStatus {
        if let raw = defaults.string(forKey: Self.statusKey) {
            switch raw {
            case "completed": return .completed
            case "skipped": return .deliberatelySkipped
            case "inProgress": return .inProgress(step: max(0, min(lastStep, defaults.integer(forKey: Self.stepKey))))
            default: break
            }
        }
        // Upgrade compatibility: existing users with doneKey == true stay completed.
        if defaults.bool(forKey: Self.doneKey) {
            return .completed
        }
        return .notStarted
    }

    func recordStep(_ step: Int) {
        let clamped = max(0, min(lastStep, step))
        guard status != .completed else { return }
        defaults.set("inProgress", forKey: Self.statusKey)
        defaults.set(clamped, forKey: Self.stepKey)
        defaults.set(false, forKey: Self.doneKey)
    }

    func markSkipped(at step: Int) {
        defaults.set("skipped", forKey: Self.statusKey)
        defaults.set(max(0, min(lastStep, step)), forKey: Self.stepKey)
        defaults.set(true, forKey: Self.doneKey)
    }

    func markCompleted() {
        defaults.set("completed", forKey: Self.statusKey)
        defaults.set(lastStep, forKey: Self.stepKey)
        defaults.set(true, forKey: Self.doneKey)
    }

    /// Back to one step after setup was over, for a permission that's missing.
    func reopen(at step: KumoroOnboardingStep) {
        defaults.set("inProgress", forKey: Self.statusKey)
        defaults.set(step.rawValue, forKey: Self.stepKey)
    }

    func resumeStep() -> Int {
        switch status {
        case .inProgress(let step): return step
        case .deliberatelySkipped: return defaults.integer(forKey: Self.stepKey)
        case .notStarted, .completed: return 0
        }
    }

    /// Shows onboarding on clean install AND when interrupted before completion/skip.
    /// Existing users (completed/skipped) are never disturbed on upgrade or reopen.
    func shouldShowOnLaunch(isKumoroOnly: Bool, hasOtherWindowArg: Bool) -> Bool {
        guard isKumoroOnly, !hasOtherWindowArg else { return false }
        switch status {
        case .notStarted, .inProgress: return true
        case .completed, .deliberatelySkipped: return false
        }
    }
}

/// Progressive access disclosure matching actual provider readiness and local-only mode.
struct KumoroPermissionDisclosure: Equatable, Identifiable, Sendable {
    enum Tier: String, Sendable {
        case typedLocal
        case screenHelp
        case voice
    }

    let tier: Tier
    let title: String
    let whatIsRead: String
    let whereProcessed: String
    let whatLeavesMac: String
    let permissionNeededNow: String
    let requiresRelaunchAfterGrant: Bool

    var id: String { tier.rawValue }

    static func list(engine: KumoroEngine, localOnly: Bool) -> [Self] {
        let isLocalEngine = localOnly || engine == .local || engine == .apple
        let providerLocation = isLocalEngine ? "On this Mac" : "Configured provider (\(engine == .api ? "your API key" : engine.rawValue))"
        let leavesMac = isLocalEngine ? "Nothing leaves this Mac" : "Requests, screen text and enabled screenshots may go to the provider"
        return [
            Self(
                tier: .typedLocal,
                title: "Local examples",
                whatIsRead: "The example command you enter",
                whereProcessed: "On this Mac",
                whatLeavesMac: "Nothing leaves this Mac",
                permissionNeededNow: "None",
                requiresRelaunchAfterGrant: false
            ),
            Self(
                tier: .screenHelp,
                title: "Screen help & control",
                whatIsRead: "Shared display or window during a live session",
                whereProcessed: providerLocation,
                whatLeavesMac: leavesMac,
                permissionNeededNow: "Accessibility & Screen Recording",
                requiresRelaunchAfterGrant: true
            ),
            Self(
                tier: .voice,
                title: "Voice & dictation",
                whatIsRead: "Microphone audio only while listening",
                whereProcessed: "On-device speech when available; otherwise Apple Speech",
                whatLeavesMac: isLocalEngine ? "Nothing leaves this Mac for reasoning" : "Transcript sent only when you ask a cloud model",
                permissionNeededNow: "Microphone (and Speech Recognition for Apple Speech)",
                requiresRelaunchAfterGrant: false
            ),
        ]
    }
}

/// What the user asked to be called. Kept on this Mac and never put in a request to a model.
enum KumoroUserName {
    static let key = "kumoro.name"
    static var saved: String { UserDefaults.standard.string(forKey: key) ?? "" }
    static func clean(_ raw: String) -> String {
        String(raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(40))
    }
    static func greeting(_ name: String) -> String? { clean(name).isEmpty ? nil : "Hi, \(clean(name))" }
}
