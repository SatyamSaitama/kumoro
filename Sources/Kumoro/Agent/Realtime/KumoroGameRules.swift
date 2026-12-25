import CoreGraphics
import Foundation

/// Model-written reflexes (the live loop, see `KumoroLive`): the model sends a few "when → do" rules from a fixed
/// vocabulary, and this loop checks them on every frame and acts in milliseconds, with no model turn per move. It goes
/// back to the model when a rule says stop, a life is lost, or the time is up, with what fired and what happened.
///
/// Rules are data, never code: sensors and actions come from the lists below, keys from the game key set.
final class KumoroGameRules: KumoroRealtimeSkill {
    enum Side: String { case left, right, above, below, center }

    enum Sensor: Equatable {
        case always
        /// The player's position past a line (fraction of the area): {"player":"left","of":0.3}.
        case player(Side, Double)
        /// The player left or right of the middle of a color band at its own rows (a road, a lane, a platform):
        /// {"align":"left","on":"#555555","margin":0.03}.
        case align(Side, KumoroGameScene.Paint, Double)
        /// A color present (or absent) in a zone [x,y,w,h] of the area: {"color":"red","zone":[...],"present":true}.
        case color(KumoroGameScene.Paint, CGRect, Bool)
        /// The view scrolling or stopped for at least `for` seconds: {"scroll":"stopped","for":0.3}.
        case scroll(moving: Bool, Double)
        /// Text on screen (read about twice a second): {"text":"Done"}.
        case text(String)
        /// A life was just lost: {"life":"lost"}.
        case lifeLost
        /// A number shown next to a label, compared: {"number":"km/h","below":150} (read about 3 times a second).
        case number(String, below: Double?, above: Double?)
        /// Every condition at once: {"all":[{...},{...}]} (2-4 of them).
        indirect case all([Sensor])
    }

    enum Action: Equatable {
        case press(Character, TimeInterval)
        /// Hold the key down for as long as the condition holds; let go the moment it doesn't: {"keep":"space"}.
        case keep(Character)
        /// Click a point of the area {"click":[0.5,0.8]} or the biggest patch of a color {"click":"red"}.
        case click(CGPoint)
        case clickOn(KumoroGameScene.Paint)
        /// Steer smoothly along a color band (a road, a lane, a path): each beat the key toward the band's middle is held
        /// for longer the further off the player is, aiming partly at where the band goes ahead so bends are taken early.
        /// {"follow":"#555555","keys":["a","d"],"ahead":0.2,"gain":1}
        case follow(KumoroGameScene.Paint, left: Character, right: Character, ahead: Double, gain: Double)
        case stop(String)
    }

    struct Rule: Equatable {
        var when: Sensor
        var act: Action
        /// Seconds before the same rule may fire again.
        var every: TimeInterval
    }

    struct Setup: Equatable {
        var rules: [Rule] = []
        /// Keys held down for the whole run (throttle, run right).
        var hold: [Character] = []
        var duration: TimeInterval = 20
    }

    static let keyNames: [String: Character] = ["right": "→", "left": "←", "up": "↑", "down": "↓", "space": " ",
                                                "w": "w", "a": "a", "s": "s", "d": "d"]

    static func parse(_ fields: [String: Any]) throws -> Setup {
        func bad(_ f: String) -> KumoroParseError { .badField(f) }
        func number(_ v: Any?, _ f: String, _ range: ClosedRange<Double>) throws -> Double {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), range.contains(n.doubleValue) else { throw bad(f) }
            return n.doubleValue
        }
        func key(_ v: Any?) throws -> Character {
            guard let s = (v as? String)?.lowercased(), let k = keyNames[s] else { throw bad("key") }
            return k
        }
        var setup = Setup()
        if let d = fields["for"] { setup.duration = try number(d, "for", 1...60) }
        if let h = fields["hold"] {
            guard let keys = h as? [Any], keys.count <= 3 else { throw bad("hold") }
            setup.hold = try keys.map(key)
        }
        guard let rows = fields["rules"] as? [[String: Any]], (1...8).contains(rows.count) else { throw bad("rules") }
        for row in rows {
            // No "when": always (a click-the-coins rule needs no condition of its own).
            let w = row["when"].map { $0 as? [String: Any] } ?? ["always": true]
            guard let w, let d = row["do"] as? [String: Any] else { throw bad("rules") }
            let sensor = try parseSensor(w, depth: 0)
            let action: Action
            if let p = d["press"] {
                action = .press(try key(p), try d["hold"].map { try number($0, "hold", 0.03...2) } ?? 0.08)
            } else if let k = d["keep"] {
                action = .keep(try key(k))
            } else if let c = d["click"] {
                if let xy = c as? [NSNumber], xy.count == 2, xy.allSatisfy({ (0.0...1.0).contains($0.doubleValue) }) {
                    action = .click(CGPoint(x: xy[0].doubleValue, y: xy[1].doubleValue))
                } else {
                    action = .clickOn(try KumoroGameScene.Paint(c, "click"))
                }
            } else if let f = d["follow"] {
                let paint = try KumoroGameScene.Paint(f, "follow")
                var pair: [Character] = ["←", "→"]
                if let k = d["keys"] {
                    guard let list = k as? [Any], list.count == 2 else { throw bad("keys") }
                    pair = try list.map(key)
                    guard pair[0] != pair[1] else { throw bad("keys") }
                }
                action = .follow(paint, left: pair[0], right: pair[1],
                                 ahead: try d["ahead"].map { try number($0, "ahead", 0...0.6) } ?? 0.2,
                                 gain: try d["gain"].map { try number($0, "gain", 0.2...5) } ?? 1)
            } else if let s = d["stop"] as? String {
                action = .stop(String(s.prefix(80)))
            } else { throw bad("do") }
            let clicks: Bool = { if case .click = action { true } else if case .clickOn = action { true } else { false } }()
            let steers: Bool = { if case .follow = action { true } else { false } }()
            let every = try row["every"].map { try number($0, "every", steers ? 0.03...0.3 : 0.03...10) }
                ?? (clicks ? 0.3 : steers ? 0.06 : 0.25)
            guard !clicks || every >= 0.1 else { throw bad("every") }
            setup.rules.append(Rule(when: sensor, act: action, every: every))
        }
        guard setup.rules.filter({ if case .follow = $0.act { true } else { false } }).count <= 1 else { throw bad("follow") }
        let kept = setup.rules.compactMap { r -> Character? in if case .keep(let k) = r.act { k } else { nil } }
        guard kept.count <= 3 else { throw bad("keep") }
        // A key kept while a condition holds isn't also held all run: the condition decides (a speed limit wins).
        setup.hold.removeAll { kept.contains($0) }
        return setup
    }

    private static func parseSensor(_ w: [String: Any], depth: Int) throws -> Sensor {
        func bad(_ f: String) -> KumoroParseError { .badField(f) }
        func number(_ v: Any?, _ f: String, _ range: ClosedRange<Double>) throws -> Double {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), range.contains(n.doubleValue) else { throw bad(f) }
            return n.doubleValue
        }
        if let parts = w["all"] {
            guard depth == 0, let list = parts as? [[String: Any]], (2...4).contains(list.count) else { throw bad("all") }
            return .all(try list.map { try parseSensor($0, depth: 1) })
        }
        if let label = w["number"] as? String {
            let text = label.trimmingCharacters(in: .whitespaces)
            guard (1...20).contains(text.count) else { throw bad("number") }
            let below = try w["below"].map { try number($0, "below", -1e9...1e9) }
            let above = try w["above"].map { try number($0, "above", -1e9...1e9) }
            guard below != nil || above != nil else { throw bad("number") }
            return .number(text.lowercased(), below: below, above: above)
        }
        let sensor: Sensor
        do {
            if w["always"] as? Bool == true {
                sensor = .always
            } else if let side = (w["player"] as? String).flatMap(Side.init) {
                sensor = .player(side, try number(w["of"], "of", 0...1))
            } else if let side = (w["align"] as? String).flatMap(Side.init), side == .left || side == .right || side == .center {
                sensor = .align(side, try KumoroGameScene.Paint(w["on"], "on"), try w["margin"].map { try number($0, "margin", 0...0.3) } ?? 0.03)
            } else if w["color"] != nil {
                // No zone: anywhere in the game area.
                var zone = CGRect(x: 0, y: 0, width: 1, height: 1)
                if let raw = w["zone"] {
                    guard let z = raw as? [NSNumber], z.count == 4, z.allSatisfy({ (0...1).contains($0.doubleValue) }) else { throw bad("zone") }
                    zone = CGRect(x: z[0].doubleValue, y: z[1].doubleValue, width: z[2].doubleValue, height: z[3].doubleValue)
                }
                sensor = .color(try KumoroGameScene.Paint(w["color"], "color"), zone, w["present"] as? Bool ?? true)
            } else if let s = w["scroll"] as? String, s == "stopped" || s == "moving" {
                sensor = .scroll(moving: s == "moving", try w["for"].map { try number($0, "for", 0...5) } ?? 0.3)
            } else if let t = w["text"] as? String, (1...40).contains(t.count) {
                sensor = .text(t.lowercased())
            } else if w["life"] as? String == "lost" {
                sensor = .lifeLost
            } else { throw bad("when") }
        }
        return sensor
    }

    let name = "rules"
    let setup: Setup
    private var watch: KumoroPlayWatch?
    private var started: TimeInterval?
    private var lastFired: [Int: TimeInterval] = [:]
    private var fired: [Int: Int] = [:]
    private var pending: [KumoroRealtimeAction] = []
    private var text = ""
    private var lastRead = -Double.infinity
    private var lastTextAt = -Double.infinity
    private var lastProbe = -Double.infinity
    private var lastScroll = 0.0
    private var scrollState: (moving: Bool, since: TimeInterval)?
    private var lifeLostAt: TimeInterval?
    private var end: String?
    private var sent = 0
    private var log = KumoroLiveLog()
    var events: [String] { log.events }
    var readTolerance: TimeInterval { 1.0 }
    /// Whether any rule needs the player (then it's tracked by `avatar`) or the screen's text.
    private var keeping: Set<Int> = []
    /// The last frame's readings and decisions, only while the transcript is on.
    private(set) var trace: [String: Any]?
    private let tracing = KumoroWire.shared.enabled
    /// The steering loop's state: the key down now, the last offset and its smoothed rate, and how far off it ran.
    private var steerKey: Character?
    private var lastOffset: (value: Double, at: TimeInterval)?
    private var offsetRate = 0.0
    private var offsetSum = 0.0, offsetMax = 0.0, offsetCount = 0
    /// Offset (fraction of the width, after gain) at which the key is held for the whole beat.
    static let fullSteer = 0.08
    private var clicked = 0
    static let maxClicks = 600

    /// nil: no screen text needed; false: text; true: a number.
    private static func reads(_ s: Sensor) -> Bool? {
        switch s {
        case .text: return false
        case .number: return true
        case .all(let parts):
            let r = parts.compactMap(reads)
            return r.isEmpty ? nil : r.contains(true)
        default: return nil
        }
    }

    /// The number shown next to `label` in the last read ("195km/h", "Speed: 120"), if any.
    static func number(_ label: String, in text: String) -> Double? {
        let l = NSRegularExpression.escapedPattern(for: label)
        let n = #"(-?\d+(?:[.,]\d+)?)"#
        for pattern in [n + #"\s*"# + l, l + #"\s*[:=]?\s*"# + n] {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) else { continue }
            return Double(text[r].replacingOccurrences(of: ",", with: "."))
        }
        return nil
    }

    init(_ setup: KumoroGameRules.Setup, player paint: KumoroGameScene.Paint?) {
        self.setup = setup
        watch = paint.map(KumoroPlayWatch.init)
    }

    func didPress(_ key: Character) { sent += 1 }

    /// The last screen text read, for the model's result only (never logged): the page's own verdict ("Failed: over
    /// the limit 12 s") is what tells it what to change.
    var finalText: String { text.isEmpty ? "" : String(text.prefix(220)) }

    /// The rules in a few words for the model's attempt log ("keep w while km/h < 100; d when left of #555555 ...").
    var brief: String {
        func color(_ p: KumoroGameScene.Paint) -> String {
            switch p {
            case .named(let c): return c.rawValue
            case .rgb(let r, let g, let b): return String(format: "#%02X%02X%02X", r, g, b)
            }
        }
        func when(_ s: Sensor) -> String {
            switch s {
            case .always: return "always"
            case .player(let side, let v): return "player \(side.rawValue) of \(v)"
            case .align(let side, let p, let m): return "\(side.rawValue) of \(color(p)) (margin \(m))"
            case .color(let p, _, let present): return present ? "\(color(p)) shows" : "no \(color(p))"
            case .scroll(let moving, let t): return "scroll \(moving ? "moving" : "stopped") \(t) s"
            case .text(let t): return "text '\(t)'"
            case .lifeLost: return "life lost"
            case .number(let l, let b, let a):
                return [b.map { "\(l) < \(Int($0))" }, a.map { "\(l) > \(Int($0))" }].compactMap { $0 }.joined(separator: " and ")
            case .all(let parts): return parts.map(when).joined(separator: " and ")
            }
        }
        func key(_ k: Character) -> String { Self.keyNames.first { $0.value == k }?.key ?? String(k) }
        var parts = setup.hold.isEmpty ? [] : ["hold " + setup.hold.map(key).joined(separator: "+") + " all run"]
        for r in setup.rules {
            switch r.act {
            case .press(let k, let h): parts.append("tap \(key(k)) \(h) s when \(when(r.when))")
            case .keep(let k): parts.append("keep \(key(k)) while \(when(r.when))")
            case .click(let p): parts.append(String(format: "click %.2f,%.2f when ", p.x, p.y) + when(r.when))
            case .clickOn(let p): parts.append("click \(color(p)) when \(when(r.when))")
            case .follow(let p, let l, let r2, let a, let g): parts.append("follow \(color(p)) with \(key(l))/\(key(r2)) ahead \(a) gain \(g)" + (r.when == .always ? "" : " when \(when(r.when))"))
            case .stop: parts.append("stop on \(when(r.when))")
            }
        }
        return parts.joined(separator: "; ")
    }

    /// The rules in short, for the opt-in debug log.
    var describe: String {
        "for \(Int(setup.duration)) s, hold [\(String(setup.hold))]; " + setup.rules.enumerated().map { i, r in
            "\(i + 1): \(r.when) → \(r.act) every \(r.every)"
        }.joined(separator: "; ")
    }

    var summary: String {
        "\(sent) keys, rules fired " + setup.rules.indices.map { "\($0 + 1):\(fired[$0, default: 0])" }.joined(separator: " ")
    }

    func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval) {
        read(lines, in: CGRect(x: 0, y: 0, width: 1, height: 1), now: now)
    }

    /// A full read refreshes the screen text and finds where each number's label sits; a read of a number's own box
    /// (about 10 a second) refreshes just that number, like glancing at a speedometer.
    func read(_ lines: [(text: String, box: CGRect)], in region: CGRect, now: TimeInterval) {
        let full = region.width > 0.99 && region.height > 0.99
        let joined = lines.map(\.text).joined(separator: " ").lowercased()
        if full {
            text = joined
            lastTextAt = now
            if startText == nil { startText = joined }
        }
        for label in labels {
            if let line = lines.first(where: { Self.number(label, in: $0.text.lowercased()) != nil }) {
                let v = Self.number(label, in: line.text.lowercased())!
                // The trend (units a second), from the last change: a display that refreshes slower than it's read
                // shows the same value twice, which isn't a flat trend. Learned separately for while a kept key is down
                // and while it's up, since that key is usually what moves the number (throttle → speed).
                if let old = changed[label], (v != old.value && now - old.at >= 0.05) || now - old.at >= 0.3 {
                    let r = (v - old.value) / (now - old.at)
                    rates[label] = 0.5 * (rates[label] ?? r) + 0.5 * r
                    if keeping.isEmpty { freeRates[label] = 0.5 * (freeRates[label] ?? r) + 0.5 * r }
                    else if fullThrottle { heldRates[label] = 0.5 * (heldRates[label] ?? r) + 0.5 * r }
                    changed[label] = (v, now)
                } else if changed[label] == nil {
                    changed[label] = (v, now)
                }
                values[label] = (v, now)
                if full {
                    // The line's box in frame fractions, with room for the number to grow ("95" → "105").
                    let b = line.box
                    let w = max(0.12, b.width * 1.6), h = max(0.05, b.height * 2.2)
                    numberBoxes[label] = CGRect(x: max(0, b.midX - w / 2), y: max(0, b.midY - h / 2),
                                                width: min(w, 1 - max(0, b.midX - w / 2)), height: min(h, 1 - max(0, b.midY - h / 2)))
                }
            } else if full {
                numberBoxes[label] = nil
            }
        }
    }

    private var values: [String: (value: Double, at: TimeInterval)] = [:]
    private var rates: [String: Double] = [:]
    private var heldRates: [String: Double] = [:], freeRates: [String: Double] = [:]
    private var changed: [String: (value: Double, at: TimeInterval)] = [:]
    /// Whether the kept key is fully down (not pulsing), so the held trend is learned from full presses only.
    private var fullThrottle = false
    private var lastPulse: [Int: TimeInterval] = [:]
    /// A pulse beat near a limit: the key is down for a share of it.
    static let pulseBeat: TimeInterval = 0.12

    /// For "keep while a number is under (over) a limit": 1 = hold, 0 = let go, between = how much of each beat to
    /// hold, like feathering a throttle. Full while the held trend can't reach the limit within the delay, easing to
    /// nothing at the limit. Nil when the held trend isn't known yet (then it's plain hold-while).
    func throttleShare(_ label: String, below: Double?, above: Double?, now: TimeInterval) -> Double? {
        guard let (v, at) = values[label], now - at < 1.0, let rate = heldRates[label] else { return nil }
        let lag = now - at + Self.lead
        if let limit = below, above == nil {
            guard v < limit else { return 0 }
            guard rate > 0 else { return 1 }
            return min(1, (limit - v) / (rate * lag))
        }
        if let limit = above, below == nil {
            guard v > limit else { return 0 }
            guard rate < 0 else { return 1 }
            return min(1, (v - limit) / (-rate * lag))
        }
        return nil
    }
    /// Labels a keep rule depends on: for those, look ahead with how the number moves while the key is held.
    private lazy var keptLabels: Set<String> = {
        func collect(_ s: Sensor) -> [String] {
            switch s {
            case .number(let l, _, _): return [l]
            case .all(let parts): return parts.flatMap(collect)
            default: return []
            }
        }
        return Set(setup.rules.flatMap { r -> [String] in if case .keep = r.act { collect(r.when) } else { [] } })
    }()
    /// Text on screen when the run began: a stop rule doesn't fire on what was already there (a previous result).
    private var startText: String?
    /// How far ahead a number condition looks, like easing off before a limit: about one reading's delay and a bit.
    static let lead: TimeInterval = 0.3
    private var numberBoxes: [String: CGRect] = [:]
    private var lastFullRead = -Double.infinity
    private var nextBox = 0
    private lazy var labels: [String] = {
        func collect(_ s: Sensor) -> [String] {
            switch s {
            case .number(let l, _, _): return [l]
            case .all(let parts): return parts.flatMap(collect)
            default: return []
            }
        }
        return Array(Set(setup.rules.flatMap { collect($0.when) })).sorted()
    }()

    /// The middle of a color band across the player's rows, relative to the area (nil when it isn't there).
    static func bandMiddle(_ frame: KumoroFrame, paint: KumoroGameScene.Paint, rows: ClosedRange<Double>) -> Double? {
        var sum = 0.0, n = 0
        let step = max(3, frame.width / 320)
        let y0 = Int(rows.lowerBound * Double(frame.height)), y1 = Int(rows.upperBound * Double(frame.height))
        var y = y0
        while y <= y1 {
            var x = 0
            while x < frame.width {
                let (r, g, b) = frame.rgb(x, y)
                if paint.matches(r, g, b) { sum += Double(x); n += 1 }
                x += step
            }
            y += step
        }
        return n < 4 ? nil : sum / Double(n) / Double(frame.width)
    }

    private func holds(_ sensor: Sensor, _ frame: KumoroFrame, now: TimeInterval) -> Bool {
        switch sensor {
        case .always: return true
        case .player(let side, let line):
            guard let p = watch?.player?.center else { return false }
            switch side {
            case .left: return p.x < line
            case .right: return p.x > line
            case .above: return p.y < line
            case .below: return p.y > line
            case .center: return abs(p.x - line) <= 0.03
            }
        case .align(let side, let paint, let margin):
            guard let p = watch?.player else { return false }
            let rows = Double(max(0, p.box.minY))...Double(min(1, max(p.box.minY, p.box.maxY)))
            guard let mid = Self.bandMiddle(frame, paint: paint, rows: rows) else { return false }
            switch side {
            case .left: return p.center.x < mid - margin
            case .right: return p.center.x > mid + margin
            default: return abs(p.center.x - mid) <= margin   // centred on the band
            }
        case .color(let paint, let zone, let present):
            let found = !KumoroBlob.find(frame, paint: paint, zone: zone, step: max(3, frame.width / 320), minCells: 2).isEmpty
            return found == present
        case .scroll(let moving, let forAtLeast):
            guard let s = scrollState else { return false }
            return s.moving == moving && now - s.since >= forAtLeast
        case .text(let t): return text.contains(t)
        case .lifeLost: return lifeLostAt.map { now - $0 < 0.3 } ?? false
        case .number(let label, let below, let above):
            // A number not read recently counts as unknown: nothing fires on stale readings.
            guard let (v, at) = values[label], now - at < 1.0 else { return false }
            // Compare where the number is heading: rising toward a "below" limit lets go early, and the reverse.
            // For a keep rule the question is "what if I hold it", so use the held trend once it's known.
            let rate = keptLabels.contains(label) ? heldRates[label] ?? rates[label] ?? 0 : rates[label] ?? 0
            let ahead = v + rate * (now - at + Self.lead)
            return (below.map { max(v, ahead) < $0 } ?? true) && (above.map { min(v, ahead) > $0 } ?? true)
        case .all(let parts): return parts.allSatisfy { holds($0, frame, now: now) }
        }
    }

    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
        guard end == nil else { return [] }
        // The time limit is checked here too, not only on the timer: a busy frame queue can starve the timer.
        if let started, now - started >= setup.duration {
            finish("Time up.", now)
            return [.finish(outcome)]
        }
        var actions: [KumoroRealtimeAction] = []
        if tracing {
            trace = [:]
            for label in labels {
                if let (v, at) = values[label] { trace?["number \(label)"] = v; trace?["number \(label) age ms"] = Int((now - at) * 1000) }
                if let r = heldRates[label] { trace?["number \(label) rise per s while held"] = r }
            }
        }
        if started == nil {
            started = now
            log.add(now, "started")
            actions += setup.hold.map { .press($0, hold: setup.duration) }
        }
        if var w = watch {
            if w.add(frame, now: now) == .lifeLost {
                lifeLostAt = now
                log.add(now, "life lost")
            }
            // Scrolling: moving when the view shifted this frame, smoothed over a few frames by the state's age.
            let moved = abs(w.scroll.total - lastScroll) > 0.0005
            lastScroll = w.scroll.total
            if scrollState?.moving != moved { scrollState = (moved, now) }
            watch = w
        }
        // Once a second, what the sensors see (numbers only), so a rule that never fires can be explained.
        if now - lastProbe >= 1, let w = watch {
            lastProbe = now
            var line = w.player.map { String(format: "player %.2f,%.2f", $0.center.x, $0.center.y) } ?? "no player"
            for rule in setup.rules {
                var band: KumoroGameScene.Paint?
                if case .align(_, let paint, _) = rule.when { band = paint }
                if case .follow(let paint, _, _, _, _) = rule.act { band = paint }
                if let paint = band, let p = w.player {
                    let rows = Double(max(0, p.box.minY))...Double(min(1, max(p.box.minY, p.box.maxY)))
                    line += Self.bandMiddle(frame, paint: paint, rows: rows).map { String(format: ", band %.2f", $0) } ?? ", no band"
                    break
                }
            }
            log.add(now, line)
        }
        // Full reads: every second (half a second for text cues). Between them, a number's own box about 10 times a
        // second. One read runs at a time, so they take turns.
        let boxes = labels.compactMap { numberBoxes[$0] }
        if now - lastRead >= 0.1 {
            if now - lastFullRead >= (setup.rules.contains { Self.reads($0.when) == false } ? 0.5 : 1.0) || boxes.isEmpty {
                if now - lastFullRead >= 0.3 {
                    lastFullRead = now
                    lastRead = now
                    actions.append(.read(CGRect(x: 0, y: 0, width: 1, height: 1)))
                }
            } else {
                lastRead = now
                nextBox += 1
                actions.append(.read(boxes[nextBox % boxes.count]))
            }
        }
        for (i, rule) in setup.rules.enumerated() {
            // Hold-while: decided on every frame, held while true and let go the moment it isn't.
            if tracing, case .keep(let k) = rule.act, case .number(let label, let below, let above) = rule.when {
                let s = throttleShare(label, below: below, above: above, now: now)
                trace?["rule \(i + 1) \(k)"] = s.map { $0 >= 0.98 ? "hold" : $0 <= 0.05 ? "let go" : String(format: "pulse %.0f%%", $0 * 100) }
                    ?? (holds(rule.when, frame, now: now) ? "hold (trend not learned yet)" : "let go")
            }
            if case .keep(let k) = rule.act, case .number(let label, let below, let above) = rule.when,
               let share = throttleShare(label, below: below, above: above, now: now), share < 0.98 {
                fullThrottle = false
                if share <= 0.05 {
                    if keeping.remove(i) != nil { actions.append(.release(k)) }
                } else if now - (lastPulse[i] ?? -.infinity) >= Self.pulseBeat {
                    lastPulse[i] = now
                    keeping.insert(i)
                    fired[i, default: 0] += 1
                    actions.append(.keep(k, for: max(0.03, share * Self.pulseBeat)))
                }
                continue
            }
            if case .keep(let k) = rule.act {
                if case .number = rule.when { fullThrottle = true }
                if holds(rule.when, frame, now: now) {
                    if !keeping.contains(i) { fired[i, default: 0] += 1; keeping.insert(i) }
                    actions.append(.keep(k, for: 0.2))
                } else if keeping.remove(i) != nil {
                    actions.append(.release(k))
                }
                continue
            }
            if case .follow(let paint, let left, let right, let ahead, let gain) = rule.act {
                guard now - (lastFired[i] ?? -.infinity) >= rule.every else { continue }
                lastFired[i] = now
                let a = holds(rule.when, frame, now: now) ? steer(frame, paint: paint, ahead: ahead, gain: gain, beat: rule.every, now: now) : nil
                let want: Character? = a.map { $0.toRight ? right : left }
                if let held = steerKey, held != want { actions.append(.release(held)); steerKey = nil }
                if let a, let want {
                    actions.append(.keep(want, for: a.hold))
                    steerKey = want
                    fired[i, default: 0] += 1
                }
                continue
            }
            guard now - (lastFired[i] ?? -.infinity) >= rule.every, holds(rule.when, frame, now: now) else { continue }
            switch rule.act {
            case .press(let k, let h): actions.append(.press(k, hold: h))
            case .click(let p):
                guard clicked < Self.maxClicks else { continue }
                clicked += 1
                actions.append(.click(p))
            case .clickOn(let paint):
                guard clicked < Self.maxClicks else { continue }
                var zone = CGRect(x: 0, y: 0, width: 1, height: 1)
                if case .color(_, let z, true) = rule.when { zone = z }
                guard let target = KumoroBlob.find(frame, paint: paint, zone: zone, step: max(3, frame.width / 320), minCells: 2).first
                else { if tracing { trace?["rule \(i + 1) click"] = "nothing of that color" }; continue }
                if tracing { trace?["rule \(i + 1) click"] = String(format: "target at %.2f, %.2f", target.center.x, target.center.y) }
                clicked += 1
                actions.append(.click(target.center))
            case .stop(let why):
                // Text that was already showing at the start (the last run's result) doesn't end this run.
                if case .text(let t) = rule.when, startText?.contains(t) == true { continue }
                finish("Rule \(i + 1) stopped: \(why).", now); return actions
            case .keep, .follow: continue
            }
            lastFired[i] = now
            fired[i, default: 0] += 1
        }
        // A lost life with no rule for it hands back to the model: something new is needed.
        if lifeLostAt == now, !setup.rules.contains(where: { $0.when == .lifeLost }) { finish("A life was lost.", now) }
        return actions
    }

    /// One beat of steering: which way and how long to hold, or nil to let go (on the line, or nothing seen).
    /// Aims at a blend of the band's middle at the player's rows and further up (where it goes next), and damps by
    /// how fast the offset is already shrinking, so it eases in instead of overshooting.
    func steer(_ frame: KumoroFrame, paint: KumoroGameScene.Paint, ahead: Double, gain: Double, beat: TimeInterval,
               now: TimeInterval) -> (toRight: Bool, hold: TimeInterval)? {
        guard let p = watch?.player else { if tracing { trace?["steer"] = "player not seen" }; return nil }
        let top = Double(max(0, p.box.minY)), bottom = Double(min(1, max(p.box.minY, p.box.maxY)))
        guard let here = Self.bandMiddle(frame, paint: paint, rows: top...bottom) else { if tracing { trace?["steer"] = "road not seen" }; return nil }
        var target = here
        var nextMid: Double?
        if ahead > 0, top > 0.02, let next = Self.bandMiddle(frame, paint: paint, rows: max(0, top - ahead)...top) {
            target = 0.6 * here + 0.4 * next
            nextMid = next
        }
        let offset = target - p.center.x                       // + means the band's middle is to the right
        if let last = lastOffset, now - last.at > 0.01 {
            offsetRate = 0.6 * offsetRate + 0.4 * (offset - last.value) / (now - last.at)
        }
        lastOffset = (offset, now)
        let off = abs(here - p.center.x)
        offsetSum += off; offsetCount += 1; offsetMax = max(offsetMax, off)
        // Damped: an offset already closing fast needs less (or the other key, to stop the swing).
        let u = (offset + 0.12 * offsetRate) * gain
        if tracing {
            trace?["player_x"] = p.center.x; trace?["road_middle_here"] = here
            if let nextMid { trace?["road_middle_ahead"] = nextMid }
            trace?["aim_x"] = target; trace?["offset"] = offset; trace?["offset_rate"] = offsetRate; trace?["steer_signal"] = u
        }
        guard abs(u) > 0.008 else { if tracing { trace?["steer"] = "on the line: no key" }; return nil }
        let share = min(1, abs(u) / Self.fullSteer)
        // A full beat is held a little past the next one so the key doesn't flicker up between beats.
        let hold = share >= 1 ? beat + 0.04 : max(0.02, share * beat)
        if tracing { trace?["steer"] = String(format: "%@ for %.0f ms (%.0f%% of the beat)", u > 0 ? "right" : "left", hold * 1000, share * 100) }
        return (u > 0, hold)
    }

    private func finish(_ why: String, _ now: TimeInterval) {
        guard end == nil else { return }
        end = why
        log.add(now, "end: " + why)
    }

    var outcome: String {
        var parts = [end ?? "Time up."]
        if clicked > 0 { parts.append("Clicks: \(clicked).") }
        if offsetCount > 0 {
            parts.append(String(format: "Steering: off the band's middle by %.3f on average, %.3f at most (fractions of the width).",
                                offsetSum / Double(offsetCount), offsetMax))
        }
        parts.append("Rules fired: " + setup.rules.indices.map { "\($0 + 1)×\(fired[$0, default: 0])" }.joined(separator: ", ") + ".")
        if let w = watch {
            parts.append(w.player == nil ? "The player (that color) wasn't seen." : String(format: "Sideways progress %+.2f screens (right is +).", w.progress))
            if let m = w.motion.share { parts.append("The view was moving in \(Int((m * 100).rounded()))% of frames.") }
            if let l = w.lives { parts.append("Lives shown: \(l).") }
        }
        return parts.joined(separator: " ")
    }

    func tick(now: TimeInterval) -> [KumoroRealtimeAction] {
        guard let started else { return [] }
        if end == nil, now - started >= setup.duration { finish("Time up.", now) }
        return end == nil ? [] : [.finish(outcome)]
    }
}
