import AppKit
import ApplicationServices

/// Where one step's input may go: the app and window it started in and, for typing, the control that had
/// keyboard focus. Every burst of input (each key, each group of typed characters, each click) is checked against
/// it just before it's sent, the same way the real-time game loop checks every key.
struct KumoroInputLock: Equatable {
    var pid: pid_t
    var app: String
    var window: CGWindowID?
    /// The focused control's identity (CFHash of its Accessibility element). Only typing locks it.
    var focus: Int?
    var focusRole = ""
    var focusLabel = ""
    /// Typing tests: focus may move anywhere in the same window (never to a password field).
    var pageFocusOK = false
}

/// What is in front right now, as the guard sees it.
struct KumoroInputState: Equatable {
    var pid: pid_t?
    var app: String
    var window: CGWindowID?
    var focus: Int
    var focusRole: String
    var focusLabel: String
    /// A private app is in front, or privacy is paused.
    var blocked: Bool
}

enum KumoroInputGuard {
    /// Why input for `lock` must not be sent in `now`, or nil when it may.
    static func problem(_ lock: KumoroInputLock, _ now: KumoroInputState) -> String? {
        if now.blocked { return "A private app is in front or privacy is paused." }
        if now.focusRole == "AXSecureTextField" { return "Keyboard focus moved to a secure field." }
        guard now.pid == lock.pid else {
            return now.app.isEmpty ? "\(lock.app) is no longer in front." : "The active app changed to \(now.app)."
        }
        if let w = lock.window {
            guard let n = now.window else { return "The \(lock.app) window closed or can’t be read." }
            if n != w { return "Another \(lock.app) window or dialog came to the front." }
        }
        // Web pages can rebuild a field's Accessibility object while it's typed into: same role and name
        // in the same window is the same field.
        if let f = lock.focus, f != now.focus, !lock.pageFocusOK,
           lock.focusRole.isEmpty || now.focusRole != lock.focusRole || now.focusLabel != lock.focusLabel {
            let role = now.focusRole.replacingOccurrences(of: "AX", with: "").lowercased()
            return "Keyboard focus moved" + (now.focusLabel.isEmpty ? (role.isEmpty ? "." : " to a \(role).") : " to “\(now.focusLabel.prefix(40))”.")
        }
        return nil
    }

    /// Type-to-edit: in a grid or canvas (Excel, Numbers, Sheets) a key opens a text editor in the selected cell and
    /// Tab or Return closes it, so focus moves between the grid and cell editors while typing. Those moves are part of
    /// the typing, not the user taking over: same app and window, typing started on a control that isn't a text
    /// field, and focus is now on a text editor (never a password field). Back on the grid itself passes the plain guard.
    static let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"]
    /// Spreadsheet and canvas surfaces whose cells open a text editor (not a web page body: that's AXWebArea).
    static let gridRoles: Set<String> = ["AXLayoutArea", "AXGrid", "AXTable", "AXOutline", "AXCell"]

    static func entersEditor(_ lock: KumoroInputLock, _ now: KumoroInputState) -> Bool {
        guard now.pid == lock.pid, !now.blocked, now.focusRole != "AXSecureTextField", lock.focusRole != "AXSecureTextField" else { return false }
        // Excel's in-cell editor reports no focused window while it's open: unreadable counts as the same window here
        // (same app, moving into or out of an editor); a different window never does.
        if let w = lock.window, let n = now.window, n != w { return false }
        let opened = !textRoles.contains(lock.focusRole) && textRoles.contains(now.focusRole)
        // Return/Tab closed the cell editor (focus can still read as the editor just after the previous Return).
        let closed = textRoles.contains(lock.focusRole) && gridRoles.contains(now.focusRole)
        // One unlabeled cell editor replaced by the next (Excel swaps its formula-bar and in-cell editors).
        let swapped = textRoles.contains(lock.focusRole) && textRoles.contains(now.focusRole)
            && lock.focusLabel.isEmpty && now.focusLabel.isEmpty
        return opened || closed || swapped
    }

    /// Keys go to the app that owns keyboard focus, so that is what the guard reads (one source for the lock and
    /// every check; NSWorkspace's frontmost app trails it right after a switch).
    @MainActor static func read() -> KumoroInputState {
        let owner = keyboardOwner().flatMap { NSRunningApplication(processIdentifier: $0) }
        guard let front = owner ?? NSWorkspace.shared.frontmostApplication else {
            return KumoroInputState(pid: nil, app: "", window: nil, focus: 0, focusRole: "", focusLabel: "", blocked: false)
        }
        let name = front.localizedName ?? ""
        let e = KumoroEvidence.read(pid: front.processIdentifier, app: name)
        return KumoroInputState(pid: front.processIdentifier, app: name, window: e.window, focus: e.focus,
                                 focusRole: e.focusRole, focusLabel: e.focusLabel,
                                 blocked: ScreenPrivacy.blocked(front) || ScreenPrivacy.paused)
    }

    /// The app that owns keyboard focus, from Accessibility. It follows focus sooner than
    /// NSWorkspace's frontmost app, which updates only when the activation notification arrives.
    @MainActor static func keyboardOwner() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var app: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &app) == .success,
              let app, CFGetTypeID(app) == AXUIElementGetTypeID() else {
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        var pid: pid_t = 0
        return AXUIElementGetPid(app as! AXUIElement, &pid) == .success ? pid : nil
    }

    /// Waits until `pid` owns keyboard focus (after a click brought it forward), at most `limit` seconds.
    @MainActor static func waitForKeyboard(_ pid: pid_t, limit: Double = 0.4) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + limit
        while keyboardOwner() != pid {
            guard ProcessInfo.processInfo.systemUptime < end, !Task.isCancelled else { return false }
            do { try await Task.sleep(for: .milliseconds(15)) } catch { return false }
        }
        return true
    }

    /// Browser find bars (e.g. Chrome's cmd+f bar) live in a separate child popup CGWindowID;
    /// keep pid and exact field identity locked instead of rejecting on the popup window id.
    /// Typing into the find bar, or the keys that work it. A browser draws the bar as a window of its own, so these are
    /// the only steps that may go to a different window than the one that was read.
    static func usesFindBar(_ step: KumoroStep) -> Bool {
        switch step {
        case .type(nil, _, _): return true
        case .key(let keys):
            return ["return", "enter", "shift+return", "shift+enter", "escape", "esc", "cmd+g", "cmd+shift+g", "shift+cmd+g"]
                .contains(keys.lowercased().replacingOccurrences(of: " ", with: ""))
        default: return false
        }
    }

    static func isFindField(role: String, label: String) -> Bool {
        let r = role.lowercased(), l = label.lowercased()
        guard !r.contains("secure") else { return false }
        return (r.contains("textfield") || r.contains("searchfield")) && (l == "find" || l.hasPrefix("find in") || l.hasPrefix("search page"))
    }

    /// Locks onto what is in front now. Nil when Kumoro itself or nothing is in front.
    @MainActor static func lockFront(focus: Bool) -> KumoroInputLock? {
        let s = read()
        guard let pid = s.pid, pid != getpid(), !s.blocked else { return nil }
        let locks = focus && s.focus != 0
        let findChild = locks && isFindField(role: s.focusRole, label: s.focusLabel)
        return KumoroInputLock(pid: pid, app: s.app, window: findChild ? nil : s.window, focus: locks ? s.focus : nil,
                                focusRole: locks ? s.focusRole : "", focusLabel: locks ? s.focusLabel : "")
    }
}

/// The topmost window under a point (not Kumoro's own), so a click can check nothing new slid under the pointer
/// while it moved there: a popup, a notification, a dialog.
struct KumoroWindowUnder: Equatable {
    var window: CGWindowID
    var pid: pid_t
    var owner: String
    var layer: Int

    /// `takes`: whether a see-through window floating over a whole display really has something at the point.
    static func at(_ p: CGPoint, in list: [[String: Any]], excluding me: pid_t, displays: [CGRect] = [],
                   takes: (pid_t) -> Bool = { _ in true }) -> Self? {
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.contains(p),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  // The system's own layers (cursor, screen-recording and status indicators) never take a click.
                  w[kCGWindowOwnerName as String] as? String != "Window Server" else { continue }
            // While a notification shows, Notification Centre lies unseen over the whole display; only its banner takes
            // clicks. Counting all of it as cover blocked every control on screen for as long as a banner stayed.
            if (w[kCGWindowLayer as String] as? Int ?? 0) > 0, displays.contains(where: { r.contains($0) }), !takes(pid) { continue }
            return Self(window: id, pid: pid, owner: w[kCGWindowOwnerName as String] as? String ?? "", layer: w[kCGWindowLayer as String] as? Int ?? 0)
        }
        return nil
    }

    static func at(_ p: CGPoint) -> Self? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        // Unknown counts as covered.
        return at(p, in: list, excluding: getpid(), displays: displays(), takes: { pid in owner(at: p).map { $0 == pid } ?? true })
    }

    private static func displays() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    /// The app whose content is really at a point, as assistive tools see it: empty parts of an overlay don't count.
    private static func owner(at p: CGPoint) -> pid_t? {
        let everything = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(everything, 0.2)
        var hit: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(everything, Float(p.x), Float(p.y), &hit) == .success, let hit,
              AXUIElementGetPid(hit, &pid) == .success else { return nil }
        guard pid == getpid() else { return pid }
        // Kumoro's own see-through overlay answered. Ask Notification Centre, the one that lies over whole displays.
        guard let centre = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else { return nil }
        let app = AXUIElementCreateApplication(centre.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var banner: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &banner) == .success, let banner else { return pid }
        let f = ScreenControls.axFrame(banner)
        return f.width < 800 && f.height < 600 ? centre.processIdentifier : pid   // its empty backdrop is the whole display
    }

    /// Why a click planned on `before` must not land on `now`, or nil.
    static func problem(before: Self?, now: Self?) -> String? {
        guard let before else { return nil }
        guard let now else { return "The window under the pointer went away." }
        guard now.window != before.window else { return nil }
        return now.pid == before.pid
            ? "A new \(now.owner) window or menu appeared under the pointer."
            : "\(now.owner.isEmpty ? "Another app" : now.owner) appeared under the pointer."
    }
}

/// Local proof that a step took effect, so neither a fixed sleep nor a model call is needed to find out.
enum KumoroProof {
    /// Canvas, OCR text, unnamed image targets and dropdowns all get a screen-change check.
    static func expectation(clicking role: String) -> KumoroEvidence.Expect {
        let r = role.lowercased()
        if ["text field", "search field", "text area", "combo box", "textfield", "searchfield", "textarea", "combobox"].contains(where: r.contains) {
            return .textFocus
        }
        return .anyChange
    }

    /// What a key combo should visibly do.
    static func expectation(keys combo: String) -> KumoroEvidence.Expect {
        let c = combo.lowercased().replacingOccurrences(of: " ", with: "")
        if ["cmd+f", "cmd+l", "cmd+k", "cmd+p", "cmd+shift+g", "cmd+shift+p", "cmd+space"].contains(c) { return .textFocus }
        if ["cmd+t", "cmd+n", "cmd+shift+n", "cmd+,", "cmd+i", "cmd+shift+t"].contains(c) { return .newSurface }
        return .anyChange
    }

    /// Whether a field's text shows what was typed. Editors may reformat (smart quotes, autocorrect, wrapping),
    /// so this compares letters and digits of the last part only.
    static func shows(_ typed: String, in value: String, replaced: Bool) -> Bool {
        func core(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init)) }
        let t = core(typed), v = core(value)
        guard !t.isEmpty else { return true }
        let tail = String(t.suffix(40))
        return replaced ? v.hasSuffix(tail) || v == t : v.contains(tail)
    }

    /// Check the live subrole as well as the public role before typing or sending keys.
    @MainActor static func secureFocus(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f) == .success,
              let f, CFGetTypeID(f) == AXUIElementGetTypeID() else { return false }
        let el = f as! AXUIElement
        return ScreenControls.str(el, kAXRoleAttribute) == "AXSecureTextField"
            || ScreenControls.str(el, kAXSubroleAttribute) == "AXSecureTextField"
    }

    /// The focused text control's value, if it can be read and isn't secret.
    @MainActor static func focusedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f) == .success,
              let f, CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        let el = f as! AXUIElement
        let role = ScreenControls.str(el, kAXRoleAttribute) ?? ""
        let sub = ScreenControls.str(el, kAXSubroleAttribute) ?? ""
        guard sub != "AXSecureTextField", role != "AXSecureTextField" else { return nil }
        return ScreenControls.str(el, kAXValueAttribute)
    }

    /// After clicking a field: until a text control has focus. Returns at once when focus moves to one; a field
    /// that already had focus shows no change, so a stable text focus for 0.1 s also counts.
    @MainActor static func fieldFocused(pid: pid_t, app: String, before: KumoroEvidence, limit: Double = 0.6) async -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        repeat {
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
            let now = KumoroEvidence.read(pid: pid, app: app)
            if KumoroEvidence.textRoles.contains(now.focusRole),
               KumoroEvidence.satisfied(.textFocus, before: before, after: now) || ProcessInfo.processInfo.systemUptime - start >= 0.1 { return true }
        } while ProcessInfo.processInfo.systemUptime - start < limit
        return false
    }

    /// Waits for `expect` in the app `pid` and says what was seen, for the step result.
    @MainActor static func confirm(_ expect: KumoroEvidence.Expect, pid: pid_t, app: String, before: KumoroEvidence,
                                   pixels: KumoroPixelWatch.Mark? = nil, claimUnchanged: Bool = true, fast: Bool = false) async -> String {
        // Focus and new windows are Accessibility's to prove; for anything else, the screen changing there counts.
        guard expect == .anyChange, let pixels else {
            if let after = await KumoroEvidence.wait(for: expect, pid: pid, app: app, before: before, fast: fast) {
                return " · confirmed: " + KumoroEvidence.describe(expect, after: after)
            }
            return " · no change seen yet (check the screen before repeating it)"
        }
        let watch = KumoroPixelWatch.shared
        let clock = { ProcessInfo.processInfo.systemUptime }
        let end = clock() + (fast ? 0.09 : max(expect.timeout, 0.3))
        var verdict = KumoroPixelWatch.Verdict.unknown
        repeat {
            try? await Task.sleep(for: .milliseconds(15))
            if Task.isCancelled { break }
            verdict = watch.verdict(pixels, now: clock())
            if verdict == .changed { return " · confirmed: the screen changed there" }
            let after = KumoroEvidence.read(pid: pid, app: app)
            if KumoroEvidence.satisfied(expect, before: before, after: after) { return " · confirmed: " + KumoroEvidence.describe(expect, after: after) }
            if verdict == .unchanged, claimUnchanged { break }
        } while clock() < end
        if verdict == .unchanged, claimUnchanged { return " · nothing changed on screen (look before repeating it)" }
        return " · no change seen yet (check the screen before repeating it)"
    }

    /// Pointer gestures with no focused AX control can still be checked against the live window.
    @MainActor static func visualChange(_ mark: KumoroPixelWatch.Mark?) async -> String {
        guard let mark, !mark.busy else { return " · no change verified (no stable baseline)" }
        for attempt in 0...6 {
            if Task.isCancelled { break }
            if KumoroPixelWatch.shared.verdict(mark, now: ProcessInfo.processInfo.systemUptime) == .changed {
                return " · confirmed: the screen changed there"
            }
            if attempt < 6 { try? await Task.sleep(for: .milliseconds(15)) }
        }
        return " · no change seen yet"
    }

    /// The state of `pid`'s focused window (or the whole display) on the live feed, just before acting.
    @MainActor static func mark(pid: pid_t?) -> KumoroPixelWatch.Mark? {
        guard KumoroPixelWatch.shared.active else { return nil }
        let region = pid.flatMap { KumoroWindowPick.focusedFrame($0)?.frame } ?? CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)
        return KumoroPixelWatch.shared.mark(region: region, now: ProcessInfo.processInfo.systemUptime)
    }
}
