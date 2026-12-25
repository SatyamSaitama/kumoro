import Foundation

/// Learning from attempts (part of the live loop, see `KumoroLive`): every watched plan is logged with what
/// happened, the plans that made progress without a loss form the level's route, and a cleared level's route is
/// saved so the next time it replays locally instead of being worked out again.
struct KumoroAttempts {
    struct Attempt: Equatable {
        var moves: [KumoroGameManeuver.Move]
        var outcome: String
        var good: Bool
    }

    private(set) var log: [Attempt] = []
    /// Plans since the level started that progressed without losing a life.
    private(set) var route: [KumoroGameManeuver.Move.Plan] = []
    /// The level shown on screen ("1" for "LEVEL 01"), when read.
    private(set) var level: String?
    private(set) var cleared: [String] = []

    /// Records one plan's result. Returns a route to save when it completed a level.
    mutating func record(_ moves: [KumoroGameManeuver.Move], outcome: String) -> (level: String, route: [KumoroGameManeuver.Move.Plan])? {
        if let seen = Self.level(in: outcome), seen != level {
            level = seen
            route = []
        }
        let progress = Self.progress(in: outcome) ?? 0
        let lost = outcome.contains("Lost a life") || outcome.contains("disappeared")
        let good = !lost && !outcome.contains("Nothing moved") && progress >= 0.08
        log.append(Attempt(moves: moves, outcome: outcome, good: good))
        if log.count > 12 { log.removeFirst() }
        if good || outcome.contains("level is complete") { route.append(moves.map(\.row)) }
        guard outcome.contains("level is complete"), let level else { return nil }
        defer { cleared.append(level); route = []; self.level = nil }
        return (level, route)
    }

    static func level(in text: String) -> String? {
        guard let m = text.range(of: #"(?i)\blevel\s*0*(\d{1,3})\b"#, options: .regularExpression) else { return nil }
        return String(text[m].filter(\.isNumber).drop(while: { $0 == "0" })).nonEmpty ?? "0"
    }

    static func progress(in text: String) -> Double? {
        guard let m = text.range(of: #"Progress [+-]\d+\.\d+"#, options: .regularExpression) else { return nil }
        return Double(text[m].dropFirst("Progress ".count))
    }

    /// For the model: what was tried and what happened, newest last, and what's saved.
    func note(saved: [String]) -> String {
        var lines = ["ATTEMPTS (this task, newest last; progress is in screens, right is +):"]
        for (i, a) in log.enumerated() {
            lines.append("\(i + 1). " + a.moves.map { "[\(KumoroGameManeuver.keyName($0.key)),\($0.start),\($0.hold)]" }.joined()
                         + " → " + a.outcome + (a.good ? " (kept)" : ""))
        }
        let recent = log.suffix(3)
        if recent.count == 3, recent.allSatisfy({ abs(Self.progress(in: $0.outcome) ?? 0) < 0.1 }) {
            lines.append("STUCK: the last 3 plans made no progress at the same place. Don't repeat them. Something here has to be "
                         + "used or approached differently: push a box or crate against the ledge or wall and jump onto it to reach "
                         + "higher ground, back up for a longer run-up, jump from the very edge, or wait for a moving enemy or platform.")
        }
        lines.append("Learn from these: after a lost life change one specific thing at the place it failed (jump earlier or later, "
                     + "hold shorter, stop and wait for a moving enemy). Never resend a plan that failed at the same place. "
                     + "Plans marked kept are this level's route so far.")
        if !saved.isEmpty {
            lines.append("SAVED ROUTES (cleared before): level " + saved.joined(separator: ", ")
                         + ". At the very start of one of these levels, reply {\"op\":\"play\",\"game\":\"replay\",\"level\":\"N\"} to replay it locally.")
        }
        return lines.joined(separator: "\n")
    }
}

extension KumoroGameManeuver.Move {
    /// One move as stored: [key, start, hold].
    typealias Row = [Double]
    typealias Plan = [Row]
    var row: Row { [Double(key.unicodeScalars.first!.value), start, hold] }
    init?(row: Row) {
        guard row.count == 3, let u = UnicodeScalar(UInt32(row[0])) else { return nil }
        self.init(key: Character(u), start: row[1], hold: row[2])
    }
}

/// Saved routes, per game and level, kept between runs (Application Support/Kumoro/Routes.json).
/// Only key timings are stored: no screen content.
final class KumoroRouteStore {
    private let url: URL
    private var routes: [String: [KumoroGameManeuver.Move.Plan]]

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kumoro/Routes.json")) {
        self.url = url
        routes = (try? JSONDecoder().decode([String: [KumoroGameManeuver.Move.Plan]].self, from: Data(contentsOf: url))) ?? [:]
    }

    private static func key(_ game: String, _ level: String) -> String { game + "#" + level }

    func route(game: String, level: String) -> [[KumoroGameManeuver.Move]]? {
        routes[Self.key(game, level)].map { $0.map { $0.compactMap(KumoroGameManeuver.Move.init(row:)) } }
    }

    func levels(game: String) -> [String] {
        routes.keys.filter { $0.hasPrefix(game + "#") }.map { String($0.dropFirst(game.count + 1)) }
            .sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
    }

    func save(game: String, level: String, route: [KumoroGameManeuver.Move.Plan]) {
        guard !route.isEmpty else { return }
        routes[Self.key(game, level)] = route
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(routes).write(to: url, options: .atomic)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
