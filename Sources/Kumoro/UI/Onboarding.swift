import AppKit
import SwiftUI

/// The first-launch tour: about 90 seconds, every step skippable, and it picks up where you left off if you quit.
enum OnboardingStep: String, CaseIterable {
    case hello, brain, microphone, screen, accessibility, coder, tryIt, done

    var next: OnboardingStep? {
        let all = Self.allCases
        guard let i = all.firstIndex(of: self), i + 1 < all.count else { return nil }
        return all[i + 1]
    }

    /// Where to resume (the saved step, or the start).
    static var saved: OnboardingStep {
        UserDefaults.standard.string(forKey: "onboarding.step").flatMap(OnboardingStep.init(rawValue:)) ?? .hello
    }

    /// The tour has started and isn't finished (existing users who never took it aren't "in progress").
    static var inProgress: Bool {
        let d = UserDefaults.standard
        return !d.bool(forKey: "onboarding.done") && d.string(forKey: "onboarding.step") != nil && d.integer(forKey: "onboarding.closed") < 2
    }

    /// Show the tour at launch: the first launch, or a tour that was started and never finished or closed.
    static func shouldShowAtLaunch(firstLaunch: Bool, defaults: UserDefaults = .standard) -> Bool {
        if defaults.bool(forKey: "onboarding.done") || defaults.integer(forKey: "onboarding.closed") >= 2 { return false }
        return firstLaunch || defaults.string(forKey: "onboarding.step") != nil
    }
}

