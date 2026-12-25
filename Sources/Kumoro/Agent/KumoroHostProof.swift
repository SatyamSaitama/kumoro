import Foundation

/// Lets Kumoro finish without asking the model to look again, when the last steps only set plain controls and the
/// Mac can read the result itself. The model never supplies any of this: the expected state comes from the steps it
/// sent and the controls it saw. Anything it couldn't have foreseen (a new message, a dialog, another control
/// changing) means there is something new to look at, so the ordinary check runs instead.
struct KumoroHostProof {
    enum Want: Equatable { case checked(Bool), value(String) }
    struct Item: Equatable {
        let handle: AXHandle
        let label: String
        let want: Want
    }

    let items: [Item]
    let before: KumoroLook

    /// Asking for information needs a reading, not a control state.
    private static let asks = #"\?|\b(tell me|what|which|how (?:many|much|long)|who|when|why|whether|check (?:if|that|for)|read|summari[sz]e|compare|find out|explain|show me|count|report|say)\b"#
    /// Reminders not to do more, in the few plain forms people use. "Don't forget to save" is not one of them.
    private static let reminders = [
        #"\bleave (?:everything|anything|all|the rest)(?: else)?(?: (?:exactly )?as (?:it is|is|it was)| alone| unchanged)?"#,
        #"\b(?:and )?(?:don.?t|do not|without) (?:submit(?:ting)?|sav(?:e|ing)|send(?:ing)?)(?: it| the form| anything)?(?: yet)?\b"#,
        #"\b(?:and )?(?:don.?t|do not) (?:change|touch) anything else\b"#,
    ]
    /// Everything the user said must be accounted for: a control's name, the words to type, the window or app, or one of
    /// these. Any other word may be work that is still to do, so the model looks again.
    private static let filler: Set<String> = [
        "turn", "switch", "set", "put", "fill", "type", "write", "replace", "change", "check", "tick", "uncheck", "untick", "enable",
        "enabled", "disable", "disabled", "select", "choose", "pick", "mark", "unmark", "deselect", "unselect", "clear", "activate",
        "deactivate", "on", "off", "to", "the", "a", "an", "in", "into", "with", "and", "please", "of", "for", "as", "my", "this",
        "that", "field", "box", "checkbox", "option", "button", "switches", "toggle", "value", "page", "form", "window", "can", "could",
        "you", "i", "would", "like", "want", "be", "it", "is", "just", "only",
    ]
    private static let turnsOn = #"\b(?:turn|switch|set|toggle)\b.*\bon\b|\b(?:enabled?|activated?|check|tick|select|choose|pick|mark)\b"#
    private static let turnsOff = #"\b(?:turn|switch|set|toggle)\b.*\boff\b|\b(?:disabled?|deactivated?|uncheck|untick|clear|deselect|unselect|unmark)\b"#

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    private static func fold(_ s: String) -> String { words(s).joined(separator: " ") }

    /// Where `phrase` stands in `goal`, as a range of whole words.
    private static func place(_ phrase: [String], in goal: [String], from: Int = 0) -> Range<Int>? {
        guard !phrase.isEmpty, goal.count >= phrase.count, from <= goal.count - phrase.count else { return nil }
        for i in from...(goal.count - phrase.count) where Array(goal[i..<(i + phrase.count)]) == phrase { return i..<(i + phrase.count) }
        return nil
    }

    private static let settable: Set<String> = ["AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton"]

    init?(goal: String, steps: [KumoroStep], before: KumoroLook) {
        guard !steps.isEmpty, !Self.matches(goal, Self.asks) else { return nil }
        var asked = goal
        for r in Self.reminders { asked = asked.replacingOccurrences(of: r, with: " ", options: [.regularExpression, .caseInsensitive]) }
        let goalWords = Self.words(asked)
        /// "turn on dark mode", "turn off email notifications": each control's direction comes from its own part.
        let parts = asked.replacingOccurrences(of: #"\band\b|[,.;\n]"#, with: "\u{1}", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\u{1}").map(String.init)
        var items: [Item] = []
        var used = Set<Int>()       // words of the request that are accounted for
        var fieldEnds = 0           // with several fields, each name is followed by its own value
        let fields = steps.filter { if case .type = $0 { true } else { false } }.count
        for step in steps {
            let target: KumoroTarget?, text: String?, replace: Bool
            switch step {
            case .click(let t, "left", 1): (target, text, replace) = (t, nil, false)
            case .type(let t, let s, let r): (target, text, replace) = (t, s, r)
            default: return nil
            }
            guard case .element(let id)? = target, let e = before.element(id), let h = e.handle,
                  !items.contains(where: { $0.handle == h }) else { return nil }
            let label = KumoroScreenUpdate.key(e.text), name = Self.words(label)
            guard let named = Self.place(name, in: goalWords, from: text == nil ? 0 : fieldEnds) else { return nil }
            used.formUnion(named)
            if let text {
                // The words must be the user's own, going into the field they named, whose content could be read before.
                let typed = Self.words(text)
                guard ["AXTextField", "AXPopUpButton"].contains(h.role), let old = h.state.value, old != text,
                      replace || old.isEmpty || h.role == "AXPopUpButton",
                      !text.isEmpty, AXControlState.displayValue(text) == text,
                      let said = Self.place(typed, in: goalWords, from: fields > 1 ? named.upperBound : 0),
                      !said.overlaps(named) else { return nil }
                used.formUnion(said)
                fieldEnds = fields > 1 ? said.upperBound : 0
                items.append(Item(handle: h, label: label, want: .value(text)))
            } else {
                guard let now = h.state.checked, ["AXCheckBox", "AXRadioButton"].contains(h.role) else { return nil }
                let own = parts.filter { Self.place(name, in: Self.words($0)) != nil }
                guard own.count == 1, let part = own.first else { return nil }
                let on = Self.matches(part, Self.turnsOn), off = Self.matches(part, Self.turnsOff)
                // It must be clear which way, and this click must have gone that way.
                guard on != off, on != now, on || h.role == "AXCheckBox" else { return nil }
                items.append(Item(handle: h, label: label, want: .checked(on)))
            }
        }
        // The app and window may be named to say where; the rest of the request must be plain words like "turn" and "the".
        let place = Set(Self.words(before.app) + Self.words(before.window)).subtracting(["save", "submit", "send", "apply", "all", "every", "both"])
        guard goalWords.indices.allSatisfy({ used.contains($0) || Self.filler.contains(goalWords[$0]) || place.contains(goalWords[$0]) })
        else { return nil }
        // A control the request names but these steps left alone may be a forgotten part of it.
        for e in before.elements {
            guard let h = e.handle, Self.settable.contains(h.role), !items.contains(where: { $0.handle == h }) else { continue }
            let label = KumoroScreenUpdate.key(e.text)
            if label.count >= 3, Self.place(Self.words(label), in: goalWords) != nil { return nil }
        }
        self.items = items
        self.before = before
    }

    /// True only when every control reads as intended and nothing else on screen changed.
    func satisfied(by after: KumoroLook) -> Bool {
        guard !before.app.isEmpty, before.app == after.app, before.window == after.window, before.url == after.url,
              before.anchor?.pid == after.anchor?.pid, before.anchor?.window == after.anchor?.window else { return false }
        for item in items {
            let found = after.elements.filter { $0.handle == item.handle }
            guard found.count == 1, let h = found[0].handle, h.state.enabled != false,
                  KumoroScreenUpdate.key(found[0].text) == item.label else { return false }
            switch item.want {
            case .checked(let c): if h.state.checked != c { return false }
            case .value(let v): if h.state.value != v { return false }
            }
        }
        return controls(before) == controls(after) && newText(after).isEmpty
    }

    /// Every other control and its state. Choosing a radio button clears its neighbours, so those are read without it.
    private func controls(_ look: KumoroLook) -> [String] {
        let radio = items.contains { $0.handle.role == "AXRadioButton" }
        return look.elements.compactMap { e in
            guard !e.role.isEmpty, !items.contains(where: { $0.handle == e.handle }) else { return nil }
            let s = e.handle?.state
            let checked = radio && e.handle?.role == "AXRadioButton" ? nil : s?.checked
            return [e.role, KumoroScreenUpdate.key(e.text), checked.map(String.init) ?? "", s?.value ?? "",
                    s?.enabled == false ? "disabled" : ""].joined(separator: "|")
        }.sorted()
    }

    /// Recognized text that wasn't there before, apart from what was just typed and the same words misread.
    private func newText(_ after: KumoroLook) -> [String] {
        let old = before.elements.filter(\.role.isEmpty).map(\.text) + before.elements.filter { !$0.role.isEmpty }.map { KumoroScreenUpdate.key($0.text) }
        let typed = items.compactMap { if case .value(let v) = $0.want { Self.fold(v) } else { nil } }
        return after.elements.filter(\.role.isEmpty).map(\.text).filter { t in
            !KumoroNoise.junk(t) && !typed.contains(Self.fold(t)) && !old.contains { KumoroNoise.same($0, t) }
        }
    }
}
