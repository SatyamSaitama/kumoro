import Foundation

/// Pure, deterministic router for optional Raycast MCP Quicklinks/Snippets and Kumoro's free Local Workflow Library.
/// Enforces whole-request matching, ambiguity disambiguation, strict URL/snippet validation, and zero silent fallbacks.
enum KumoroRaycastRouter {
    struct ChoiceOption: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case quicklink(KumoroRaycastQuicklink)
            case snippet(KumoroRaycastSnippet)
        }
        let id: String
        let label: String
        let kind: Kind
    }

    struct PendingChoice: Equatable, Sendable {
        let originalGoal: String
        let options: [ChoiceOption]
    }

    enum RouteResult: Equatable, Sendable {
        case unhandled
        case openQuicklink(title: String, url: URL, source: KumoroRaycastSource)
        case insertSnippet(title: String, text: String, source: KumoroRaycastSource)
        case needsChoice(question: String, pending: PendingChoice)
        case blocked(String)
        case unavailable(String)
    }

    enum Intent: Equatable, Sendable {
        case none
        case quicklink(query: String, explicit: Bool)
        case snippet(query: String, explicit: Bool)
        case unsupportedExplicit(String)
        case compoundBlocked(String)
    }

    /// Parses finalized user speech/text strictly; rejects compound requests that sneak in a follow-on mutation.
    static func parseIntent(_ raw: String) -> Intent {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard !lower.isEmpty else { return .none }

        // Block trailing consequential actions ("insert my template and send it", "open my dashboard and delete...").
        let mentionsWorkflow = lower.contains("quicklink") || lower.contains("snippet") || lower.contains("template") || lower.contains("raycast")
        if mentionsWorkflow,
           lower.range(of: #"\b(?:and\s+(?:then\s+)?(?:send|submit|post|publish|delete|remove|pay|buy|reply|forward|merge|close|email))\b"#, options: .regularExpression) != nil {
            return .compoundBlocked("I won’t combine inserting or opening a workflow with sending or deleting automatically. Ask for one step at a time.")
        }

        // Explicit unsupported Raycast capabilities — precise status, never a guessed fallback.
        if lower.contains("raycast") {
            let blockedWords: [(String, String)] = [
                ("clipboard", "Raycast clipboard history is excluded for privacy."),
                ("password", "Raycast passwords and one-time codes are excluded for security."),
                ("one-time code", "Raycast passwords and one-time codes are excluded for security."),
                ("uninstall", "App uninstall via Raycast is not enabled."),
                ("script command", "Arbitrary Raycast script commands are not enabled."),
                ("calendar", "Raycast Calendar lookup isn’t enabled in this pilot yet."),
                ("note", "Raycast Notes search isn’t enabled in this pilot yet."),
                ("focus", "Raycast Focus isn’t enabled in this pilot yet."),
                ("github", "Raycast GitHub tools aren’t enabled in this pilot yet."),
                ("linear", "Raycast Linear tools aren’t enabled in this pilot yet.")
            ]
            for (needle, reason) in blockedWords where lower.contains(needle) {
                return .unsupportedExplicit(reason)
            }
        }

        // Explicit snippet requests: "insert my follow-up template in this draft", "put my meeting notes snippet here"
        let snippetPatterns = [
            #"(?i)^(?:please\s+)?(?:insert|put|paste|type|use)\s+(?:my\s+)?(?:raycast\s+)?(.+?)(?:\s+snippet|\s+template)?(?:\s+(?:in|into)\s+(?:this|the)\s+(?:draft|field|box|message|email|doc|document|note)|\s+here)?\s*[.!?]?$"#
        ]
        if lower.contains("snippet") || lower.contains("template") {
            for pat in snippetPatterns {
                if let q = captureGroup(trimmed, pattern: pat) {
                    let clean = stripAffixes(q, removing: ["raycast", "snippet", "template", "named"])
                    if !clean.isEmpty {
                        return .snippet(query: clean, explicit: lower.contains("raycast") || lower.contains("snippet") || lower.contains("template"))
                    }
                }
            }
        }

        // Explicit/named quicklink requests: "open my launch dashboard", "open my docs quicklink", "raycast open launch dashboard"
        let linkPatterns = [
            #"(?i)^(?:please\s+)?(?:raycast\s+)?open\s+(?:my\s+)?(?:raycast\s+)?(.+?)(?:\s+quicklink)?\s*[.!?]?$"#
        ]
        for pat in linkPatterns {
            if let q = captureGroup(trimmed, pattern: pat) {
                let explicit = lower.contains("raycast") || lower.contains("quicklink")
                let clean = stripAffixes(q, removing: ["raycast", "quicklink", "named", "link"])
                if !clean.isEmpty {
                    return .quicklink(query: clean, explicit: explicit)
                }
            }
        }

        if lower.contains("raycast") {
            return .unsupportedExplicit("Only static Quicklinks and plain-text Snippets are enabled in this Raycast pilot.")
        }
        return .none
    }

    /// Resolves a user's spoken reply to a prior disambiguation question ("Client follow-up or interview follow-up?").
    static func resolveChoice(reply: String, pending: PendingChoice, approvedHosts: Set<String>) -> RouteResult {
        let lower = reply.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return .unhandled }

        let matched: ChoiceOption?
        if lower.contains("first") || lower == "1" || lower == "one" {
            matched = pending.options.first
        } else if lower.contains("second") || lower == "2" || lower == "two", pending.options.count >= 2 {
            matched = pending.options[1]
        } else {
            let exact = pending.options.filter { $0.label.lowercased() == lower }
            let partial = pending.options.filter { $0.label.lowercased().contains(lower) || lower.contains($0.label.lowercased()) }
            let hits = exact.isEmpty ? partial : exact
            matched = hits.count == 1 ? hits.first : nil
        }
        guard let choice = matched else {
            return .needsChoice(question: disambiguationQuestion(pending.options), pending: pending)
        }
        return validateOption(choice, approvedHosts: approvedHosts)
    }

    static func routeQuicklinks(
        query: String,
        candidates: [KumoroRaycastQuicklink],
        approvedHosts: Set<String>,
        originalGoal: String,
        explicit: Bool
    ) -> RouteResult {
        let hits = matchItems(query: query, items: candidates, name: \.name, aliases: \.aliases)
        if hits.isEmpty {
            return explicit ? .unavailable("No saved Quicklink matched “\(query)”.") : .unhandled
        }
        if hits.count > 1 {
            let opts = hits.prefix(3).map { ChoiceOption(id: $0.id, label: $0.name, kind: .quicklink($0)) }
            return .needsChoice(question: disambiguationQuestion(opts), pending: PendingChoice(originalGoal: originalGoal, options: opts))
        }
        return validateOption(ChoiceOption(id: hits[0].id, label: hits[0].name, kind: .quicklink(hits[0])), approvedHosts: approvedHosts)
    }

    static func routeSnippets(
        query: String,
        candidates: [KumoroRaycastSnippet],
        originalGoal: String,
        explicit: Bool
    ) -> RouteResult {
        let hits = matchItems(query: query, items: candidates, name: \.name, aliases: \.aliases)
        if hits.isEmpty {
            return explicit ? .unavailable("No saved Snippet matched “\(query)”.") : .unhandled
        }
        if hits.count > 1 {
            let opts = hits.prefix(3).map { ChoiceOption(id: $0.id, label: $0.name, kind: .snippet($0)) }
            return .needsChoice(question: disambiguationQuestion(opts), pending: PendingChoice(originalGoal: originalGoal, options: opts))
        }
        return validateOption(ChoiceOption(id: hits[0].id, label: hits[0].name, kind: .snippet(hits[0])), approvedHosts: [])
    }

    private static func validateOption(_ option: ChoiceOption, approvedHosts: Set<String>) -> RouteResult {
        switch option.kind {
        case .quicklink(let link):
            switch KumoroRaycastValidation.validateQuicklinkURL(link.urlString, approvedHosts: approvedHosts) {
            case .success(let url):
                return .openQuicklink(title: link.name, url: url, source: link.source)
            case .failure(let err):
                return .blocked("Quicklink “\(link.name)” blocked: \(err.localizedDescription)")
            }
        case .snippet(let snippet):
            switch KumoroRaycastValidation.validateSnippetText(snippet.text) {
            case .success(let text):
                return .insertSnippet(title: snippet.name, text: text, source: snippet.source)
            case .failure(let err):
                return .blocked("Snippet “\(snippet.name)” blocked: \(err.localizedDescription)")
            }
        }
    }

    private static func matchItems<T>(query: String, items: [T], name: (T) -> String, aliases: (T) -> [String]) -> [T] {
        let q = normalizedPhrase(query)
        guard !q.isEmpty else { return [] }
        let exact = items.filter { item in
            let names = [name(item)] + aliases(item)
            return names.contains { normalizedPhrase($0) == q }
        }
        if !exact.isEmpty { return exact }
        return items.filter { item in
            let names = [name(item)] + aliases(item)
            return names.contains { n in
                let nn = normalizedPhrase(n)
                return nn.contains(q) || (q.count >= 4 && q.contains(nn))
            }
        }
    }

    private static func disambiguationQuestion(_ options: [ChoiceOption]) -> String {
        if options.count == 2 {
            return "\(options[0].label) or \(options[1].label)?"
        }
        return "Which one: \(options.map(\.label).joined(separator: ", "))?"
    }

    private static func normalizedPhrase(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func stripAffixes(_ s: String, removing tokens: [String]) -> String {
        var words = s.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        let drop = Set(tokens)
        while let first = words.first, drop.contains(first) || first == "my" || first == "the" { words.removeFirst() }
        while let last = words.last, drop.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    private static func captureGroup(_ text: String, pattern: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = rx.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}
