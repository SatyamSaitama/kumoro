import AppKit
import ApplicationServices

/// Acts only on an enabled, still-visible control in its expected window. A pointer fallback is
/// permitted only if AX could not handle the operation and no input was dispatched.
enum KumoroAccess {
    enum Way: Equatable { case press, focus }

    enum Outcome: Equatable {
        /// Acted; the proof text for the result.
        case done(String)
        /// Didn't act; use the pointer.
        case skipped(String)
        /// Target became unsafe, or the dispatch was attempted and its outcome is uncertain.
        case stopped(String)
    }

    static let pressRoles: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem",
                                          "AXPopUpButton", "AXTab", "AXDisclosureTriangle", "AXMenuButton"]
    /// A secure subrole is represented as AXSecureTextField when the control is listed.
    static let fieldRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    /// Off: always use the pointer.
    static let disableKey = "kumoro.accessActions.off"
    static var enabled: Bool { !UserDefaults.standard.bool(forKey: disableKey) }

    static func way(for h: AXHandle) -> Way? {
        if pressRoles.contains(h.role) || (h.web && h.role == "AXLink") { return .press }
        if fieldRoles.contains(h.role) { return .focus }
        return nil
    }

    /// Why the element can't be trusted to be the one that was listed, nil if it can.
    static func stale(listed: CGRect, now: CGRect?, enabled: Bool?) -> String? {
        guard let now, now.width > 0, now.height > 0 else { return "it's no longer on screen" }
        if enabled == false { return "it's disabled" }
        let moved = hypot(now.midX - listed.midX, now.midY - listed.midY)
        if moved > 8 { return Self.moved }
        if abs(now.width - listed.width) > max(6, listed.width * 0.25) || abs(now.height - listed.height) > max(6, listed.height * 0.25) {
            return "it changed size"
        }
        return nil
    }

    /// A failed safety check must never cause a click on the stale coordinates.
    /// `coveredMatters`: presses must not reach a control the user can't see (another window on top). Keyboard edits
    /// (focus, then type) pass false: they never press at a point, and they check that the app owns the keyboard.
    @MainActor static func check(_ h: AXHandle, coveredMatters: Bool = true) -> String? {
        guard !Task.isCancelled else { return "cancelled" }
        guard AXIsProcessTrusted(), !ScreenPrivacy.paused, ScreenPrivacy.permitted(h.element) else { return "not permitted" }
        AXUIElementSetMessagingTimeout(h.element, 0.25)
        var pid: pid_t = 0
        guard AXUIElementGetPid(h.element, &pid) == .success, pid == h.pid,
              ScreenControls.str(h.element, kAXRoleAttribute) == h.role,
              ScreenControls.str(h.element, kAXSubroleAttribute) != "AXSecureTextField" else { return "the control changed" }
        if let name = h.listedLabel, ScreenControls.label(h.element, role: h.role) != name { return "the control was renamed" }
        var en: CFTypeRef?
        let enabledNow: Bool? = AXUIElementCopyAttributeValue(h.element, kAXEnabledAttribute as CFString, &en) == .success ? en as? Bool : nil
        let frame = ScreenControls.axFrame(h.element)
        if let why = stale(listed: h.frame, now: frame.isEmpty ? nil : frame, enabled: enabledNow) { return why }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard ScreenPrivacy.allowsPress(at: center) else { return "private spot" }
        // Something of another app's covering it: the user couldn't press it either.
        guard coveredMatters else { return nil }
        guard let under = KumoroWindowUnder.at(center), under.pid == h.pid else {
            let by = KumoroWindowUnder.at(center).map { "\($0.owner) layer \($0.layer)" } ?? "nothing readable"
            Log.app.notice("kumoro covered: \(by, privacy: .public) at \(Int(center.x)),\(Int(center.y))")
            return "the control is covered"
        }
        // Only the window that has focus (a dialog in front disables what's behind it).
        // Browser find bars (e.g. Chrome's cmd+f bar) live in a same-app child overlay window; verify its owning pid.
        if h.role != "AXMenuItem", h.role != "AXMenuBarItem" {
            let app = AXUIElementCreateApplication(h.pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            var focused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
                  let focused, let mine = window(of: h.element) else {
                return "it isn't in the window that has focus"
            }
            if !CFEqual(focused, mine) {
                var windowPid: pid_t = 0
                let isSameAppFind = KumoroInputGuard.isFindField(role: h.role, label: h.listedLabel ?? "") &&
                    AXUIElementGetPid(mine, &windowPid) == .success && windowPid == h.pid
                guard isSameAppFind else { return "it isn't in the window that has focus" }
            }
        }
        return nil
    }

    /// The window a control is in. System Settings' own panes leave it out (its accent colours, for one), so then go up
    /// the parents to it.
    @MainActor private static func window(of element: AXUIElement) -> AXUIElement? {
        func read(_ e: AXUIElement, _ name: String) -> AXUIElement? {
            AXUIElementSetMessagingTimeout(e, 0.25)
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v,
                  CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return (v as! AXUIElement)
        }
        if let w = read(element, kAXWindowAttribute) { return w }
        var at = element
        for _ in 0..<30 {
            guard let up = read(at, kAXParentAttribute) else { return nil }
            if ScreenControls.str(up, kAXRoleAttribute) == kAXWindowRole { return up }
            at = up
        }
        return nil
    }

    @MainActor private static func bringForward(_ pid: pid_t) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !ScreenPrivacy.blocked(app) else { return false }
        if !app.isActive {
            guard await KumoroFront.bring(app, timeout: .milliseconds(500)) else { return false }
            _ = await KumoroInputGuard.waitForKeyboard(pid, limit: 0.3)
        }
        return true
    }

    @MainActor private static func prepare(_ h: AXHandle, coveredMatters: Bool = true) async -> Outcome? {
        if let why = check(h, coveredMatters: coveredMatters) { return .stopped(why) }
        guard await bringForward(h.pid) else { return .stopped("couldn’t bring the app forward") }
        if let why = check(h, coveredMatters: coveredMatters) { return .stopped(why) }
        return nil
    }

    static let moved = "it moved"

    /// The same control where it has come to rest, when a scroll was still running at the look. Only for a control whose
    /// name is the only one of its kind on screen: lists reuse rows, and one "Delete" can turn into another's.
    @MainActor static func settled(_ h: AXHandle) async -> AXHandle {
        guard check(h, coveredMatters: false) == moved else { return h }
        var last = ScreenControls.axFrame(h.element), still = 0
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled { return h }
            let now = ScreenControls.axFrame(h.element)
            still = now == last ? still + 1 : 0
            last = now
            if still >= 2 { break }
        }
        guard still >= 2, !last.isEmpty else { return h }
        return AXHandle(element: h.element, pid: h.pid, role: h.role, frame: last, web: h.web, state: h.state, listedLabel: h.listedLabel)
    }

    static func pressAction(role: String, actions: [String]) -> String? {
        if actions.contains(kAXPressAction) { return kAXPressAction }
        if ["AXMenuButton", "AXPopUpButton"].contains(role), actions.contains(kAXShowMenuAction) { return kAXShowMenuAction }
        return nil
    }

    /// AXPopUpButton opens the menu. A listed AXMenuItem selects that option on the next click.
    @MainActor static func press(_ h: AXHandle, expect: KumoroEvidence.Expect?, fast: Bool = false,
                                 stillBound: () -> Bool = { true },
                                 didDispatch: (() -> Void)? = nil) async -> Outcome {
        guard enabled, way(for: h) == .press else { return .skipped("not an AX press") }
        if let result = await prepare(h) { return result }
        var names: CFArray?
        guard AXUIElementCopyActionNames(h.element, &names) == .success, let actions = names as? [String],
              let action = pressAction(role: h.role, actions: actions) else { return .skipped("no AX action") }
        let app = NSRunningApplication(processIdentifier: h.pid)?.localizedName ?? ""
        let before = expect != nil ? KumoroEvidence.read(pid: h.pid, app: app) : nil
        let pixels = expect != nil ? KumoroProof.mark(pid: h.pid) : nil
        let toggle = ["AXCheckBox", "AXRadioButton"].contains(h.role)
        let old = toggle ? checked(h) : nil
        guard !Task.isCancelled else { return .stopped("cancelled") }
        guard stillBound() else { return .stopped("Target changed before pressing the control.") }
        let err = AXUIElementPerformAction(h.element, action as CFString)
        didDispatch?()
        guard err == .success else { return .stopped("AX press uncertain (\(err.rawValue)). Check before repeating it.") }
        guard let expect, let before else { return .done("") }
        if let old, let new = checked(h), old != new {
            return .done(new ? " · confirmed: checked" : " · confirmed: unchecked")
        }
        return .done(await KumoroProof.confirm(expect, pid: h.pid, app: app, before: before, pixels: pixels, fast: fast))
    }

    static func checked(_ h: AXHandle) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(h.element, kAXValueAttribute as CFString, &v) == .success,
              let n = v as? NSNumber, n.intValue == 0 || n.intValue == 1 else { return nil }
        return n.intValue == 1
    }

    /// Post-dispatch readback guard: verifies same owning pid, role, non-secure status, and privacy
    /// without rejecting a control merely because a status banner shifted it down after pressing.
    @MainActor static func stillReadable(_ h: AXHandle) -> Bool {
        guard !Task.isCancelled, AXIsProcessTrusted(), !ScreenPrivacy.paused, ScreenPrivacy.permitted(h.element) else { return false }
        AXUIElementSetMessagingTimeout(h.element, 0.25)
        var pid: pid_t = 0
        guard AXUIElementGetPid(h.element, &pid) == .success, pid == h.pid,
              ScreenControls.str(h.element, kAXRoleAttribute) == h.role,
              ScreenControls.str(h.element, kAXSubroleAttribute) != "AXSecureTextField" else { return false }
        return true
    }

    private static func settable(_ h: AXHandle, _ key: String) -> Bool {
        var yes = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(h.element, key as CFString, &yes) == .success && yes.boolValue
    }

    /// An AX focus request that timed out might already have landed. Never follow it with a blind click.
    @MainActor static func focus(_ h: AXHandle, didDispatch: (() -> Void)? = nil) async -> Outcome {
        guard enabled, way(for: h) == .focus else { return .skipped("not an AX text field") }
        if let result = await prepare(h, coveredMatters: false) { return result }
        if focused(h) { return .done(" · confirmed: field already focused") }
        guard settable(h, kAXFocusedAttribute) else { return .skipped("AX focus not settable") }
        let err = AXUIElementSetAttributeValue(h.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        didDispatch?()
        guard err == .success else { return .stopped("AX focus uncertain (\(err.rawValue))") }
        for _ in 0..<12 {
            guard !Task.isCancelled, !ScreenPrivacy.paused else { return .stopped("focus interrupted") }
            if focused(h) { return .done(" · confirmed: field focused") }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return .stopped("the field didn’t take focus")
    }

    static func canSetValue(web: Bool, role: String, current: String?, text: String, replace: Bool) -> Bool {
        web && ["AXTextField", "AXSearchField", "AXTextArea"].contains(role)
            && current != nil && (replace || current == "") && !text.contains(where: \.isNewline)
    }

    /// A raw value assignment would destroy a non-empty selection/caret. Only replace when asked or empty.
    @MainActor static func setValue(_ text: String, in h: AXHandle, replace: Bool, didDispatch: (() -> Void)?) async -> Outcome {
        guard enabled, h.web, way(for: h) == .focus else { return .skipped("key input") }
        if let why = check(h, coveredMatters: false) { return .stopped(why) }
        guard focused(h), KumoroInputGuard.keyboardOwner() == h.pid else { return .stopped("focus moved") }
        guard settable(h, kAXValueAttribute),
              canSetValue(web: h.web, role: h.role, current: ScreenControls.rawValue(h.element), text: text, replace: replace)
        else { return .skipped("key input") }
        let err = AXUIElementSetAttributeValue(h.element, kAXValueAttribute as CFString, text as CFString)
        didDispatch?()
        guard err == .success else { return .stopped("AX value change uncertain (\(err.rawValue)). Check before repeating it.") }
        for _ in 0..<6 {
            guard !Task.isCancelled, !ScreenPrivacy.paused, ScreenPrivacy.permitted(h.element),
                  ScreenControls.str(h.element, kAXSubroleAttribute) != "AXSecureTextField" else { return .stopped("input interrupted") }
            if ScreenControls.rawValue(h.element) == text { return .done(" · the field shows it") }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return .stopped("the field did not confirm its value. Check before repeating it.")
    }

    /// Explicit replacement of a uniquely bound text field. Never sends Return or retries a write.
    @MainActor static func replaceField(_ text: String, in h: AXHandle, stillBound: () -> Bool,
                                        didDispatch: () -> Void) async -> Outcome {
        guard enabled, ["AXTextField", "AXTextArea", "AXSearchField"].contains(h.role) else { return .skipped("unsupported field") }
        if let why = check(h, coveredMatters: false) { return .stopped(why) }
        guard stillBound(), let old = ScreenControls.rawValue(h.element), !KumoroGate.looksLikeSecret(old) else {
            return .stopped("the field changed or is unreadable")
        }
        if old == text { return .done("already matches") }
        if h.web {
            // Browser form controls may acknowledge AXValue without updating their actual input state.
            // Focus the uniquely bound control and send ordinary text once instead.
            switch await focus(h) {
            case .done: break
            case .skipped(let why): return .skipped(why)
            case .stopped(let why): return .stopped(why)
            }
            func ownsFocus() -> Bool {
                stillBound() && focused(h) && KumoroInputGuard.keyboardOwner() == h.pid
            }
            guard ownsFocus(), ScreenControls.rawValue(h.element) == old else { return .stopped("field changed before typing") }
            if !old.isEmpty {
                do { try await ScreenDriver().key("cmd+a") }
                catch { return .stopped("could not select the existing value") }
                guard ownsFocus(), let field = KumoroField.current(), CFEqual(field.element, h.element),
                      field.selection == NSRange(location: 0, length: old.utf16.count) else {
                    return .stopped("could not verify the selected field value")
                }
            }
            let source = CGEventSource(stateID: .hidSystemState)
            for (index, character) in text.enumerated() {
                guard !Task.isCancelled, ownsFocus() else { return .stopped("focus moved during field edit") }
                if index == 0 { didDispatch() }
                await KumoroExecutor.send(character, src: source, delivery: .system)
                try? await Task.sleep(for: .milliseconds(5))
            }
        } else {
            guard settable(h, kAXValueAttribute) else { return .skipped("field value is read-only") }
            guard stillBound() else { return .stopped("focus moved") }
            let result = AXUIElementSetAttributeValue(h.element, kAXValueAttribute as CFString, text as CFString)
            didDispatch()
            guard result == .success else { return .stopped("field write uncertain; check before repeating") }
        }
        var matchingSince: TimeInterval?
        for _ in 0..<15 {
            if Task.isCancelled { return .stopped("field verification interrupted (cancelled)") }
            if let why = check(h, coveredMatters: false) { return .stopped("field verification interrupted (\(why))") }
            guard stillBound() else { return .stopped("field verification interrupted (binding lost)") }
            let now = ProcessInfo.processInfo.systemUptime
            if ScreenControls.rawValue(h.element) == text {
                let firstMatch = matchingSince ?? now
                matchingSince = firstMatch
                if now - firstMatch >= 0.12 { return .done("field value confirmed") }
            } else { matchingSince = nil }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return .stopped("the field did not confirm its value; check before repeating")
    }

    @MainActor static func focused(_ h: AXHandle) -> Bool {
        let app = AXUIElementCreateApplication(h.pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f) == .success,
              let f, CFGetTypeID(f) == AXUIElementGetTypeID() else { return false }
        return CFEqual(f, h.element)
    }
}
