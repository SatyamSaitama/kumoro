import CoreGraphics
import Foundation

/// Side-scrolling typing game ("Hit A to jump"): the runner moves on its own; the shown letter makes it jump, held
/// longer for a higher jump. Gaps (black in the floor) and crates (a block on the floor) come from the right.
///
/// The frame is the game area. The runner stays at the same place on it, so only what's ahead moves: the engine
/// measures how fast it comes, and presses the letter when the time left reaches the lead for that kind of hazard.
/// The camera follows the player vertically. Only plan takeoffs while the feet have support.
final class KumoroTypingRunner: KumoroRealtimeSkill {
    let name = "typing runner"

    enum Hazard: String { case gap, crate, bridge }
    struct Ahead: Equatable {
        var kind: Hazard
        /// From the runner's front to the hazard's near edge, in game widths.
        var distance: Double
        var width: Double
    }

    /// Where things are, relative to the game area (measured on the game's own frames).
    struct Layout {
        var runnerFront = 0.555
        var feet = 0.585
        var floorSearch = 0.545...0.62
        var behindRunner = 0.40...0.46
        var promptRegion = CGRect(x: 0.25, y: 0.0, width: 0.6, height: 0.45)
    }

    var layout = Layout()
    /// A clipped footer must not shift the floor or prompt towards the top.
    func fit(region: CGRect) {
        let factor = min(1.22, max(1, region.width * 9 / 16 / max(1, region.height)))
        layout = Layout()
        layout.feet *= factor
        layout.floorSearch = (0.545 * factor)...(0.62 * factor)
        layout.promptRegion.size.height *= factor
    }
    /// Seconds ahead of a hazard to press, and how long to hold, by kind; tuned by falls.
    private(set) var lead: [Hazard: Double] = [.gap: 0.16, .crate: 0.20, .bridge: 0]
    private(set) var hold: [Hazard: Double] = [.gap: 0.12, .crate: 0.36, .bridge: 0.45]
    private(set) var letter: Character?
    private(set) var jumps = 0
    private(set) var falls = 0
    /// Game widths per second the hazards come at (measured).
    private(set) var speed: Double?
    private var groundedFrames = 0
    private var lastGrounded: TimeInterval?
    private var motion: [(distance: Double, time: TimeInterval)] = []
    private var lastPromptRead: TimeInterval = -.infinity
    private var missedReads = 0
    private var last: (ahead: Ahead, at: TimeInterval)?
    private var jumpedFor: (kind: Hazard, at: TimeInterval)?
    private var lastRead: TimeInterval = -1
    private var lastLetterAt: TimeInterval?
    private var fallenAt: TimeInterval = -10
    private var restarting = false
    private(set) var completed = false
    private var selectorSince: TimeInterval?
    private var started: TimeInterval?
    /// The last press, to check the game took it (the letter changes) and to explain a fall.
    private var pressed: (key: Character, kind: Hazard, timeLeft: Double, hold: Double, width: Double, at: TimeInterval, taken: Bool)?
    /// A hazard came within reach while no letter was known (read still pending).
    private var waitedForLetter: TimeInterval?
    /// Recent jump timing and fall diagnostics. No captured images or recognized sentences.
    private(set) var events: [String] = []
    private(set) var fallCauses: [String: Int] = [:]
    /// No prompt this long: the level ended or the game isn't showing.
    var giveUpAfter: TimeInterval = 15

    func didPress(_ key: Character) { jumps += 1 }

    var summary: String {
        "\(jumps) jump keys sent, \(falls) falls" + (speed.map { String(format: ", speed %.2f/s", $0) } ?? "") +
            (fallCauses.isEmpty ? "" : " (" + fallCauses.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + ")")
    }

    private func event(_ now: TimeInterval, _ text: String) {
        events.append(String(format: "%.1fs ", now - (started ?? now)) + text)
        if events.count > 40 { events.removeFirst() }
    }

    /// Falls in a row where nothing was pressed: the playfield isn't being read, so stop instead of flailing.
    private(set) var blindFalls = 0
    static let maxBlindFalls = 3

    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
        if completed { return [.finish("Level complete.")] }
        if blindFalls >= Self.maxBlindFalls {
            return [.finish("Stopped after \(blindFalls) falls in a row without a jump: Kumoro isn't reading this playfield's floor.")]
        }
        if started == nil { started = now }
        // A recent jump cue may still be cached when the menu appears. Suppress
        // input on its first frame, and require a stable menu before ending play.
        if Self.levelSelector(frame) {
            let since = selectorSince ?? now
            selectorSince = since
            if now - since >= 0.25 {
                return [.finish(lastLetterAt == nil ? "Choose a level to start the round." : "Back at level selection.")]
            }
            return []
        }
        selectorSince = nil
        var out: [KumoroRealtimeAction] = []
        // Reading takes ~40 ms and the letter changes after every jump: with no letter, ask again at once.
        if now - lastRead >= (letter == nil ? 0.0 : 0.07) {
            lastRead = now
            out.append(.read(layout.promptRegion))
        }
        if now - (lastLetterAt ?? started!) > giveUpAfter {
            return [.finish("I stopped seeing “Hit … to jump” for \(Int(giveUpAfter)) s, so the level is over or the game isn't showing.")]
        }
        guard let ahead = scan(frame, now: now) else {
            last = nil
            motion.removeAll(keepingCapacity: true)
            return out
        }
        // Time a moving edge across several frames. Per-frame velocity is badly quantized
        // at 60 fps and sampling only decreases made a stationary edge look fast.
        let previous = last
        if let (prev, t) = previous, prev.kind == ahead.kind, now > t, now - t < 0.12,
           abs(prev.distance - ahead.distance) < 0.03 {
            motion.removeAll { now - $0.time > 0.18 }
            if let first = motion.first, now - first.time >= 0.075, ahead.distance > 0 {
                let v = (first.distance - ahead.distance) / (now - first.time)
                if (0.12...0.95).contains(v) { speed = speed.map { $0 * 0.85 + v * 0.15 } ?? v }
            }
        } else {
            motion.removeAll(keepingCapacity: true)
        }
        motion.append((ahead.distance, now))
        last = (ahead, now)
        guard groundedFrames >= 2, motion.count >= 2, now - fallenAt > 0.35 else { return out }
        if let j = jumpedFor, now - j.at < 0.42 { return out }
        let v = speed ?? 0.30
        let timeLeft = ahead.distance / v
        let wide = ahead.kind == .gap && ahead.width > 0.105
        // On a wide gap, preserve horizontal travel for the landing. The visible front
        // of the hat is already about 5% of a game width ahead of the feet.
        let trigger = wide ? 0.045 : lead[ahead.kind]!
        guard timeLeft <= trigger else { return out }
        guard let letter, let seen = lastLetterAt, now - seen < 1.0, missedReads < 4 else {
            if waitedForLetter == nil { waitedForLetter = now }
            return out
        }
        var h = hold[ahead.kind]!
        if wide { h = max(h, 0.32) }
        event(now, String(format: "planned %@ %@ width %.3f lead %.3f hold %.2f speed %.2f", String(letter), ahead.kind.rawValue, ahead.width, timeLeft, h, v))
        out.append(.press(letter, hold: h))
        blindFalls = 0
        jumpedFor = (ahead.kind, now)
        pressed = (letter, ahead.kind, timeLeft, h, ahead.width, now, false)
        waitedForLetter = nil
        self.letter = nil                                            // the game shows the next letter after a jump
        return out
    }

    func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval) {
        let text = lines.map(\.text).joined(separator: " ")
        let lower = text.lowercased()
        guard now >= lastPromptRead else { return }
        lastPromptRead = now
        if lower.contains("level complete") || lower.contains("level passed") {
            completed = true
            return
        }
        if lower.contains("watch out") || lower.hasPrefix("wait") || lower.contains(" wait") {
            if !restarting, lastLetterAt != nil || waitedForLetter != nil { fell(now) }
            restarting = true
            letter = nil
            last = nil
            speed = nil
            groundedFrames = 0
            motion.removeAll(keepingCapacity: true)
            fallenAt = now
            return
        }
        if let l = Self.promptLetter(text) {
            if let p = pressed, now < p.at { return }
            restarting = false
            missedReads = 0
            if let p = pressed, !p.taken {
                if l != p.key { pressed?.taken = true }
                else if now - p.at > 0.5 {
                    // Still the same letter long after pressing it: the game didn't take the key (misread letter?).
                    event(now, "pressed \(p.key) but the prompt still shows it")
                    pressed = nil
                }
            }
            if isStale(l, now) { return }
            letter = l
            lastLetterAt = now
        } else {
            missedReads += 1
        }
    }

    /// "Hit A to jump" → a. Recognition sometimes drops the end ("Hit S to jum").
    static func promptLetter(_ text: String) -> Character? {
        guard let r = text.range(of: #"(?i)\bhit\s*[a-z05;]\s*to\b"#, options: .regularExpression),
              let c = text[r].lowercased().dropFirst(3).first(where: { !$0.isWhitespace }) else { return nil }
        // Vision sometimes treats the capital S and D as digits.
        if c == "5" { return "s" }
        if c == "0" { return "d" }
        return "asdfghjkl;".contains(c) ? c : nil
    }

    /// Right after a press the prompt can still show the old letter for a moment: don't press it again.
    private func isStale(_ l: Character, _ now: TimeInterval) -> Bool {
        guard let p = pressed, !p.taken, l == p.key, now - p.at < 0.5 else { return false }
        return true
    }

    private func fell(_ now: TimeInterval) {
        falls += 1
        defer { jumpedFor = nil; waitedForLetter = nil; pressed = nil }
        if let w = waitedForLetter, now - w < 3 {
            cause(now, "no letter yet", String(format: "a hazard was in reach for %.2f s before the letter was read", now - w))
            return
        }
        guard let p = pressed, now - p.at < 2.5 else {
            blindFalls += 1
            cause(now, "no press", "nothing pressed before the fall")
            return
        }
        blindFalls = 0
        if !p.taken {
            cause(now, "key not taken", "pressed \(p.key) and the prompt never changed")
            return
        }
        if p.kind == .bridge {
            cause(now, "bridge", "bridge dropped before reaching the far side")
            return
        }
        // Never make a long gap harder by launching even earlier on the next attempt.
        cause(now, "jumped short", String(format: "%@ w %.2f: pressed %.2f s before, held %.2f s, speed %.2f",
                                          p.kind.rawValue, p.width, p.timeLeft, p.hold, speed ?? 0))
        if p.width <= 0.105 { lead[p.kind] = min(0.20, lead[p.kind]! + 0.04) }
        hold[p.kind] = min(0.45, hold[p.kind]! + 0.04)
    }

    private func cause(_ now: TimeInterval, _ kind: String, _ detail: String) {
        fallCauses[kind, default: 0] += 1
        event(now, "fell: \(kind) — \(detail)")
    }

    // MARK: seeing

    /// The nearest gap or crate ahead of the runner, if any.
    func scan(_ f: KumoroFrame, now: TimeInterval = 0) -> Ahead? {
        guard let floor = findFloor(f) else {
            groundedFrames = 0
            return nil
        }
        groundedFrames = lastGrounded.map { now - $0 < 0.1 } == true ? groundedFrames + 1 : 1
        lastGrounded = now
        // The wooden bridge drops while it still appears solid. Jump when we
        // reach the planks, and again on landing if there is still wood ahead.
        if onBridge(f) { return Ahead(kind: .bridge, distance: 0, width: 0) }
        let x0 = layout.runnerFront, x1 = 0.99
        let columns = 88
        let step = (x1 - x0) / Double(columns)
        func profile(_ top: Double, _ bottom: Double) -> [Double] {
            f.columnProfile(x0: x0, x1: x1, y0: floor + top, y1: floor + bottom, columns: columns)
        }
        let band = profile(0.015, 0.075)
        let lower = profile(0.095, 0.14)
        let above = profile(-0.13, -0.045)
        // A lower landing can be one stone row below the takeoff. The bottom
        // strip gives the actual gap width even when the top strip stays black.
        let gap = Self.firstRun(band, minLength: 5) { $0 < 32 }
        let crate = Self.firstRun(above, minLength: 7) { $0 > 110 }
        var found: [Ahead] = []
        if let gap {
            var end = gap.start + gap.length
            if let landing = Self.firstRun(Array(lower[gap.start..<end]), minLength: 3, { $0 > 50 }) {
                end = gap.start + landing.start
            }
            let width = Double(end - gap.start) * step
            if width > 0.012, width < 0.32 {
                found.append(Ahead(kind: .gap, distance: Double(gap.start) * step, width: width))
            }
        }
        if let crate, crate.length < columns {
            // Crates have a bright solid face down to the floor. Gems occupy only the upper strip.
            let left = x0 + Double(crate.start) * step
            let right = left + Double(crate.length) * step
            if f.meanLuma(x0: left, x1: right, y0: floor - 0.055, y1: floor - 0.02) > 95 {
                found.append(Ahead(kind: .crate, distance: left - x0, width: right - left))
            }
        }
        return found.min { $0.distance < $1.distance }
    }

    /// Two rows of dark level tiles separated by a bright parchment strip.
    /// Find the strip within a tolerance for the initial OCR crop.
    private static func levelSelector(_ f: KumoroFrame) -> Bool {
        for y in [0.49, 0.46, 0.52] {
            guard f.meanLuma(x0: 0.33, x1: 0.82, y0: y - 0.008, y1: y + 0.008, step: 4) > 155 else { continue }
            var pairs = 0
            for x in [0.24, 0.41, 0.59, 0.76] {
                let top = f.meanLuma(x0: x - 0.034, x1: x + 0.034, y0: y - 0.19, y1: y - 0.09, step: 3)
                let bottom = f.meanLuma(x0: x - 0.034, x1: x + 0.034, y0: y + 0.1, y1: y + 0.2, step: 3)
                if (18...145).contains(top), (18...145).contains(bottom) { pairs += 1 }
            }
            if pairs >= 3 { return true }
        }
        return false
    }

    /// Long horizontal brown planks with a clear, dark area above. The normal
    /// floor is olive, while the crates are much closer to grey.
    private func onBridge(_ f: KumoroFrame) -> Bool {
        var wood = 0
        for i in 0..<16 {
            let x = Int((0.485 + Double(i) * 0.012) * Double(f.width))
            var brown = 0
            for j in 0..<5 {
                let y = Int((layout.feet + 0.025 + Double(j) * 0.013) * Double(f.height))
                let pixel = f.base.advanced(by: y * f.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
                let r = Int(pixel[f.bgra ? 2 : 0]), g = Int(pixel[1]), b = Int(pixel[f.bgra ? 0 : 2])
                if r > 85, r - g > 21, g - b > 20, b > 33 { brown += 1 }
            }
            if brown >= 3 { wood += 1 }
        }
        return wood >= 12 && f.meanLuma(x0: 0.56, x1: 0.65, y0: 0.51, y1: 0.56) < 45
    }

    /// The character stays centered as the camera scrolls, including during a fall.
    /// Require support under the feet, not just bright scenery behind the runner.
    func findFloor(_ f: KumoroFrame) -> Double? {
        let foot = layout.feet
        let support = f.meanLuma(x0: 0.48, x1: 0.52, y0: foot + 0.015, y1: foot + 0.045)
        guard support > 48 else { return nil }
        let xs = layout.behindRunner
        let unit = 1.0 / Double(f.height)
        for i in 0..<Int((layout.floorSearch.upperBound - layout.floorSearch.lowerBound) * Double(f.height)) {
            let y = layout.floorSearch.lowerBound + Double(i) * unit
            let row = f.meanLuma(x0: xs.lowerBound, x1: xs.upperBound, y0: y, y1: y + unit, step: 1)
            if row > 65 { return y }
        }
        // The trailing foot can be over a gap just after touchdown.
        return foot
    }

    /// The first run of at least `minLength` values passing `test`: its start index and length.
    static func firstRun(_ values: [Double], minLength: Int, _ test: (Double) -> Bool) -> (start: Int, length: Int)? {
        var start: Int?
        for (i, v) in values.enumerated() {
            if test(v) {
                if start == nil { start = i }
            } else if let s = start {
                if i - s >= minLength { return (s, i - s) }
                start = nil
            }
        }
        if let s = start, values.count - s >= minLength { return (s, values.count - s) }
        return nil
    }
}
