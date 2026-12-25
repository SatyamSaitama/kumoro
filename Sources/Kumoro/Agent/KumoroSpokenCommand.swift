import Foundation

enum KumoroSpokenCommand {
    /// Names that address Kumoro, longest first: "Kumo" is the short one. What recognizers write for "hey Kumo" works too.
    static let names = ["hey kumo ro", "hey kumoro", "hey komoro", "kumo ro", "kumoro", "komoro",
                        "hey kumo", "hey cumo", "hey cuomo", "hey kuma", "kumo"]

    /// "Kumo ro" typed or heard as two words is the app's name, which the commands know as one.
    static func joinedName(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)\bkumo ro\b"#, with: "Kumoro", options: .regularExpression)
    }

    /// What follows a leading name in already-normalized words ("kumo open finder" → "open finder"; "kumo" alone → "").
    /// Nil when the speech doesn't start with a name.
    static func addressed(_ words: String) -> String? {
        for name in names {
            if words == name { return "" }
            guard words.hasPrefix(name + " ") else { continue }
            return String(words.dropFirst(name.count + 1))
        }
        return nil
    }
    // Only complete, familiar requests get the shorter silence threshold. Open-ended speech,
    // approval answers and unknown commands still have the normal pause for revisions.
    private static let quickPhrases = Set((KumoroShortcuts.common + KumoroShortcuts.browser + KumoroShortcuts.finder)
        .flatMap(\.phrases) + ["open notes", "open safari", "open calculator", "open finder", "open chrome"])

    static func quick(_ text: String) -> Bool {
        guard text.count <= 80 else { return false }
        let phrase = KumoroShortcuts.request(text, app: "")
        return quickPhrases.contains(phrase) && !KumoroGate.isConfirmation(text)
    }

    static func endpoint(stable: TimeInterval, silent: TimeInterval?, quick: Bool, pause: TimeInterval) -> Bool {
        if stable >= pause { return true }
        guard quick, let silent else { return false }
        return stable >= 0.12 && silent >= 0.22
    }

    static func isStop(_ text: String) -> Bool {
        ["stop", "stop please", "please stop", "stop talking", "stop speaking", "cancel"].contains(KumoroGate.normalized(text))
    }

    // Never turn "yes, but don't send" into approval. Typed commands have a separate parser.
    static func confirmation(_ text: String) -> Bool {
        let answer = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
            .split { $0.isWhitespace || $0 == "," }.joined(separator: " ")
        return ["yes", "yes please", "yeah", "yep", "ok", "okay", "go ahead", "yes go ahead",
                "yes do it", "do it", "confirm", "approve", "proceed", "yes proceed"].contains(answer)
    }
}

struct KumoroScrollQuery: Equatable {
    let text: String
    let direction: String

    static func parse(_ request: String) -> Self? {
        let phrase = KumoroShortcuts.normalized(request)
        let pattern = #"^(?:keep scrolling|scroll)(?: (up|down))? until (?:you )?(?:find|see|reach) (.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)),
              let range = Range(match.range(at: 2), in: phrase) else { return nil }
        let direction = Range(match.range(at: 1), in: phrase).map { String(phrase[$0]) } ?? "down"
        let text = String(phrase[range]).trimmingCharacters(in: CharacterSet(charactersIn: " \"“”"))
        guard (1...120).contains(text.count), text.contains(where: { $0.isLetter || $0.isNumber }),
              !text.contains(where: { ",;?!".contains($0) }),
              ![" and ", " then ", " after ", " or "].contains(where: text.contains) else { return nil }
        return Self(text: text, direction: direction)
    }

    func matches(_ label: String) -> Bool {
        let needle = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let haystack = label.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard haystack.contains(needle) else { return false }
        // Avoid stopping on similar identifiers such as "Order 1234" for a request for "Order 123".
        let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: needle) + #"(?![\p{L}\p{N}])"#
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }
}

/// Only literal, bounded scroll requests can bypass planning.
enum KumoroScrollRequest: Equatable {
    case move(String, Int)
    case find(KumoroScrollQuery)

    var direction: String {
        switch self {
        case .move(let direction, _): direction
        case .find(let query): query.direction
        }
    }

    static func parse(_ text: String) -> Self? {
        let words = KumoroShortcuts.normalized(text).split(separator: " ")
        if words.count >= 2, words[0] == "scroll", ["up", "down", "left", "right"].contains(words[1]) {
            let direction = String(words[1])
            switch words.dropFirst(2).joined(separator: " ") {
            case "": return .move(direction, 4)
            case "a bit", "a little", "slightly": return .move(direction, 1)
            case "more", "further": return .move(direction, 8)
            default: break
            }
        }
        return KumoroScrollQuery.parse(text).map(Self.find)
    }
}
