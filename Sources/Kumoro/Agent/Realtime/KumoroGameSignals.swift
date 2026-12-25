import CoreGraphics
import Foundation

/// Reusable stimulus → key bindings. Each zone must clear before a new hit.
final class KumoroGameSignals: KumoroRealtimeSkill {
    enum Color: String {
        case red, green, blue, yellow, orange, purple, bright, dark

        func matches(_ r: Int, _ g: Int, _ b: Int) -> Bool {
            switch self {
            case .red: r > 130 && r > max(g, b) + 55
            case .green: g > 110 && g > max(r, b) + 45
            case .blue: b > 130 && b > max(r, g) + 50
            case .yellow: min(r, g) > 150 && min(r, g) > b + 60
            case .orange: r > 180 && (70...180).contains(g) && r > g + 50 && b < 100
            case .purple: min(r, b) > 100 && min(r, b) > g + 45
            case .bright: min(r, g, b) > 195
            case .dark: max(r, g, b) < 60
            }
        }
    }

    struct Binding: Equatable {
        let zone: CGRect
        let color: Color
        let key: Character
        let hold: TimeInterval

        init(_ fields: [String: Any]) throws {
            guard Set(fields.keys).isSubset(of: ["zone", "color", "key", "hold"]),
                  let values = fields["zone"] as? [NSNumber], values.count == 4,
                  values.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && (0...1).contains($0.doubleValue) }),
                  let color = Color(rawValue: fields["color"] as? String ?? ""),
                  let key = fields["key"] as? String else { throw KumoroParseError.badField("signals") }
            let v = values.map(\.doubleValue)
            let zone = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
            guard zone.width >= 0.01, zone.height >= 0.01, zone.maxX <= 1, zone.maxY <= 1,
                  let mapped = KumoroGameText.directions[key] ?? KumoroGameText.word(key),
                  mapped.count == 1, let char = mapped.first, KumoroKeyScheduler.code(char) != nil else {
                throw KumoroParseError.badField("signals")
            }
            let hold = fields["hold"] ?? 0.06
            guard let seconds = hold as? NSNumber, (0.02...0.4).contains(seconds.doubleValue) else {
                throw KumoroParseError.badField("hold")
            }
            self.zone = zone
            self.color = color
            self.key = char
            self.hold = seconds.doubleValue
        }
    }

    let name = "visual cues"
    let bindings: [Binding]
    private var active = Set<Int>()
    private var lastPress: [Character: TimeInterval] = [:]
    private var hits = 0
    var summary: String { "\(hits) keys sent" }
    init(_ bindings: [Binding]) { self.bindings = bindings }
    func didPress(_ key: Character) { hits += 1 }
    func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval) {}

    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
        var actions = [KumoroRealtimeAction]()
        for (index, rule) in bindings.enumerated() {
            var matches = 0
            for y in 0..<8 {
                let row = Int((rule.zone.minY + (Double(y) + 0.5) * rule.zone.height / 8) * Double(frame.height))
                for x in 0..<8 {
                    let col = Int((rule.zone.minX + (Double(x) + 0.5) * rule.zone.width / 8) * Double(frame.width))
                    let p = frame.base.advanced(by: row * frame.bytesPerRow + col * 4).assumingMemoryBound(to: UInt8.self)
                    if rule.color.matches(Int(p[frame.bgra ? 2 : 0]), Int(p[1]), Int(p[frame.bgra ? 0 : 2])) { matches += 1 }
                }
            }
            // Ignore already-lit lanes at startup. Hysteresis rejects flicker.
            if matches <= 3 { active.remove(index) }
            guard matches >= 13, active.insert(index).inserted, initialized,
                  now - (lastPress[rule.key] ?? -.infinity) >= max(0.10, rule.hold + 0.02) else { continue }
            lastPress[rule.key] = now
            actions.append(.press(rule.key, hold: rule.hold))
        }
        initialized = true
        return actions
    }

    private var initialized = false
}
