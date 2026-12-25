import AppKit
import Foundation

/// "Send feedback" goes to a page on kumoro.app, so the way it reaches the maker can change without an update.
/// Kumoro also asks by itself, rarely: at random after a task that went well, never early on and never twice in a month.
enum KumoroFeedback {
    /// Only the two versions go along. Nothing about you, your screen or what you asked.
    static func page(version: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                     system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL {
        var c = URLComponents(string: "https://kumoro.app/feedback")!
        c.queryItems = [.init(name: "kumoro", value: version ?? "?"), .init(name: "macos", value: "\(system.majorVersion).\(system.minorVersion)")]
        return c.url!
    }

    static func open() {
        UserDefaults.standard.set(true, forKey: offKey)   // you know the way now
        NSWorkspace.shared.open(page())
    }

    static let offKey = "kumoro.feedback.dontAsk", firstKey = "kumoro.feedback.first", askedKey = "kumoro.feedback.asked", countKey = "kumoro.feedback.tasks"
    private static let day: TimeInterval = 86_400

    /// Counts a finished task and says whether this is a moment to ask. `roll` is a random number from 0 to 1.
    static func shouldAsk(now: Date = Date(), roll: Double = .random(in: 0..<1), defaults d: UserDefaults = .standard) -> Bool {
        let t = now.timeIntervalSince1970
        if d.double(forKey: firstKey) == 0 { d.set(t, forKey: firstKey) }
        d.set(d.integer(forKey: countKey) + 1, forKey: countKey)
        guard !d.bool(forKey: offKey), d.integer(forKey: countKey) >= 8, t - d.double(forKey: firstKey) >= 3 * day,
              t - d.double(forKey: askedKey) >= 30 * day, roll < 0.15 else { return false }
        d.set(t, forKey: askedKey)
        d.set(0, forKey: countKey)
        return true
    }
}
