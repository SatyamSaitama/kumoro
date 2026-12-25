import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Presses and holds keys with exact timing for the real-time engine. Events carry Kumoro's tag, so its own
/// monitors (Space to interrupt, "you typed, so stop") ignore them.
final class KumoroKeyScheduler: @unchecked Sendable {
    /// (key code, down) → the event poster; replaced in tests.
    var post: (CGKeyCode, Bool) -> Void = KumoroKeyScheduler.postHID
    private let queue = DispatchQueue(label: "kumoro.realtime.keys", qos: .userInteractive)
    private let lock = NSLock()
    private var down: [CGKeyCode: UInt64] = [:]
    private var sequence: UInt64 = 0
    private var direction: CGKeyCode?

    /// Presses `key` now and lets go after `hold` seconds. Only gameplay keys are mapped.
    @discardableResult
    func press(_ key: Character, hold: TimeInterval) -> Bool {
        guard let code = Self.code(key) else { return false }
        guard let id = lock.withLock({ () -> UInt64? in
            guard down[code] == nil else { return nil }
            sequence &+= 1
            down[code] = sequence
            post(code, true)
            return sequence
        }) else { return false }
        queue.asyncAfter(deadline: .now() + max(0.016, hold)) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                // A timer left over from a cancelled jump must not release a newer press.
                guard self.down[code] == id else { return }
                self.down.removeValue(forKey: code)
                self.post(code, false)
            }
        }
        return true
    }

    /// Refresh only the release deadline for an unchanged direction. If capture
    /// stalls the timer still runs on the key queue, independently of the screen.
    @discardableResult
    func steer(_ key: Character?) -> Bool {
        let next = key.flatMap(Self.code)
        return lock.withLock {
            if let old = direction, old != next {
                down.removeValue(forKey: old)
                post(old, false)
                direction = nil
            }
            guard let code = next else { return false }
            let changed = code != direction
            if changed {
                guard down[code] == nil else { return false }
                direction = code
                post(code, true)
            }
            refreshDeadline(code)
            return changed
        }
    }

    /// Never posts a key. A timer racing this method either releases the old
    /// key first or sees the newer generation and leaves it alone.
    func renewIfHeld(_ key: Character) -> Bool {
        guard let code = Self.code(key) else { return false }
        return lock.withLock {
            guard direction == code else { return false }
            refreshDeadline(code)
            return true
        }
    }

    private func refreshDeadline(_ code: CGKeyCode) {
        sequence &+= 1
        let id = sequence
        down[code] = id
        queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard self.direction == code, self.down[code] == id else { return }
                self.direction = nil
                self.down.removeValue(forKey: code)
                self.post(code, false)
            }
        }
    }

    /// Keeps `key` down while it's renewed: the first call presses it, each later call pushes the release back by
    /// `hold` seconds. Returns true only for a new key-down. Any number of keys can be kept at once.
    @discardableResult
    func keep(_ key: Character, for hold: TimeInterval) -> Bool {
        guard let code = Self.code(key) else { return false }
        let (id, fresh) = lock.withLock { () -> (UInt64, Bool) in
            sequence &+= 1
            let fresh = down[code] == nil
            if fresh { post(code, true) }
            down[code] = sequence
            return (sequence, fresh)
        }
        queue.asyncAfter(deadline: .now() + max(0.03, hold)) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard self.down[code] == id else { return }
                self.down.removeValue(forKey: code)
                self.post(code, false)
            }
        }
        return fresh
    }

    /// Lets go of `key` now if it's down.
    func release(_ key: Character) {
        guard let code = Self.code(key) else { return }
        lock.withLock {
            guard down.removeValue(forKey: code) != nil else { return }
            if direction == code { direction = nil }
            post(code, false)
        }
    }

    var hasHeldKeys: Bool { lock.withLock { !down.isEmpty } }

    func releaseAll() {
        lock.withLock {
            for code in down.keys { post(code, false) }
            down.removeAll()
            direction = nil
        }
    }

    static func postHID(_ code: CGKeyCode, _ down: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.flags = []
        e.setIntegerValueField(.eventSourceUserData, value: ScreenDriver.eventTag)
        e.post(tap: .cghidEventTap)
        KumoroWire.add(down ? "key_down" : "key_up", ["code": Int(code)])
    }

    private static let map: [Character: Int] = [
            "←": kVK_LeftArrow, "→": kVK_RightArrow, "↑": kVK_UpArrow, "↓": kVK_DownArrow,
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
            "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
            "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            ";": kVK_ANSI_Semicolon, " ": kVK_Space]

    static func code(_ key: Character) -> CGKeyCode? {
        map[Character(key.lowercased())].map { CGKeyCode($0) }
    }
}
