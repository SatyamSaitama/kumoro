import AppKit

/// Ranges are UTF-16, like AXSelectedTextRange. Never synthesize Return or paste.
struct KumoroEdit: Equatable {
    var range: NSRange
    var replacement: String?

    static func parse(_ speech: String, value: String, selection: NSRange, editing: Bool) -> Self? {
        guard Range(selection, in: value) != nil else { return nil }
        let t = speech.trimmingCharacters(in: .whitespacesAndNewlines)
        let phrase = KumoroGate.normalized(t)
        if editing {
            if phrase == "delete the last sentence" || phrase == "delete last sentence" {
                guard let r = value.range(of: #"[^.!?\n]+[.!?]*\s*$"#, options: .regularExpression) else { return nil }
                return Self(range: NSRange(r, in: value), replacement: "")
            }
            let select = phrase.hasPrefix("select ")
            guard select || phrase.hasPrefix("replace ") else { return nil }
            let body = String(t.dropFirst(select ? 7 : 8))
            let delimiter = body.range(of: " with ", options: .caseInsensitive)
            guard select || delimiter != nil else { return nil }
            let needle = select ? body : String(body[..<delimiter!.lowerBound])
            guard !needle.isEmpty, let range = value.range(of: needle, options: .caseInsensitive),
                  value[range.upperBound...].range(of: needle, options: .caseInsensitive) == nil else { return nil }
            return Self(range: NSRange(range, in: value), replacement: select ? nil : String(body[delimiter!.upperBound...]))
        }
        let punctuation = ["comma": ",", "period": ".", "full stop": ".", "question mark": "?",
                           "exclamation mark": "!", "new paragraph": "\n\n", "new line": "\n", "colon": ":"]
        var insertion = punctuation[phrase] ?? t
        if phrase.hasPrefix("spell ") { insertion = t.dropFirst(6).filter { !$0.isWhitespace } }
        guard !insertion.isEmpty else { return nil }
        if punctuation[phrase] == nil, let range = Range(selection, in: value),
           let previous = value[..<range.lowerBound].last, !previous.isWhitespace { insertion = " " + insertion }
        return Self(range: selection, replacement: insertion)
    }
}

@MainActor
struct KumoroField {
    let element: AXUIElement
    let window: CGWindowID
    let app: String
    let role: String
    let label: String
    let value: String
    let selection: NSRange
    var undo: KumoroEdit?

    static func current() -> Self? {
        guard AXIsProcessTrusted(), !ScreenPrivacy.paused, let a = KumoroAnchor.current(), let window = a.window,
              !KumoroGate.terminals.contains(a.app.lowercased()) else { return nil }
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(a.pid), kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref else { return nil }
        let el = ref as! AXUIElement
        let role = ScreenControls.str(el, kAXRoleAttribute) ?? ""
        guard ["AXTextField","AXTextArea","AXSearchField"].contains(role),
              ScreenControls.str(el, kAXSubroleAttribute) != "AXSecureTextField" else { return nil }
        let label = ScreenControls.label(el, role: role) + " " + (ScreenControls.str(el, kAXIdentifierAttribute) ?? "")
        guard !KumoroGate.secretWords.contains(where: label.lowercased().contains),
              let value = ScreenControls.rawValue(el), !KumoroGate.looksLikeSecret(value),
              value.utf16.count <= 100_000 else { return nil }
        var rangeRef: CFTypeRef?
        var r = CFRange()
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID(),
              AXValueGetValue(rangeRef as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0,
              r.location <= value.utf16.count, r.length <= value.utf16.count - r.location else { return nil }
        return Self(element: el, window: window, app: a.app, role: role, label: label,
                    value: value, selection: NSRange(location: r.location, length: r.length))
    }

    func sameDocument(as other: Self) -> Bool {
        window == other.window && CFEqual(element, other.element) && value == other.value
    }

    func unchanged() -> Bool {
        guard let now = Self.current() else { return false }
        return now.window == window && CFEqual(now.element, element) && now.value == value && now.selection == selection
    }

    func apply(_ edit: KumoroEdit) -> Self? {
        guard unchanged(), let range = Range(edit.range, in: value) else { return nil }
        var r = CFRange(location: edit.range.location, length: edit.range.length)
        guard let ax = AXValueCreate(.cfRange, &r),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, ax) == .success,
              let selected = Self.current(), CFEqual(selected.element, element), selected.window == window,
              selected.value == value, selected.selection == edit.range else { return nil }
        guard let replacement = edit.replacement else { return selected }
        guard AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, replacement as CFString) == .success,
              var after = Self.current(), CFEqual(after.element, element), after.window == window,
              after.value == value.replacingCharacters(in: range, with: replacement) else { return nil }
        after.undo = KumoroEdit(range: NSRange(location: edit.range.location, length: replacement.utf16.count),
                                 replacement: String(value[range]))
        return after
    }
}
