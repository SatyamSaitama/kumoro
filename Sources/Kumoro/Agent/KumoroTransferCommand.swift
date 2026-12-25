import AppKit

/// A single labeled value from the visible TextEdit document to the active page of a named browser.
/// A submission is a separate, scoped action and requires a verified field and fresh approval.
struct KumoroTransferCommand: Equatable {
    var sourceLabel: String
    var filename: String
    var field: String
    var page: String
    var browser: String
    var button: String?

    static func parse(_ raw: String) -> Self? {
        guard case .success(let command) = parseWithReason(raw) else { return nil }
        return command
    }

    /// Parses the strict transfer grammar and reports a fixed diagnostic reason whenever declined.
    static func parseWithReason(_ raw: String) -> Result<Self, KumoroTransferDeclineReason> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains(where: \.isNewline) { return .failure(.multilineValue) }
        let lower = text.lowercased()
        guard lower.hasPrefix("copy ") || lower.hasPrefix("send ") || lower.hasPrefix("transfer ") || lower.hasPrefix("put ") else {
            return .failure(.notTransferPhrase)
        }
        let pattern = #"(?i)^copy the ([\p{L}\p{N} _-]+) from the TextEdit document ([\p{L}\p{N} ._-]+\.txt) into the ([\p{L}\p{N} _-]+) field of the ([\p{L}\p{N} _-]+) page in (Chrome|Google Chrome|Safari)(?:,? then press ([\p{L}\p{N} _-]+)| without submitting)[.!]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            if lower.contains("password") || lower.contains("secret") || lower.contains("api key") || lower.contains("card number") {
                return .failure(.secretFieldOrValue)
            }
            if !lower.contains(".txt") { return .failure(.missingFile) }
            if !lower.contains("chrome") && !lower.contains("safari") { return .failure(.missingBrowser) }
            if !lower.contains(" field") { return .failure(.missingField) }
            if !lower.contains(" page") { return .failure(.missingPage) }
            return .failure(.notTransferPhrase)
        }
        func group(_ n: Int) -> String? { Range(m.range(at: n), in: text).map { String(text[$0]) } }
        guard let label = group(1), !label.isEmpty else { return .failure(.missingSourceLabel) }
        guard let file = group(2), !file.hasPrefix(".") else { return .failure(.missingFile) }
        guard let field = group(3), !field.isEmpty else { return .failure(.missingField) }
        guard let page = group(4), !page.isEmpty else { return .failure(.missingPage) }
        guard let browser = group(5) else { return .failure(.missingBrowser) }
        if [label, field, page].contains(where: { name in
            name.count > 60 || ["and", "then", "without"].contains(where: { KumoroGate.mentions(name, $0) })
        }) {
            return .failure(.compoundInstruction)
        }
        if KumoroGate.secretWords.contains(where: { label.lowercased().contains($0) || field.lowercased().contains($0) }) {
            return .failure(.secretFieldOrValue)
        }
        let button = group(6)
        if let button, button.count > 60 || ["and", "then", "without"].contains(where: { KumoroGate.mentions(button, $0) }) {
            return .failure(.compoundInstruction)
        }
        return .success(Self(sourceLabel: label, filename: file, field: field, page: page,
                             browser: browser.lowercased() == "safari" ? "com.apple.Safari" : "com.google.Chrome", button: button))
    }

    /// Resolves natural paraphrases (such as X01 shorter wording) ONLY when omitted details are unique
    /// in authorized context. Never infers submission from a fill request.
    static func resolveParaphrase(_ raw: String, context: KumoroTransferContext) -> KumoroTransferResolution {
        switch parseWithReason(raw) {
        case .success(let strict):
            return .resolved(strict)
        case .failure(let reason) where reason == .secretFieldOrValue || reason == .multilineValue:
            return .declined(reason)
        case .failure:
            break
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isNewline) else { return .declined(.multilineValue) }
        let pattern = #"(?i)^(?:send|copy|transfer|put)\s+(?:the\s+)?([\p{L}\p{N} _-]+?)\s+from\s+(?:textedit|my note|the note)(?:\s+([\p{L}\p{N}._-]+\.txt))?\s+(?:to|into)\s+(?:the\s+)?(?:(chrome|google chrome|safari)\s+)?([\p{L}\p{N} _-]+?)(?:\s+(?:page|field))?(?:,?\s+(?:then press|and click|and press)\s+([\p{L}\p{N} _-]+)|\s+without submitting)?[.!]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let labelRange = Range(match.range(at: 1), in: text),
              let targetRange = Range(match.range(at: 4), in: text) else {
            return .declined(.notTransferPhrase)
        }
        let label = String(text[labelRange]).trimmingCharacters(in: .whitespaces)
        let targetName = String(text[targetRange]).trimmingCharacters(in: .whitespaces)
        let button = Range(match.range(at: 5), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) }
        if KumoroGate.secretWords.contains(where: { label.lowercased().contains($0) || targetName.lowercased().contains($0) }) {
            return .declined(.secretFieldOrValue)
        }
        let file: String
        if let fRange = Range(match.range(at: 2), in: text) {
            file = String(text[fRange])
        } else if context.openTextEditFiles.count == 1, let only = context.openTextEditFiles.first {
            file = only
        } else if context.openTextEditFiles.count > 1 {
            return .ask(question: "Which TextEdit document has \(label)?", reason: .ambiguousContext)
        } else {
            return .declined(.missingFile)
        }
        let browser: String
        if let bRange = Range(match.range(at: 3), in: text) {
            browser = text[bRange].lowercased() == "safari" ? "com.apple.Safari" : "com.google.Chrome"
        } else if context.activeBrowsers.count == 1, let only = context.activeBrowsers.first {
            browser = only
        } else if context.activeBrowsers.count > 1 {
            return .ask(question: "Should I use Chrome or Safari?", reason: .ambiguousContext)
        } else {
            return .declined(.missingBrowser)
        }
        let pages = (context.activePageTitles[browser] ?? []).filter { $0.localizedCaseInsensitiveContains(targetName) }
        let page: String
        if pages.count == 1 {
            page = pages[0]
        } else if (context.activePageTitles[browser] ?? []).count == 1, let only = context.activePageTitles[browser]?.first {
            page = only
        } else if pages.count > 1 || (context.activePageTitles[browser] ?? []).count > 1 {
            return .ask(question: "Which \(targetName) page should I use?", reason: .ambiguousContext)
        } else {
            page = targetName
        }
        let fields = context.activeFields[page] ?? []
        let matchingFields = fields.filter { $0.localizedCaseInsensitiveContains(label) || $0.localizedCaseInsensitiveContains(targetName) }
        let field: String
        if matchingFields.count == 1 {
            field = matchingFields[0]
        } else if fields.count == 1 {
            field = fields[0]
        } else if matchingFields.count > 1 {
            return .ask(question: "Which field on \(page) should receive \(label)?", reason: .ambiguousContext)
        } else {
            field = label
        }
        return .resolved(Self(sourceLabel: label, filename: file, field: field, page: page, browser: browser, button: button))
    }

    /// Exactly one labeled line; ambiguous, empty, sensitive or multiline values never get transferred.
    func value(in text: String) -> String? {
        let matches = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            guard let colon = line.firstIndex(of: ":"),
                  line[..<colon].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(sourceLabel) == .orderedSame else { return nil }
            return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard matches.count == 1, let value = matches.first, !value.isEmpty, value.count <= 120,
              !KumoroGate.looksLikeSecret(value) else { return nil }
        return value
    }

    /// The web area containing a target, including frame identity, as reported by Accessibility.
    @MainActor static func pageIdentity(_ handle: AXHandle) -> String? {
        var element = handle.element
        for _ in 0..<24 {
            if ScreenControls.str(element, kAXRoleAttribute) == "AXWebArea" {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value) == .success else { return nil }
                let url = (value as? URL)?.absoluteString ?? value as? String
                guard let url, !url.isEmpty else { return nil }
                return url
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID(), !CFEqual(parent, element) else { return nil }
            element = parent as! AXUIElement
        }
        return nil
    }

    /// Bind only the current tab in the named browser, where the visible page title starts with the requested name.
    func matches(_ title: String) -> Bool {
        let actual = title.lowercased(), expected = page.lowercased()
        return actual == expected || actual.hasPrefix(expected + " ") || actual.hasPrefix(expected + " –") || actual.hasPrefix(expected + " -")
    }
}
