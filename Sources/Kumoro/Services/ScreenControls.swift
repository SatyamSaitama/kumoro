import AppKit
import ApplicationServices

/// A clickable or typeable control in the front window, read from the Accessibility tree. Unlike OCR text this
/// includes icon-only controls (GitHub's “+”, a toolbar gear) and gives each control's real, clickable frame.
struct ScreenControl {
    var role: String      // "button", "link", "text field", …
    var label: String
    var rect: CGRect      // normalized to the screen, top-left origin
    /// The live Accessibility element it was read from, so it can be pressed or focused without the pointer.
    var handle: AXHandle? = nil
}

/// A control's Accessibility element as it was when listed: its raw role, global frame (top-left origin), whether
/// it sits inside a web page, and the app's pid. Equal when it's the same element.
struct AXHandle: Equatable, @unchecked Sendable {
    let element: AXUIElement
    let pid: pid_t
    let role: String
    let frame: CGRect
    let web: Bool
    var state = AXControlState()
    var listedLabel: String? = nil

    static func == (a: Self, b: Self) -> Bool { CFEqual(a.element, b.element) }
}

/// A snapshot, kept separate from the control's name so that matching and approvals use the original label.
struct AXControlState: Equatable, Sendable {
    var checked: Bool?
    var focused: Bool?
    var enabled: Bool?
    var selected: Bool?
    var value: String?
    /// For a focused multi-line text box: its shape, not its contents (line count, caret, last line).
    var outline: String?

    var summary: String {
        var parts: [String] = []
        if let checked { parts.append(checked ? "checked" : "unchecked") }
        if selected == true { parts.append("selected") }
        if focused == true { parts.append("focused") }
        if enabled == false { parts.append("disabled") }
        if let value { parts.append("value=“\(value)”") }
        if let outline { parts.append(outline) }
        return parts.joined(separator: ", ")
    }

    /// "3 lines, caret at end of line 3, last line “Milk 100”". Enough to place the caret and check an edit
    /// without sending the document. A long or secret-looking last line is described by length only.
    static func outline(text: String, caret: Int?, selected: Int = 0) -> String {
        let lines = text.components(separatedBy: "\n")
        var parts = ["\(lines.count) line\(lines.count == 1 ? "" : "s")"]
        if let caret, caret >= 0, caret <= (text as NSString).length {
            let before = (text as NSString).substring(to: caret)
            let line = before.components(separatedBy: "\n").count
            let atEnd = caret == (text as NSString).length
            let lineEnd = (lines[line - 1] as NSString).length == (before.components(separatedBy: "\n").last.map { ($0 as NSString).length } ?? 0)
            parts.append(atEnd ? "caret at end of text (line \(line))" : lineEnd ? "caret at end of line \(line)" : "caret in line \(line)")
        }
        if let caret, selected > 0, caret + selected <= (text as NSString).length {
            let chosen = (text as NSString).substring(with: NSRange(location: caret, length: selected))
            parts.append(chosen.count <= 60 && !chosen.contains(where: \.isNewline) && !KumoroGate.looksLikeSecret(chosen)
                         ? "selected “\(chosen)”" : "\(selected) characters selected")
        }
        let last = lines.last?.trimmingCharacters(in: .whitespaces) ?? ""
        if last.isEmpty { parts.append("last line empty") }
        else if last.count <= 60, !KumoroGate.looksLikeSecret(last) { parts.append("last line “\(last)”") }
        else { parts.append("last line \(last.count) characters") }
        return parts.joined(separator: ", ")
    }

    static func mayReadValue(role: String, subrole: String?, label: String) -> Bool {
        guard ["AXTextField", "AXSearchField", "AXComboBox", "AXPopUpButton"].contains(role),
              subrole != "AXSecureTextField" else { return false }
        let name = label.lowercased()
        return !KumoroGate.secretWords.contains(where: name.contains)
    }

    /// Keep only short, visible single-line values. Do not truncate a credential into something innocuous.
    static func displayValue(_ raw: String?) -> String? {
        guard let raw, raw.count <= 60, !raw.contains(where: \.isNewline),
              !KumoroGate.looksLikeSecret(raw) else { return nil }
        return raw
    }
}

enum ScreenControls {
    static let roles: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXTextField": "text field", "AXTextArea": "text box", "AXSearchField": "search field",
        "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXPopUpButton": "dropdown", "AXMenuButton": "menu button",
        "AXComboBox": "combo box", "AXTab": "tab", "AXMenuItem": "menu item", "AXDisclosureTriangle": "disclosure",
        "AXSecureTextField": "secure text field",
    ]

    @MainActor static func readWithText(_ image: CGImage, on screen: NSScreen) async -> [ScreenElement] {
        async let text = ScreenGuide.elements(from: image)
        let controls = await read(on: screen)
        return await merge(text, controls)
    }

    nonisolated static let chromiumBundles: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta",
        "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]

    nonisolated static func isChromiumBundle(_ id: String?) -> Bool {
        guard let id else { return false }
        return chromiumBundles.contains(id)
    }

    /// Requests the web accessibility tree on Electron (`AXManualAccessibility`) and Chromium browsers (`AXEnhancedUserInterface`).
    nonisolated static func enableWebAccessibility(_ axApp: AXUIElement, pid: pid_t) {
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        if isChromiumBundle(bundle) {
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    /// Controls of the front app's focused window that are visible on `screen`. Empty without Accessibility permission.
    /// Chromium browsers and Electron apps only build their web tree once asked to, so the first look may come back thin.
    @MainActor static func read(on screen: NSScreen, budget: TimeInterval = 0.6) async -> [ScreenControl] {
        guard !ScreenPrivacy.paused, AXIsProcessTrusted(), let app = ScreenContextService.shared.lastExternalApp else { return [] }
        let pid = app.processIdentifier
        let frame = screen.frame
        let primaryHeight = NSScreen.screens.first?.frame.height ?? frame.height
        return await Task.detached(priority: .userInitiated) {
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.4)
            enableWebAccessibility(axApp, pid: pid)
            var winRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
                  let win = winRef else { return [] }
            // AX frames are global with a top-left origin on the primary display.
            let screenTop = CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
            let winFrame = axFrame(win as! AXUIElement)
            let visible = winFrame.isEmpty ? screenTop : winFrame.intersection(screenTop)
            guard !visible.isNull, !visible.isEmpty else { return [] }
            let deadline = Date().addingTimeInterval(budget)
            var out: [ScreenControl] = []
            var hidden: [ScreenControl] = []   // a web dropdown's own options
            var queue: [(el: AXUIElement, web: Bool, option: Bool)] = [(win as! AXUIElement, false, false)]
            var head = 0
            var scrollAreas = 0
            var exact: [ScreenControl] = []
            func noteExact(_ value: String, _ el: AXUIElement, _ role: String) {
                let f = axFrame(el), r = f.intersection(visible)
                guard !r.isNull, r.width >= 4, r.height >= 4 else { return }
                exact.append(ScreenControl(role: exactRole, label: value,
                                           rect: CGRect(x: (r.minX - screenTop.minX) / screenTop.width, y: (r.minY - screenTop.minY) / screenTop.height,
                                                        width: r.width / screenTop.width, height: r.height / screenTop.height),
                                           handle: AXHandle(element: el, pid: pid, role: role, frame: f, web: false)))
            }
            while head < queue.count, out.count < 160, head < 5_000, Date() < deadline {
                let (el, web, option) = queue[head]; head += 1
                let role = str(el, kAXRoleAttribute) ?? ""
                // Scrollable panes, with how far down they are, so it knows what can scroll and which way (MacOS-Use).
                if role == "AXScrollArea", scrollAreas < 6, let pos = ScrollAreas.position(el), pos.isFinite {
                    let f = axFrame(el).intersection(visible)
                    if !f.isNull, f.width >= 60, f.height >= 60 {
                        scrollAreas += 1
                        let name = str(el, kAXDescriptionAttribute) ?? str(el, kAXTitleAttribute) ?? ""
                        let whereNow = pos <= 0.001 ? "at the top" : pos >= 0.999 ? "at the bottom" : "\(Int(pos * 100))% down"
                        out.append(ScreenControl(role: "scroll area", label: (name.isEmpty ? "" : name + " — ") + whereNow,
                                                 rect: CGRect(x: (f.minX - screenTop.minX) / screenTop.width, y: (f.minY - screenTop.minY) / screenTop.height,
                                                              width: f.width / screenTop.width, height: f.height / screenTop.height)))
                    }
                }
                if let name = roles[role] {
                    let f = axFrame(el)
                    if f.width >= 4, f.height >= 4, visible.intersects(f), f.width < screenTop.width * 0.9 {
                        let (label, state, secure) = snapshot(el, role: role)
                        if !label.isEmpty || role != "AXLink" {
                            let r = f.intersection(visible)
                            let control = ScreenControl(role: secure ? "secure text field" : name, label: label,
                                                     rect: CGRect(x: (r.minX - screenTop.minX) / screenTop.width, y: (r.minY - screenTop.minY) / screenTop.height,
                                                                  width: r.width / screenTop.width, height: r.height / screenTop.height),
                                                     handle: AXHandle(element: el, pid: pid, role: secure ? "AXSecureTextField" : role,
                                                                      frame: f, web: web, state: state, listedLabel: label))
                            if option, role == "AXMenuItem" { if hidden.count < 160 { hidden.append(control) } }
                            else { out.append(control) }
                            if role == "AXTextArea", !secure, !KumoroGate.secretWords.contains(where: label.lowercased().contains),
                               let count = number(el, kAXNumberOfCharactersAttribute), count > 0, count <= 20_000,
                               let value = visibleText(el, length: count), !KumoroGate.looksLikeSecret(value) { noteExact(value, el, role) }
                        }
                    }
                    if role != "AXMenuButton" && role != "AXPopUpButton" && role != "AXComboBox" { continue }   // a control's insides are noise
                }
                // The app's own words where numbers are shown: exact, unlike the recognised ones.
                if role == "AXStaticText", exact.count < 120 {
                    if let value = str(el, kAXValueAttribute), value.contains(where: \.isNumber), value.count <= 2_000 { noteExact(value, el, role) }
                    continue
                }
                var kids: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success, let arr = kids as? [AXUIElement] {
                    let inWeb = web || role == "AXWebArea"
                    let options = option || web && role == "AXPopUpButton"
                    let tagged = arr.prefix(300).map { ($0, inWeb, options) }
                    if role == "AXWebArea" {
                        queue.insert(contentsOf: tagged, at: head)
                    } else {
                        queue += tagged
                    }
                }
            }
            return out + listable(hidden, beside: out) + exact
        }.value
    }

    /// Chrome reports an open web dropdown's options twice: the rows you see, and hidden options stacked on the
    /// dropdown itself. Closed, it still reports the chosen one there, and pressing that one clears the dropdown.
    /// So a hidden option is listed only when it's not the chosen one and has no row of its own (a long list).
    nonisolated static func listable(_ hidden: [ScreenControl], beside shown: [ScreenControl]) -> [ScreenControl] {
        let rows = Set(shown.filter { $0.role == "menu item" }.map(\.label))
        return hidden.filter { !rows.contains($0.label) && $0.handle?.state.selected != true }
    }

    /// Fetch the frequently used attributes in one AX round trip. Secure controls never request AXValue.
    private static func snapshot(_ el: AXUIElement, role: String) -> (String, AXControlState, Bool) {
        let attrs = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute,
                     kAXSubroleAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute] as CFArray
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, attrs, [], &raw) == .success,
              let list = raw as? [Any], list.count == 8 else {
            let secure = role == "AXSecureTextField" || str(el, kAXSubroleAttribute) == "AXSecureTextField"
            return (label(el, role: secure ? "AXSecureTextField" : role), AXControlState(), secure)
        }
        let subrole = list[4] as? String
        let secure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        var name = list.prefix(4).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        if name.isEmpty { name = linkedLabel(el) }
        var state = AXControlState(focused: list[6] as? Bool, enabled: list[5] as? Bool, selected: list[7] as? Bool)
        if !secure {
            if role == "AXCheckBox" || role == "AXRadioButton" {
                var v: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v) == .success,
                   let number = v as? NSNumber, number.intValue == 0 || number.intValue == 1 {
                    state.checked = number.intValue == 1
                }
            } else if role == "AXTextArea", state.focused == true, !KumoroGate.secretWords.contains(where: name.lowercased().contains),
                      let count = number(el, kAXNumberOfCharactersAttribute), count <= 50_000, let text = str(el, kAXValueAttribute, trim: false) {
                let range = selection(el)
                state.outline = AXControlState.outline(text: text, caret: range?.location, selected: range?.length ?? 0)
            } else if AXControlState.mayReadValue(role: role, subrole: subrole, label: name) {
                state.value = AXControlState.displayValue(rawValue(el))
            } else if name.isEmpty, !["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role) {
                name = str(el, kAXValueAttribute) ?? ""
            }
        }
        return (String(name.prefix(60)), state, secure)
    }

    nonisolated static func str(_ el: AXUIElement, _ attr: String, trim: Bool = true) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        if let s = v as? String { return trim ? s.trimmingCharacters(in: .whitespacesAndNewlines) : s }
        return nil
    }

    nonisolated static func number(_ el: AXUIElement, _ attr: String) -> Int? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.intValue
    }

    /// The part of a text area that is scrolled into view: a line further down must not correct one on screen.
    nonisolated static func visibleText(_ el: AXUIElement, length: Int) -> String? {
        var v: CFTypeRef?, range = CFRange(), out: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXVisibleCharacterRangeAttribute as CFString, &v) == .success, let v, CFGetTypeID(v) == AXValueGetTypeID(),
           AXValueGetValue(v as! AXValue, .cfRange, &range), range.length > 0, range.length <= 20_000, let asked = AXValueCreate(.cfRange, &range),
           AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, asked, &out) == .success, let s = out as? String { return s }
        return length <= 1_500 ? str(el, kAXValueAttribute) : nil
    }

    /// The selected range (the caret when empty), in UTF-16 units.
    nonisolated static func selection(_ el: AXUIElement) -> CFRange? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    nonisolated static func axFrame(_ el: AXUIElement) -> CGRect {
        var p: CFTypeRef?, s: CFTypeRef?
        var pt = CGPoint.zero, sz = CGSize.zero
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success, let p { AXValueGetValue(p as! AXValue, .cgPoint, &pt) }
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success, let s { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
        return CGRect(origin: pt, size: sz)
    }

    /// The best human name for a control: its title, description, placeholder, help, or linked label element.
    nonisolated static func label(_ el: AXUIElement, role: String) -> String {
        var name = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, "AXHelp"]
            .compactMap { str(el, $0) }.first { !$0.isEmpty } ?? ""
        if name.isEmpty {
            name = linkedLabel(el)
        }
        if name.isEmpty, !["AXTextField", "AXTextArea", "AXSecureTextField", "AXSearchField", "AXComboBox", "AXPopUpButton"].contains(role) {
            name = str(el, kAXValueAttribute) ?? ""
        }
        return String(name.prefix(60))
    }

    nonisolated private static func linkedLabel(_ el: AXUIElement) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXTitleUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return "" }
        let target = ref as! AXUIElement
        if let direct = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
            .compactMap({ str(target, $0) }).first(where: { !$0.isEmpty }) {
            return direct
        }
        var kids: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXChildrenAttribute as CFString, &kids) == .success,
              let arr = kids as? [AXUIElement] else { return "" }
        let joined = arr.prefix(8).compactMap { child -> String? in
            guard str(child, kAXRoleAttribute) == "AXStaticText" else { return nil }
            return str(child, kAXValueAttribute) ?? str(child, kAXTitleAttribute)
        }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined
    }

    /// Merges controls into the OCR list: each control becomes an element tagged with its role, and OCR text that is
    /// just a control's own caption is dropped so the model points at the whole control, not a word inside it.
    /// Not a control: words an app reported itself, used to correct recognised text and never listed.
    nonisolated static let exactRole = "exact text"

    static func merge(_ read: [ScreenElement], _ all: [ScreenControl]) -> [ScreenElement] {
        guard !all.isEmpty else { return read }
        let exact = all.filter { $0.role == exactRole }, controls = all.filter { $0.role != exactRole }
        var indexed: [Int: KumoroExactText] = [:]   // each source once, however many lines are read from it
        let text = exact.isEmpty ? read : read.map { e in
            // The smallest text around it: a paragraph rather than the whole document.
            let around = exact.indices.filter { exact[$0].rect.insetBy(dx: -0.002, dy: -0.002).contains(CGPoint(x: e.rect.midX, y: e.rect.midY)) }
                .min { exact[$0].rect.width * exact[$0].rect.height < exact[$1].rect.width * exact[$1].rect.height }
            guard let i = around else { return e }
            let source = indexed[i] ?? KumoroExactText(exact[i].label)
            indexed[i] = source
            guard let right = source.words(for: e.text) else { return e }
            var e = e
            e.text = right
            return e
        }
        guard !controls.isEmpty else { return text }
        let kept = text.filter { e in
            let t = e.text.lowercased()
            return !controls.contains { c in
                c.rect.insetBy(dx: -0.003, dy: -0.003).contains(CGPoint(x: e.rect.midX, y: e.rect.midY))
                    && (c.label.lowercased().contains(t) || !c.label.isEmpty && (t.contains(c.label.lowercased()) || KumoroNoise.repeats(t, label: c.label)))
            }
        }
        var all: [(String, CGRect, AXHandle?)] = kept.map { ($0.text, $0.rect, nil) }
        for c in controls {
            let text = c.label.isEmpty ? "[\(c.role)]" : "[\(c.role)] \(c.label)"
            // Same control reported twice (a link wrapping a button): keep one.
            if all.contains(where: { $0.0 == text && abs($0.1.midX - c.rect.midX) < 0.01 && abs($0.1.midY - c.rect.midY) < 0.01 }) { continue }
            all.append((text, c.rect, c.handle))
        }
        let sorted = all.sorted { a, b in abs(a.1.midY - b.1.midY) < 0.01 ? a.1.minX < b.1.minX : a.1.midY < b.1.midY }
        return sorted.enumerated().map { ScreenElement(id: $0.offset + 1, text: $0.element.0, rect: $0.element.1, handle: $0.element.2) }
    }

    /// The Accessibility element at a global Quartz point in the app you're working in. Asking that app directly skips our
    /// own see-through overlays (the companion, guide marks), which a system-wide hit test can land on instead.
    @MainActor static func element(at p: CGPoint) -> AXUIElement? {
        guard !ScreenPrivacy.paused else { return nil }
        var hit: AXUIElement?
        if let app = ScreenContextService.shared.lastExternalApp {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, 0.3)
            if AXUIElementCopyElementAtPosition(axApp, Float(p.x), Float(p.y), &hit) == .success, let h = hit, ScreenPrivacy.permitted(h) { return h }
        }
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success, let h = hit else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(h, &pid)
        return pid == ProcessInfo.processInfo.processIdentifier || !ScreenPrivacy.permitted(pid: pid) ? nil : h   // never our own windows
    }

    /// Presses the native control at a global Quartz point through Accessibility (a button, checkbox, tab, menu item…).
    /// False for anything else, and always for web content, where a real click is more faithful.
    @MainActor static func press(at p: CGPoint) -> Bool {
        guard AXIsProcessTrusted(), ScreenPrivacy.allowsPress(at: p), let start = element(at: p) else { return false }
        let pressable: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem", "AXPopUpButton",
                                      "AXTab", "AXDisclosureTriangle", "AXMenuButton"]
        var el = start
        var target: AXUIElement?
        for depth in 0..<25 {
            let role = str(el, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" { return false }   // inside a web page
            if depth < 4, target == nil, pressable.contains(role) { target = el }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let up = parent else { break }
            el = up as! AXUIElement
        }
        guard let target else { return false }
        var enabled: CFTypeRef?
        if AXUIElementCopyAttributeValue(target, kAXEnabledAttribute as CFString, &enabled) == .success, (enabled as? Bool) == false { return false }
        return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
    }

    /// Whether the keyboard focus in the front app can take typing: a text field or area, a web editor, anything whose
    /// value can be set. nil when we can't tell (no Accessibility, no focus reported) — callers then just try.
    @MainActor static func focusedIsEditable() -> Bool? {
        guard AXIsProcessTrusted() else { return nil }
        let app = NSWorkspace.shared.frontmostApplication.flatMap { $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0 }
            ?? ScreenContextService.shared.lastExternalApp
        guard let app, !ScreenPrivacy.blocked(app) else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let f = focused else { return nil }
        let el = f as! AXUIElement
        let role = str(el, kAXRoleAttribute) ?? ""
        if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"].contains(role) { return true }
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue { return true }
        // Web editors (contenteditable, code editors) sit inside an editable ancestor.
        var ancestor: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, "AXEditableAncestor" as CFString, &ancestor) == .success, ancestor != nil { return true }
        // A whole web page or a plain button has focus: nothing to type into.
        if ["AXWebArea", "AXButton", "AXLink", "AXGroup", "AXScrollArea", "AXWindow", "AXList", "AXTable"].contains(role) { return false }
        return nil
    }

    /// What's in the field the user is typing into, for "I typed …" feedback. Never reads password fields.
    @MainActor static func focusedField() -> (label: String, value: String)? {
        guard AXIsProcessTrusted(), let app = ScreenContextService.shared.lastExternalApp else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let f = focused else { return nil }
        let el = f as! AXUIElement
        let role = str(el, kAXRoleAttribute) ?? ""
        let subrole = str(el, kAXSubroleAttribute) ?? ""
        guard ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role), subrole != "AXSecureTextField" else { return nil }
        let value = str(el, kAXValueAttribute) ?? ""
        return (label(el, role: role), String(value.prefix(80)))
    }

    // MARK: Did the typing land?

    /// What typing did, read back from the field that has keyboard focus.
    enum TypingCheck: Equatable {
        case landed(field: String, total: Int)   // the text is there
        case wrongPlace(field: String)           // it went into the address bar / a search box
        case missing(field: String)              // the field is readable, but the text isn't in it
        case unknown                             // the field can't be read back
    }

    /// After typing: is the text really in the focused field — and is that field the right place for this request?
    @MainActor static func checkTyped(_ text: String, request: String) -> TypingCheck {
        guard let f = focusedText() else { return .unknown }
        let name = f.label.isEmpty ? f.kind : "“\(f.label)”"
        // Paragraphs never belong in an address or search bar, whatever the request says.
        if f.isNavigation, !navigationWanted(request) || text.count > 80 { return .wrongPlace(field: f.label.isEmpty ? "the browser's address or search bar" : name) }
        guard let value = f.value, !value.isEmpty else { return f.readable ? .missing(field: name) : .unknown }
        return typedLanded(text, in: value) ? .landed(field: name, total: value.count) : .missing(field: name)
    }

    /// The typed text is in the field: all of it when short; its start and end when long (editors re-indent and
    /// auto-close brackets, so the middle may differ). Case and whitespace are ignored.
    static func typedLanded(_ text: String, in value: String) -> Bool {
        func norm(_ s: String) -> String {
            s.lowercased().components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        }
        let t = norm(text), v = norm(value)
        guard !t.isEmpty else { return true }
        if t.count <= 60 { return v.contains(t) }
        return v.contains(String(t.prefix(40))) && v.contains(String(t.suffix(40)))
    }

    /// The request is about going somewhere or searching, so the address bar or a search box is the right place.
    static func navigationWanted(_ request: String) -> Bool {
        let r = request.lowercased()
        return ["search", "find", "look up", "google", "go to", "open ", "navigate", "visit", "url", "website", "browse", "address"].contains { r.contains($0) }
    }

    /// The focused field and what's in it (web editors via their editable ancestor). Never reads password fields.
    @MainActor static func focusedText() -> (kind: String, label: String, value: String?, readable: Bool, isNavigation: Bool)? {
        guard AXIsProcessTrusted() else { return nil }
        let app = NSWorkspace.shared.frontmostApplication.flatMap { $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0 }
            ?? ScreenContextService.shared.lastExternalApp
        guard let app, !ScreenPrivacy.blocked(app) else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let f = focused else { return nil }
        let el = f as! AXUIElement
        let role = str(el, kAXRoleAttribute) ?? ""
        let subrole = str(el, kAXSubroleAttribute) ?? ""
        guard role != "AXSecureTextField", subrole != "AXSecureTextField" else { return nil }
        let label = self.label(el, role: role)
        let ident = (str(el, kAXIdentifierAttribute) ?? "").lowercased()
        let about = (label + " " + ident + " " + (str(el, kAXDescriptionAttribute) ?? "")).lowercased()
        let isNavigation = role == "AXSearchField"
            || ["address", "url", "location bar", "smart search", "search bar", "search or type", "search github", "search google"].contains { about.contains($0) }
        let textRoles = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
        var value = rawValue(el)
        if value == nil || value!.isEmpty {   // a line inside a web editor: the text lives on the editable ancestor
            var anc: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, "AXEditableAncestor" as CFString, &anc) == .success, let a = anc {
                value = rawValue(a as! AXUIElement)
            }
        }
        let kind = role == "AXTextArea" ? "the editor" : role == "AXSearchField" ? "the search box" : "the field"
        return (kind, label, value, textRoles.contains(role) || value != nil, isNavigation)
    }

    /// A field's full text (not trimmed to a label's length).
    nonisolated static func rawValue(_ el: AXUIElement) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v) == .success else { return nil }
        return v as? String
    }
}
