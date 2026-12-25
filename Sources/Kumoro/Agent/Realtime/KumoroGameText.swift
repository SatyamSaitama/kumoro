import Foundation
import CoreGraphics

/// Reads explicit prompts, a tightly selected word slot, or moving text in a playfield.
/// OCR can only supply bounded alphanumeric targets, never a shortcut or a submission.
final class KumoroGameText: KumoroRealtimeSkill {
    typealias Line = (text: String, box: CGRect)
    let kind: KumoroGamePlan.Kind
    var name: String { kind == .falling ? "moving words" : kind == .words ? "typing" : "key prompts" }
    private var previous: [Line] = []
    private var lastTarget: String?
    private var handled: [String: TimeInterval] = [:]
    private var absentSince: TimeInterval?
    private var pending: ArraySlice<Character> = []
    private var lastRead = -Double.infinity
    private var lastPress = -Double.infinity
    private var lastTargetAt: TimeInterval?
    private var end: String?
    private var count = 0
    var summary: String { "\(count) targets" }

    init(_ kind: KumoroGamePlan.Kind) { self.kind = kind }

    static let directions: [String: String] = ["left":"←", "right":"→", "up":"↑", "down":"↓", "space":" "]
    private static let reserved: Set<String> = ["start","stop","pause","resume","exit","quit","retry","again","next","back","help","play","menu","restart","level","score","time","lives","send","enter","submit","continue","buy","confirm","chat","shop","login","password"]
    static func word(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (1...16).contains(s.utf8.count), !reserved.contains(s),
              s.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }) else { return nil }
        return s
    }

    static func cue(_ raw: String) -> String? {
        let s = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = s.split { " \t:![]\"'".contains($0) }
        guard tokens.count == 2 else { return nil }
        let key = String(tokens[1])
        switch tokens[0] {
        case "press", "hit", "tap":
            return directions[key] ?? (key.count == 1 ? word(key) : nil)
        case "type":
            return word(key)
        default: return nil
        }
    }

    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
        guard now - lastRead >= 0.05 else { return [] }
        lastRead = now
        return [.read(CGRect(x: 0, y: 0, width: 1, height: 1))]
    }

    static func isRoundEnd(_ text: String) -> Bool {
        ["game over", "you win", "you lose", "level complete", "paused", "try again", "restart game"].contains(
            text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)))
    }

    func read(_ lines: [Line], now: TimeInterval) {
        guard end == nil else { return }
        let visible = lines.filter { $0.box.midX >= 0 && $0.box.midX <= 1 }
        if visible.contains(where: { Self.isRoundEnd($0.text) }) {
            end = "Round paused or finished."
            pending = []
            return
        }
        defer { previous = visible }
        if kind == .falling {
            handled = handled.filter { now - $0.value <= 0.25 }
            for line in visible {
                if let w = Self.word(line.text), handled[w] != nil { handled[w] = now }
            }
        }
        guard pending.isEmpty, now >= lastPress else { return }
        let text: String?
        switch kind {
        case .cues:
            let choices = visible.compactMap { Self.cue($0.text) }
            text = choices.count == 1 ? choices[0] : nil
        case .words:
            text = visible.count == 1 ? Self.word(visible[0].text) : nil
        case .falling:
            // Static HUD labels and menus cannot become targets. Compare successive
            // readings and favor words closest to the bottom of the field.
            let moving = visible.filter { line in
                guard let w = Self.word(line.text), line.box.midY > 0.03, line.box.midY < 0.97,
                      handled[w] == nil else { return false }
                return previous.contains { old in
                    let dx = line.box.midX - old.box.midX, dy = line.box.midY - old.box.midY
                    return Self.word(old.text) == w && (0.004...0.24).contains(dy) && abs(dx) <= 0.08
                }
            }
            text = moving.max { $0.box.midY < $1.box.midY }.flatMap { Self.word($0.text) }
        default: return
        }
        let oldVisible = visible.contains { (kind == .cues ? Self.cue($0.text) : Self.word($0.text)) == lastTarget }
        if oldVisible { absentSince = nil }
        else if let absentSince, now - absentSince > 0.18 { lastTarget = nil }
        else if absentSince == nil { absentSince = now }
        guard let text, text != lastTarget else { return }
        if kind == .falling { handled[text] = now }
        lastTarget = text
        lastTargetAt = now
        absentSince = nil
        pending = ArraySlice(text)
        count += 1
    }

    /// Some games draw a prompt and then wait without producing another frame.
    func tick(now: TimeInterval) -> [KumoroRealtimeAction] {
        if let end { return [.finish(end)] }
        guard let t = lastTargetAt else { return [] }
        if now - t > 5 { return [.finish("No new typing target.")] }
        guard now - lastPress >= 0.038, !pending.isEmpty else { return [] }
        if now - t > 1.2 { pending = []; return [] }
        lastPress = now
        let key = pending.removeFirst()
        return [.press(key, hold: 0.022)]
    }
}
