import CoreGraphics
import Foundation

/// The standard live loop: how Kumoro does a fast, repetitive task without a model turn per step.
///
/// 1. Perceive locally: read the screen on-device (frames at display rate, text recognition on request), and once the
///    target is found, read only the area around it (`KumoroLive.around`).
/// 2. Agree before acting: act on what two readings agree on (`KumoroAgreement`), so a frame caught mid-change
///    (scrolling, animating) never turns into a wrong action.
/// 3. Keep place: line each reading up against what's already done (`KumoroLive.after`), never against a caret or
///    a pixel position, so the task survives scrolling, reflow and small recognition slips.
/// 4. Act continuously: queued input goes out at a steady pace while the next readings happen (`KumoroKeyQueue`).
/// 5. Finish locally: the loop decides it's done (target gone, nothing new) and says so in one line.
/// 6. Model only for exceptions: if the loop can't start or gets blocked (an ad, a dialog, focus elsewhere), the
///    session hands the reason to the model, the model clears it, and the session restarts the loop.
///
/// Skills (`KumoroRealtimeSkill`) build on these parts; the engine supplies frames, readings and safe key delivery
/// (focus checked before every key), and the session supplies the hand-off. Timed events (`KumoroLiveLog`) say
/// where time went without logging screen text.
enum KumoroLive {
    /// What follows the tail of `done` in `seen`; nil when the tail isn't there (place lost). Matches the longest
    /// tail it can (up to 4 items, at least 2 once two are done) so a repeated item can't fool it.
    static func after<T>(_ done: [T], in seen: [T], same: (T, T) -> Bool) -> [T]? {
        if done.isEmpty { return seen }
        for k in stride(from: min(4, done.count), through: done.count == 1 ? 1 : 2, by: -1) {
            let tail = Array(done.suffix(k))
            guard seen.count >= k else { continue }
            for j in 0...(seen.count - k) where zip(seen[j..<j + k], tail).allSatisfy({ same($0, $1) }) {
                return Array(seen[(j + k)...])
            }
        }
        return nil
    }

    /// Two readings of one word: equal, or one letter off for words of 4+ letters (recognition slips).
    static func sameWord(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard min(a.count, b.count) >= 4, abs(a.count - b.count) <= 1 else { return false }
        let x = Array(a), y = Array(b)
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
            prev = cur
        }
        return prev[y.count] <= 1
    }

    /// A box found in a reading of `region` (both relative), as an area of the frame to read next time, with margins:
    /// `side` either side and `above`/`below` in line heights (room for content arriving).
    static func around(_ box: CGRect, in region: CGRect, lineHeight: CGFloat, side: CGFloat = 0.06,
                       above: CGFloat = 1.5, below: CGFloat = 2.5) -> CGRect {
        let b = CGRect(x: region.minX + box.minX * region.width, y: region.minY + box.minY * region.height,
                       width: box.width * region.width, height: box.height * region.height)
        let h = lineHeight * region.height
        return CGRect(x: b.minX - side, y: b.minY - h * above, width: b.width + side * 2, height: b.height + h * (above + below))
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}

/// Step 2: only what two successive readings agree on, in order.
struct KumoroAgreement<T> {
    private(set) var candidate: [T] = []
    /// The leading items this reading confirms; the rest wait for the next reading.
    mutating func confirm(_ fresh: [T], same: (T, T) -> Bool) -> [T] {
        var n = 0
        while n < min(fresh.count, candidate.count), same(fresh[n], candidate[n]) { n += 1 }
        candidate = Array(fresh.dropFirst(n))
        return Array(fresh.prefix(n))
    }
}

/// Step 4: keys out at a steady pace (the engine polls every 10 ms), a repeated key only after its release.
struct KumoroKeyQueue {
    var gap: TimeInterval = 0.026
    var hold: TimeInterval = 0.012
    private(set) var pending: [Character] = []
    private(set) var last: (key: Character, at: TimeInterval)?
    var isEmpty: Bool { pending.isEmpty }
    mutating func add(_ text: String) { pending += Array(text) }
    /// Ahead of everything queued (a focus key, a correction), unless it's already next.
    mutating func first(_ key: Character) { if pending.first != key { pending.insert(key, at: 0) } }
    mutating func next(now: TimeInterval) -> KumoroRealtimeAction? {
        guard let key = pending.first else { return nil }
        if let last {
            let wait = last.key == key ? max(gap, hold + 0.012) : gap
            guard now - last.at >= wait else { return nil }
        }
        pending.removeFirst()
        last = (key, now)
        return .press(key, hold: hold)
    }
}

/// Timed events for the log: what happened when, counted from the first. Never screen text.
struct KumoroLiveLog {
    private(set) var events: [String] = []
    private var start: TimeInterval?
    private var once: Set<String> = []
    mutating func add(_ now: TimeInterval, _ what: String, onceKey: String? = nil) {
        if let onceKey { guard once.insert(onceKey).inserted else { return } }
        let s = start ?? now
        start = s
        events.append(String(format: "%.2fs ", now - s) + what)
        if events.count > 150 { events.removeFirst() }
    }
}
