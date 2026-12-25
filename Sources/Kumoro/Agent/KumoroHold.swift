import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Keys the model holds down, for continuous controls: throttle, steering, walking, charging a jump. "w+d" holds both
/// at once. A timed hold lets go by itself; an open hold lasts until the model releases it, the task ends, the user
/// takes over, focus leaves the window it was pressed in, or `openLimit` passes without the hold being renewed.
///
/// Modifier and command keys can't be held: a held ⌘ or ⇧ would change every click and key that follows.
enum KumoroHoldKeys {
    static let maxKeys = 4
    static let timedRange: ClosedRange<Double> = 0.05...10
    /// An open hold is released after this long unless the model holds the key again.
    static let openLimit: Double = 30
    /// Only keys that steer or act. Modifiers, Return, Escape, Delete and Tab are never held: held, they would
    /// change or submit everything that follows.
    static let holdable: Set<String> = Set("abcdefghijklmnopqrstuvwxyz0123456789".map(String.init))
        .union(["space", "up", "down", "left", "right", ",", ".", "/", ";", "'", "[", "]", "-", "="])
    static let aliases = ["arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
                          "↑": "up", "↓": "down", "←": "left", "→": "right", "spacebar": "space", " ": "space"]

    /// "w+d" → ["w", "d"]. Nil for any key that can't be held, a repeat, or more than `maxKeys`.
    static func parse(_ text: String) -> [String]? {
        let names = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map {
            let n = $0.trimmingCharacters(in: .whitespaces)
            return aliases[n] ?? n
        }
        guard !names.isEmpty, names.count <= maxKeys, Set(names).count == names.count,
              names.allSatisfy(holdable.contains) else { return nil }
        return names
    }
}

@MainActor
final class KumoroHeldKeys {
    struct Held: Equatable {
        let code: CGKeyCode
        var since: TimeInterval
    }

    /// (key code, down): tagged HID events, so Kumoro's own takeover monitors ignore them. Replaced in tests.
    var post: (CGKeyCode, Bool) -> Void = KumoroKeyScheduler.postHID
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Whether the window the keys went to is still the one in front: nil when it is, else why not.
    var focusProblem: (KumoroInputLock) -> String? = { KumoroInputGuard.problem($0, KumoroInputGuard.read()) }

    private(set) var held: [String: Held] = [:]
    private(set) var ledger = KumoroReflexLedger()
    private var lock: KumoroInputLock?
    private var watchdog: Task<Void, Never>?
    /// Why keys were let go on their own, for the next step's result.
    private var notice: String?

    var holding: Bool { !held.isEmpty }

    /// Presses the keys that aren't down yet and renews the ones that are.
    func down(_ names: [String], lock: KumoroInputLock) {
        if let current = self.lock, current.pid != lock.pid || current.window != lock.window { releaseAll() }
        self.lock = lock
        let now = clock()
        for name in names {
            guard let code = ScreenDriver.keyCode(name) else { continue }
            if held[name] == nil { post(code, true); ledger.holdChord([name]) }
            held[name] = Held(code: code, since: now)
        }
        startWatchdog()
    }

    func up(_ names: [String]) {
        for name in names {
            guard let h = held.removeValue(forKey: name) else { continue }
            post(h.code, false)
            ledger.releaseKey(name)
        }
        if held.isEmpty { stop() }
    }

    func releaseAll(_ why: String? = nil) {
        for h in held.values { post(h.code, false) }
        if !held.isEmpty { ledger.stopMidHoldOrLostFocus(completedAllLevels: why == nil) }
        if why != nil, !held.isEmpty { notice = why }
        held = [:]
        stop()
    }

    /// Why held keys were let go since the last call, once.
    func takeNotice() -> String? {
        defer { notice = nil }
        return notice
    }

    /// Lets go of anything past its limit, and of everything once the window it was pressed in isn't in front.
    func check() {
        guard !held.isEmpty else { return }
        if let lock, let problem = focusProblem(lock) {
            Log.app.notice("kumoro input: released held keys: \(problem, privacy: .public)")
            releaseAll("Held keys were released: " + problem)
            return
        }
        let now = clock()
        let expired = held.filter { now - $0.value.since > KumoroHoldKeys.openLimit }.map(\.key)
        if !expired.isEmpty {
            up(expired)
            notice = "Released \(expired.sorted().joined(separator: "+")) after \(Int(KumoroHoldKeys.openLimit)) s; hold it again to keep going."
        }
    }

    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                self.check()
                if self.held.isEmpty { return }
            }
        }
    }

    private func stop() {
        watchdog?.cancel()
        watchdog = nil
        if held.isEmpty { lock = nil }
    }
}
