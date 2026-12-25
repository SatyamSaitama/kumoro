import CoreGraphics
import Foundation

/// A watched plan: up to 8 timed moves (a held direction can overlap another key, such as jumping while running),
/// run locally with exact timing. With the player's color it's watched as it runs (see `KumoroPlayWatch`): how far
/// the player got, a life lost (which ends the plan at once), the player gone, the screen's titles ("level complete").
/// The result says what happened, so the next plan can change something specific.
final class KumoroGameManeuver: KumoroRealtimeSkill {
    struct Move: Equatable {
        let key: Character
        let start: TimeInterval
        let hold: TimeInterval
        var end: TimeInterval { start + hold }

        static func parse(_ raw: Any?) throws -> [Self] {
            guard let rows = raw as? [[Any]], (1...8).contains(rows.count) else { throw KumoroParseError.badField("moves") }
            var moves: [Self] = []
            for row in rows {
                guard row.count == 3, let name = row[0] as? String,
                      let key = KumoroGameText.directions[name] ?? (["w","a","s","d"].contains(name) ? name : nil),
                      let start = row[1] as? NSNumber, let hold = row[2] as? NSNumber,
                      [start, hold].allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
                      start.doubleValue >= 0, (0.03...6).contains(hold.doubleValue),
                      start.doubleValue + hold.doubleValue <= 8 else { throw KumoroParseError.badField("moves") }
                moves.append(Self(key: Character(key), start: start.doubleValue, hold: hold.doubleValue))
            }
            moves.sort { $0.start < $1.start }
            guard moves.first?.start == 0 else { throw KumoroParseError.badField("moves") }
            // The same key held again before (or right as) it's released: one longer hold.
            var merged: [Self] = []
            for move in moves {
                if let i = merged.lastIndex(where: { $0.key == move.key && $0.end + 0.04 > move.start }) {
                    let end = max(merged[i].end, move.end)
                    merged[i] = Self(key: move.key, start: merged[i].start, hold: ((end - merged[i].start) * 1000).rounded() / 1000)
                } else { merged.append(move) }
            }
            for (i, move) in merged.enumerated() {
                guard merged.prefix(i).filter({ $0.end > move.start }).count < 3 else { throw KumoroParseError.badField("moves") }
            }
            return merged
        }
    }

    let name = "timed controls"
    let moves: [Move]
    private var watch: KumoroPlayWatch?
    private var firstFrame: TimeInterval?
    private var index = 0
    private var sent = 0
    private var lastRead = -Double.infinity
    private var titles: [String] = []
    private var end: String?
    private var endedAt: TimeInterval?
    /// After the last move, keep watching this long (a fall or a landing).
    var settle: TimeInterval = 0.5
    var summary: String { "\(sent) keys sent" + (watch.map { String(format: ", progress %+.2f screens, %d cuts", $0.progress, $0.scroll.cuts) } ?? "") }
    var readTolerance: TimeInterval { 1.0 }

    init(_ moves: [Move], player paint: KumoroGameScene.Paint? = nil) {
        self.moves = moves
        watch = paint.map(KumoroPlayWatch.init)
    }
    func didPress(_ key: Character) { sent += 1 }

    func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval) {
        let short = lines.map(\.text).filter { (3...28).contains($0.count) }
        for t in short where !titles.contains(t) { titles.append(t) }
        if titles.count > 6 { titles.removeFirst(titles.count - 6) }
        if short.contains(where: Self.isLevelEnd), end == nil { finish("The level is complete.", now) }
    }

    static func isLevelEnd(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("complete") || t.contains("level clear") || t.contains("you win") || t.contains("well done") || KumoroGameText.isRoundEnd(text)
    }

    private func finish(_ why: String, _ now: TimeInterval) {
        guard end == nil else { return }
        end = why
        endedAt = now
    }

    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
        var actions: [KumoroRealtimeAction] = []
        if firstFrame == nil {
            firstFrame = now
            actions += tick(now: now)
        }
        if var w = watch {
            if let event = w.add(frame, now: now) {
                let at = now - (firstFrame ?? now)
                let move = moves.lastIndex { $0.start <= at }.map { "move \($0 + 1) (\(Self.keyName(moves[$0].key)))" } ?? "the start"
                switch event {
                case .lifeLost: finish(String(format: "Lost a life %.1f s in, during %@.", at, move), now)
                case .playerGone: finish(String(format: "The player disappeared %.1f s in, during %@ (fell, died or the screen changed).", at, move), now)
                }
            }
            watch = w
        }
        // Screen text now and then (level titles, "level complete"), off the frame path.
        if watch != nil, now - lastRead >= 0.7 {
            lastRead = now
            actions.append(.read(CGRect(x: 0, y: 0, width: 1, height: 0.6)))
        }
        return actions
    }

    static func keyName(_ key: Character) -> String {
        KumoroGameText.directions.first { $0.value == String(key) }?.key ?? String(key)
    }

    /// What happened, for the model and the attempt log.
    var outcome: String {
        var parts: [String] = [end ?? "Plan done."]
        if let w = watch {
            if w.player == nil { parts.append("The player (that color) wasn't seen.") }
            else { parts.append(String(format: "Sideways progress %+.2f screens (right is +).", w.progress)) }
            if let m = w.motion.share {
                parts.append(String(format: "The view was moving in %d%% of frames%@.", Int((m * 100).rounded()),
                                    m > 0.5 ? " (forward or 3D movement counts; sideways progress can stay near 0)" : ""))
            }
            if abs(w.progress) < 0.03, w.scroll.cuts == 0, (w.motion.share ?? 0) < 0.15, sent > 0, end == nil {
                parts.append("Nothing moved: the window may not have keyboard focus, or the player is blocked.")
            }
            if let l = w.lives { parts.append("Lives shown: \(l).") }
        }
        if !titles.isEmpty { parts.append("Screen text: " + titles.suffix(3).joined(separator: " | ") + ".") }
        return parts.joined(separator: " ")
    }

    func tick(now: TimeInterval) -> [KumoroRealtimeAction] {
        guard let firstFrame else { return [] }
        if end != nil { return [.finish(outcome)] }
        let elapsed = now - firstFrame
        var actions: [KumoroRealtimeAction] = []
        while index < moves.count, moves[index].start <= elapsed {
            let move = moves[index]
            index += 1
            // Don't replay missed inputs after a stalled capture or wake from sleep.
            if elapsed - move.start > 0.12 || move.end <= elapsed { return [.finish("Timing changed. Check the screen.")] }
            actions.append(.press(move.key, hold: move.end - elapsed))
        }
        let last = moves.map(\.end).max() ?? 0
        if elapsed >= last + (watch == nil ? 0 : settle) {
            if watch == nil { return [.finish("Check the result on screen.")] }
            finish("Plan done.", now)
            return [.finish(outcome)]
        }
        return actions
    }
}
