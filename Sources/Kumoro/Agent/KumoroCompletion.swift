import AppKit
import ApplicationServices

/// A literal observation only. The model cannot supply a file path, predicate, or executable check.
struct KumoroCompletion: Equatable {
    enum Kind: String { case title, text, saved }
    let kind: Kind
    let value: String

    static func parse(_ raw: String) throws -> Self? {
        let parts = raw.split(separator: " ", maxSplits: 1)
        guard let first = parts.first, let kind = Kind(rawValue: String(first)), parts.count == 2 else { return nil }
        let value = String(parts[1]).trimmingCharacters(in: .whitespaces)
        guard (1...160).contains(value.count), !value.contains(where: { $0.isNewline }),
              !KumoroGate.looksLikeSecret(value) else { throw KumoroParseError.badField("expected result") }
        return Self(kind: kind, value: value)
    }

    private static func normalized(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private func visible(in look: KumoroLook) -> Bool {
        let needle = Self.normalized(value)
        if kind == .title { return Self.normalized(look.window).contains(needle) }
        return look.elements.contains { e in
            guard !e.role.lowercased().contains("secure") else { return false }
            let label = KumoroScreenUpdate.key(e.text)
            if look.app == "Calculator" {
                let result = label.split(separator: "=").last.map(String.init) ?? label
                return Self.normalized(result).replacingOccurrences(of: ",", with: "") == needle.replacingOccurrences(of: ",", with: "")
            }
            // Don't mistake a similarly named item or an unsubmitted input for confirmation.
            return Self.normalized(label) == needle
        }
    }

    func satisfied(before: KumoroLook, after: KumoroLook) -> Bool {
        guard kind != .saved, !before.app.isEmpty, before.app == after.app,
              before.anchor?.pid == after.anchor?.pid else { return false }
        if let id = before.anchor?.window, after.anchor?.window != id { return false }
        return !visible(in: before) && visible(in: after)
    }

    /// Only the front TextEdit document named by the user, after a Save command. No arbitrary file reads.
    @MainActor func saved(goal: String, steps: [KumoroStep], look: KumoroLook) -> Bool {
        guard kind == .saved, look.app == "TextEdit", let anchor = look.anchor,
              anchor.window != nil, anchor.drift(to: .current(), strict: false) == nil,
              !ScreenPrivacy.paused, steps.last == .key("cmd+s"),
              Self.normalized(goal).contains(Self.normalized(value)),
              steps.contains(where: { if case .type(_, let text, _) = $0 { return Self.normalized(text).contains(Self.normalized(value)) }; return false })
        else { return false }
        let app = AXUIElementCreateApplication(anchor.pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success,
              let w, CFGetTypeID(w) == AXUIElementGetTypeID() else { return false }
        let window = w as! AXUIElement
        // Windows no longer report an edited flag; a file written in the last few seconds means the save landed.
        guard let doc = ScreenControls.str(window, kAXDocumentAttribute), let url = URL(string: doc), url.isFileURL,
              goal.localizedCaseInsensitiveContains(url.lastPathComponent),
              let written = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              Date().timeIntervalSince(written) < 15, let field = ScreenControls.focusedField() else { return false }
        return field.value.split(whereSeparator: { $0.isNewline }).contains { Self.normalized(String($0)) == Self.normalized(value) }
    }
}

extension KumoroLook {
    /// Resolve a label only against the new reading, never a previous app's numbered ids.
    func uniqueControl(_ name: String) -> Element? {
        let matches = elements.filter {
            !$0.role.isEmpty && !$0.role.lowercased().contains("secure") &&
            $0.handle?.state.enabled != false && KumoroScreenUpdate.key($0.text) == name.lowercased()
        }
        return matches.count == 1 ? matches[0] : nil
    }
}
