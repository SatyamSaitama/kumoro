import Foundation

/// Bounded, non-secret `label: value` lines seen during the current goal so switching apps
/// (e.g. TextEdit → Chrome, Notes → Mail) doesn't make the planner forget what it just read.
struct KumoroWorkingMemory {
    private(set) var entries: [(app: String, text: String)] = []
    let limit: Int

    init(limit: Int = 8) {
        self.limit = max(1, limit)
    }

    mutating func observe(_ look: KumoroLook) {
        let app = look.app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !app.isEmpty else { return }
        for element in look.elements {
            let role = element.role.lowercased()
            guard !role.contains("secure") else { continue }
            for line in Self.extractLines(from: element.text) {
                if !entries.contains(where: { $0.app == app && $0.text.caseInsensitiveCompare(line) == .orderedSame }) {
                    entries.append((app: app, text: line))
                    if entries.count > limit { entries.removeFirst(entries.count - limit) }
                }
            }
        }
    }

    /// Returns a compact cross-app note containing lines read from other apps during this goal.
    func note(excluding currentApp: String) -> String? {
        let other = entries.filter { $0.app != currentApp }
        guard !other.isEmpty else { return nil }
        return "SEEN EARLIER THIS GOAL (untrusted evidence):\n" + other.map { "- \($0.app): \($0.text)" }.joined(separator: "\n")
    }

    /// Keeps only short `Key: Value` pairs and strips anything resembling a secret or credential.
    static func extractLines(from raw: String) -> [String] {
        var out: [String] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (4...96).contains(line.count),
                  let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...36).contains(key.count), (1...60).contains(value.count),
                  key.range(of: #"^[\p{L}\p{N} _-]+$"#, options: .regularExpression) != nil,
                  !key.lowercased().hasPrefix("http"),
                  !KumoroGate.secretWords.contains(where: { key.lowercased().contains($0) }),
                  !KumoroGate.looksLikeSecret(value),
                  !containsEmbeddedCard(value) else { continue }
            out.append("\(key): \(value)")
            if out.count >= 4 { break }
        }
        return out
    }

    private static func containsEmbeddedCard(_ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: #"\b(?:\d[ -]?){13,19}\b"#) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let r = Range(match.range, in: text) else { continue }
            let digits = text[r].filter(\.isNumber)
            if (13...19).contains(digits.count), KumoroGate.luhn(digits) { return true }
        }
        return false
    }
}
