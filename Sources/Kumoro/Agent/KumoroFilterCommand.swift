import Foundation

/// An explicitly named filter with a single value and an instruction to open its matching result.
struct KumoroFilterCommand: Equatable {
    var page: String?
    var field: String
    var value: String

    static func parse(_ raw: String) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"(?i)^(?:on the ([\p{L}\p{N} _-]+) page, )?filter by ([\p{L}\p{N} _-]+) ([\p{L}\p{N}._-]+) and open the matching result[.!]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let label = Range(match.range(at: 2), in: text), let value = Range(match.range(at: 3), in: text) else { return nil }
        let field = String(text[label]), token = String(text[value])
        guard field.count <= 60, token.count <= 100, !KumoroGate.looksLikeSecret(token),
              !["and", "then", "without"].contains(where: { KumoroGate.mentions(field, $0) }),
              !KumoroGate.secretWords.contains(where: { field.lowercased().contains($0) }) else { return nil }
        let page = Range(match.range(at: 1), in: text).map { String(text[$0]) }
        return Self(page: page, field: field, value: token)
    }

    var resultLabel: String { "Open " + value }
}
