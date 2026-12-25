import ApplicationServices
import Foundation

/// Choosing an option of a dropdown. In a browser the menu closes first and the page takes the choice about 0.4 s
/// later; any click in between can cancel it. The menu closing looks like success, so a form was once submitted with
/// the old value. The dropdown's own value is the only proof: wait for it, and stop when it doesn't come.
struct KumoroChoice {
    let option: String
    let before: String
    /// The page's own option, stacked unseen on the dropdown, rather than a row of the open menu. Pressing it when
    /// it's already chosen clears the dropdown, and pressing it never closes the menu.
    let hidden: Bool
    let value: () -> String?
    let isOpen: () -> Bool
    let close: () -> Void

    /// Nothing to press: the page's own option would be cleared, not chosen.
    var alreadyChosen: Bool { hidden && Self.shows(option, before) }

    /// Listed names are cut at 60 characters, and pages differ in spacing.
    static func shows(_ option: String, _ value: String?) -> Bool {
        func tidy(_ s: String) -> String {
            s.lowercased().components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        }
        guard let value else { return false }
        let o = tidy(option), v = tidy(value)
        guard !o.isEmpty else { return false }
        return o == v || option.count >= 60 && v.hasPrefix(o)
    }

    /// True once the dropdown shows the option and keeps showing it.
    @MainActor func settle(limit: TimeInterval = 1.2) async -> Bool {
        let clock = { ProcessInfo.processInfo.systemUptime }
        let start = clock(), same = Self.shows(option, before)
        var since: TimeInterval?, looks = 0
        repeat {
            if Task.isCancelled { return false }
            looks += 1
            if Self.shows(option, value()) {
                let first = since ?? clock()
                since = first
                // Choosing what was already chosen changes nothing to wait for, except the menu closing.
                if clock() - first >= 0.04, !same || hidden || !isOpen() || clock() - start > 0.5 {
                    await shut()
                    return true
                }
            } else { since = nil }
            try? await Task.sleep(for: .milliseconds(15))
        } while clock() - start < limit || looks < 20   // a busy Mac can use up the time without a single look
        return false
    }

    /// After using a hidden option the menu is still open over the page, and would swallow the next click.
    @MainActor func shut() async {
        guard hidden, isOpen() else { return }
        close()
        for _ in 0..<20 where isOpen() {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    var proof: String { " · confirmed: the dropdown shows “\(option)”" }

    var failure: String {
        // The page may have reloaded, or the menu item did something without staying selected: don't claim it failed.
        guard let raw = value(), !raw.isEmpty else {
            return "“\(option)” was pressed, but the dropdown shows no value to confirm it. It may have worked. "
                + "Nothing after it was done. Look at the screen before repeating it."
        }
        let now = AXControlState.displayValue(raw).map { "“\($0)”" } ?? "something else"
        return "“\(option)” was pressed, but the dropdown shows \(now), so the choice was not confirmed. Nothing after it was done. "
            + "Check the screen before choosing it again."
    }

    /// The dropdown `item` belongs to, nil when there isn't exactly one whose value can be read.
    @MainActor static func find(_ item: AXHandle, listed: [AXHandle]) -> KumoroChoice? {
        guard item.role == "AXMenuItem", let option = item.listedLabel, !option.isEmpty else { return nil }
        let owner: AXUIElement
        var hidden = false
        if let above = dropdown(above: item.element) {
            owner = above
            hidden = item.web
        } else {
            // A browser draws the open menu apart from its dropdown. Only the open one reports several options.
            let open = listed.filter { h in
                guard h.role == "AXPopUpButton", h.pid == item.pid else { return false }
                let names = options(h.element)
                return names.count > 1 && names.contains { shows(option, $0) }
            }
            guard open.count == 1, let only = open.first else { return nil }
            owner = only.element
        }
        AXUIElementSetMessagingTimeout(owner, 0.25)
        guard ScreenControls.str(owner, kAXSubroleAttribute) != "AXSecureTextField" else { return nil }
        // Blank is a real starting value ("" in a form). A button that merely opens a menu never shows one, and `failure`
        // then says the result is unknown rather than wrong.
        let before = ScreenControls.rawValue(owner) ?? ""
        return KumoroChoice(option: option, before: before, hidden: hidden,
                             value: { ScreenControls.rawValue(owner) },
                             isOpen: { options(owner, atMost: 2).count > 1 },
                             close: { AXUIElementPerformAction(owner, kAXPressAction as CFString) })
    }

    /// Which of a dropdown's options the user means: the exact name, or the only one that starts with or contains it.
    static func pick(_ wanted: String, from names: [String]) -> Int? {
        let exact = names.indices.filter { shows(names[$0], wanted) || shows(wanted, names[$0]) }
        if exact.count == 1 { return exact[0] }
        if exact.count > 1 { return nil }   // two options read the same: don't guess
        let w = wanted.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard w.count >= 2 else { return nil }
        for fits in [{ (n: String) in n.hasPrefix(w) }, { (n: String) in n.contains(w) }] {
            let found = names.indices.filter { fits(names[$0].lowercased()) }
            if found.count == 1 { return found[0] }
            if found.count > 1 { return nil }
        }
        return nil
    }

    /// Opens a dropdown, picks `wanted` and waits until the dropdown shows it: one step instead of a call to open it
    /// and another to read the menu. Says what the options are when none fits.
    @MainActor static func choose(_ wanted: String, in h: AXHandle, didDispatch: (() -> Void)?) async -> KumoroAccess.Outcome {
        guard h.role == "AXPopUpButton" else { return .skipped("not a dropdown") }
        AXUIElementSetMessagingTimeout(h.element, 0.25)
        let before = ScreenControls.rawValue(h.element) ?? ""
        if shows(wanted, before) { return .done(" · confirmed: the dropdown already shows “\(before)”") }
        let toggle = { _ = AXUIElementPerformAction(h.element, kAXPressAction as CFString) }
        if items(h.element, atMost: 2).count < 2 {
            switch await KumoroAccess.press(h, expect: nil, didDispatch: didDispatch) {
            case .done: break
            case .skipped(let why), .stopped(let why): return .stopped(why)
            }
        } else if let why = KumoroAccess.check(h) { return .stopped(why) }   // the menu is already open
        var options: [(name: String, element: AXUIElement)] = []
        /// Never leaves a menu open over the page: it would swallow the next click.
        func leave(_ why: String) -> KumoroAccess.Outcome {
            if items(h.element, atMost: 2).count > 1 { toggle() }
            return .stopped(why)
        }
        for _ in 0..<40 {
            guard !Task.isCancelled else { return leave("cancelled") }
            options = items(h.element)
            if options.count > 1 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard options.count > 1 else {
            return .stopped("the dropdown opened but its options can’t be read here. Look again and click the option.")
        }
        guard let i = pick(wanted, from: options.map(\.name)) else {
            if items(h.element, atMost: 2).count > 1 { toggle() }
            let names = options.prefix(40).map { "“\($0.name)”" }.joined(separator: ", ")
            return .stopped("the dropdown has no single option like “\(wanted)”. Its options: \(names)\(options.count > 40 ? ", …" : "").")
        }
        // The check before this step saw only the words asked for. A shorter name must not slip a riskier option past it.
        if let risky = KumoroGate.consequentialWord(in: options[i].name), KumoroGate.consequentialWord(in: wanted) == nil {
            return leave("that matches “\(options[i].name)”, which looks like a \(risky) step. Ask for it by its full name if it's really wanted.")
        }
        let choice = KumoroChoice(option: options[i].name, before: before, hidden: h.web, value: { ScreenControls.rawValue(h.element) },
                                   isOpen: { items(h.element, atMost: 2).count > 1 }, close: toggle)
        if choice.alreadyChosen { await choice.shut(); return .done(choice.proof) }
        guard !Task.isCancelled, ScreenPrivacy.permitted(options[i].element) else { return leave("cancelled") }
        AXUIElementSetMessagingTimeout(options[i].element, 0.25)
        let err = AXUIElementPerformAction(options[i].element, kAXPressAction as CFString)
        didDispatch?()
        // A timeout can mean the press landed and the app is busy: the dropdown's value decides.
        guard err == .success || err == .cannotComplete else {
            await choice.shut()
            return .stopped("the option could not be pressed (\(err.rawValue)). Look again.")
        }
        guard await choice.settle() else {
            await choice.shut()
            return .stopped(choice.failure)
        }
        return .done(choice.proof)
    }

    private static func dropdown(above el: AXUIElement) -> AXUIElement? {
        var at = el
        for _ in 0..<4 {
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(at, kAXParentAttribute as CFString, &parent) == .success, let parent,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            at = parent as! AXUIElement
            if ScreenControls.str(at, kAXRoleAttribute) == "AXPopUpButton" { return at }
        }
        return nil
    }

    private static func options(_ dropdown: AXUIElement, atMost limit: Int = 400) -> [String] { items(dropdown, atMost: limit).map(\.name) }

    /// The options a dropdown reports right now: all of them while its menu is open.
    private static func items(_ dropdown: AXUIElement, atMost limit: Int = 400) -> [(name: String, element: AXUIElement)] {
        var names: [(name: String, element: AXUIElement)] = [], level = [dropdown]
        for _ in 0..<3 {
            var next: [AXUIElement] = []
            for el in level {
                var kids: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success,
                      let list = kids as? [AXUIElement] else { continue }
                for kid in list {
                    guard ScreenControls.str(kid, kAXRoleAttribute) == "AXMenuItem" else { next.append(kid); continue }
                    // Whole names: options can share their first 60 characters.
                    let name = [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { ScreenControls.str(kid, $0) }.first { !$0.isEmpty }
                    names.append((name ?? "", kid))
                    if names.count >= limit { return names }
                }
            }
            level = next
        }
        return names
    }
}
