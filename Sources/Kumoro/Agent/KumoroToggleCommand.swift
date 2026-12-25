import Foundation

/// Exact desired checkbox states. Each field is independently resolved before a write.
struct KumoroToggleCommand: Equatable {
    struct Change: Equatable { let label: String; let enabled: Bool }
    let page: String?
    let changes: [Change]

    static func parse(_ raw: String) -> Self? {
        let source = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = source
        var page: String?
        if source.lowercased().hasPrefix("on the "), let range = source.range(of: " page, ", options: .caseInsensitive) {
            page = String(source[source.index(source.startIndex, offsetBy: 7)..<range.lowerBound])
            body = String(source[range.upperBound...])
        }
        if body.hasSuffix(".") || body.hasSuffix("!") { body.removeLast() }
        let clauses = body.components(separatedBy: " and ")
        guard (1...2).contains(clauses.count) else { return nil }
        var changes: [Change] = []
        for clause in clauses {
            let lower = clause.lowercased()
            let label: String, enabled: Bool
            if let prefix = ["turn on ", "enable ", "turn off ", "disable "].first(where: lower.hasPrefix) {
                label = String(clause.dropFirst(prefix.count))
                enabled = prefix == "turn on " || prefix == "enable "
            } else if lower.hasPrefix("leave "), let suffix = [" on", " off"].first(where: lower.hasSuffix) {
                label = String(clause.dropFirst(6).dropLast(suffix.count))
                enabled = suffix == " on"
            } else { return nil }
            guard !label.isEmpty, label.count <= 60,
                  label.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || " _-".unicodeScalars.contains($0) }),
                  !["and", "then", "without"].contains(where: { KumoroGate.mentions(label, $0) }),
                  !changes.contains(where: { $0.label.caseInsensitiveCompare(label) == .orderedSame }) else { return nil }
            changes.append(.init(label: label, enabled: enabled))
        }
        return Self(page: page, changes: changes)
    }
}
