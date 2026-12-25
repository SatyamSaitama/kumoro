import AppKit

/// An explicit append-and-save request in an already open plain-text document.
struct KumoroNoteCommand: Equatable {
    let filename: String?
    let line: String

    static func parse(_ raw: String) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [#"(?i)^in the TextEdit document ([\p{L}\p{N} ._-]+\.txt), add a new last line that says (.+), then save it[.!]?$"#,
                        #"(?i)^append (.+) and save[.!]?$"#]
        for (index, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: index == 0 ? 2 : 1), in: text) else { continue }
            let value = String(text[range])
            guard !value.isEmpty, value.count <= 240, !value.contains(where: \.isNewline), !KumoroGate.looksLikeSecret(value),
                  !["then", "and save", "and send"].contains(where: { KumoroGate.mentions(value, $0) }) else { return nil }
            let filename = index == 0 ? Range(match.range(at: 1), in: text).map { String(text[$0]) } : nil
            return Self(filename: filename, line: value)
        }
        return nil
    }

    func insertion(after value: String) -> String {
        (value.isEmpty || value.last?.isNewline == true ? "" : "\n") + line + "\n"
    }

    @MainActor static func document(pid: pid_t) -> URL? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID(),
              let value = ScreenControls.str(ref as! AXUIElement, kAXDocumentAttribute), let url = URL(string: value),
              url.isFileURL, url.pathExtension.lowercased() == "txt" else { return nil }
        return url.standardizedFileURL
    }
}
