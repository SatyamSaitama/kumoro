import AppKit
import ApplicationServices

/// Background computer use through the Accessibility API: read an app's controls, press them,
/// set text, and send keys to that app. The real pointer never moves.
@MainActor
final class ComputerControl {
    struct Element {
        var ref: AXUIElement
        var role: String
        var label: String
        var value: String
        var frame: CGRect
        var app: String
    }

    private(set) var elements: [Int: Element] = [:]
    private(set) var targetPID: pid_t?
    private(set) var targetName = ""

    static let interesting: Set<String> = ["AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXCheckBox", "AXRadioButton",
                                           "AXPopUpButton", "AXMenuButton", "AXLink", "AXTab", "AXMenuItem", "AXComboBox",
                                           "AXSlider", "AXCell", "AXRow", "AXStaticText", "AXDisclosureTriangle", "AXIncrementor"]

    /// Words that mark a consequential control; pressing these always needs an explicit yes.
    static let sensitiveWords = ["send", "submit", "delete", "remove", "erase", "buy", "purchase", "pay", "order", "checkout",
                                 "confirm", "post", "publish", "transfer", "sign out", "log out", "unsubscribe", "trash", "empty", "share",
                                 "commit", "merge", "push", "deploy", "reply all"]

    static func isSensitive(_ label: String) -> Bool {
        let l = label.lowercased()
        return sensitiveWords.contains { l == $0 || l.hasPrefix($0 + " ") || l.contains(" " + $0) || l.hasPrefix($0) }
    }

    func app(named name: String?) -> NSRunningApplication? {
        if let name, !name.isEmpty {
            let n = name.lowercased()
            return NSWorkspace.shared.runningApplications.first {
                $0.activationPolicy == .regular && (($0.localizedName ?? "").lowercased() == n || ($0.bundleIdentifier ?? "").lowercased() == n)
            } ?? NSWorkspace.shared.runningApplications.first {
                $0.activationPolicy == .regular && ($0.localizedName ?? "").lowercased().contains(n)
            }
        }
        return ScreenContextService.shared.lastExternalApp
    }

    /// Lists the focused window's controls with numeric ids for later actions.
    func snapshot(appName: String?) throws -> String {
        guard AXIsProcessTrusted() else { throw ToolError.failed("Accessibility permission is off, so I can't use apps. Turn it on in Settings › Computer control.") }
        guard let app = app(named: appName), !ScreenPrivacy.blocked(app) else { throw ToolError.failed("Couldn't find a running app called “\(appName ?? "")”.") }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 2)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &winRef) != .success {
            var wins: CFTypeRef?
            AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &wins)
            winRef = (wins as? [AXUIElement])?.first
        }
        guard let win = winRef else { throw ToolError.failed("\(app.localizedName ?? "That app") has no open window.") }
        targetPID = app.processIdentifier
        targetName = app.localizedName ?? "App"
        elements = [:]
        var queue: [(AXUIElement, Int)] = [(win as! AXUIElement, 0)]
        var visited = 0
        var lines: [String] = []
        let title = Self.string(win as! AXUIElement, kAXTitleAttribute) ?? ""
        while !queue.isEmpty, visited < 4_000, elements.count < 250 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            if Self.interesting.contains(role) {
                let label = [Self.string(el, kAXTitleAttribute), Self.string(el, kAXDescriptionAttribute),
                             Self.string(el, kAXPlaceholderValueAttribute), Self.string(el, "AXHelp")]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? ""
                let value = Self.string(el, kAXValueAttribute) ?? ""
                if !(role == "AXStaticText" && value.isEmpty && label.isEmpty) && !(role == "AXRow" && label.isEmpty) {
                    let id = elements.count + 1
                    let frame = Self.frame(el)
                    elements[id] = Element(ref: el, role: role, label: label, value: value, frame: frame, app: targetName)
                    let r = role.replacingOccurrences(of: "AX", with: "")
                    var line = "\(id): \(r)"
                    if !label.isEmpty { line += " “\(label.prefix(60))”" }
                    if !value.isEmpty && value != label { line += " = “\(value.prefix(80))”" }
                    lines.append(line)
                }
            }
            if depth < 30 {
                var kids: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success, let arr = kids as? [AXUIElement] {
                    queue += arr.prefix(200).map { ($0, depth + 1) }
                }
            }
        }
        return "App: \(targetName) · Window: “\(title)”\n" + (lines.isEmpty ? "(no controls found)" : lines.joined(separator: "\n"))
    }

    func element(_ id: Int) throws -> Element {
        guard !ScreenPrivacy.paused, let e = elements[id], ScreenPrivacy.permitted(e.ref) else { throw ToolError.badArgument("No element \(id). Take a fresh ui_snapshot first.") }
        return e
    }

    func press(_ id: Int) throws -> String {
        let e = try element(id)
        var err = AXUIElementPerformAction(e.ref, kAXPressAction as CFString)
        if err != .success { err = AXUIElementPerformAction(e.ref, kAXConfirmAction as CFString) }
        if err != .success, e.role == "AXRow" || e.role == "AXCell" {
            err = AXUIElementSetAttributeValue(e.ref, kAXSelectedAttribute as CFString, kCFBooleanTrue)
        }
        guard err == .success else { throw ToolError.failed("Couldn't press “\(e.label)” (AX error \(err.rawValue)).") }
        return "Pressed \(e.role.replacingOccurrences(of: "AX", with: "")) “\(e.label)” in \(e.app)."
    }

    func setText(_ id: Int, _ text: String) throws -> String {
        let e = try element(id)
        AXUIElementSetAttributeValue(e.ref, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if AXUIElementSetAttributeValue(e.ref, kAXValueAttribute as CFString, text as CFString) == .success {
            return "Set text of “\(e.label.isEmpty ? e.role : e.label)” (\(text.count) chars)."
        }
        // Fallback: type into the focused field of that app.
        guard !ScreenPrivacy.paused, let pid = targetPID, ScreenPrivacy.permitted(pid: pid) else { throw ToolError.failed("No target app.") }
        Self.typeUnicode(text, pid: pid)
        return "Typed \(text.count) chars into “\(e.label.isEmpty ? e.role : e.label)”."
    }

    func keys(_ combo: String) throws -> String {
        guard let pid = targetPID else { throw ToolError.failed("Take a ui_snapshot of the target app first.") }
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, let code = Self.keyCodes[keyName] else { throw ToolError.badArgument("Unknown key “\(combo)”.") }
        var flags: CGEventFlags = []
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: throw ToolError.badArgument("Unknown modifier “\(m)”.")
            }
        }
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.postToPid(pid)
        }
        return "Pressed \(combo) in \(targetName)."
    }

    static func typeUnicode(_ text: String, pid: pid_t) {
        guard !ScreenPrivacy.paused, ScreenPrivacy.permitted(pid: pid) else { return }
        let src = CGEventSource(stateID: .privateState)
        for chunk in text.map(String.init) {
            var utf16 = Array(chunk.utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                e?.postToPid(pid)
            }
        }
    }

    static func openApp(_ name: String) async throws -> String {
        let candidates = ["/Applications/\(name).app", "/System/Applications/\(name).app", "/System/Applications/Utilities/\(name).app",
                          NSHomeDirectory() + "/Applications/\(name).app"]
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw ToolError.failed("Couldn't find an app named “\(name)”.")
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: cfg)
        try? await Task.sleep(for: .milliseconds(800))
        return "Opened \(name)."
    }

    static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    static func frame(_ el: AXUIElement) -> CGRect {
        var p: CFTypeRef?, s: CFTypeRef?
        var pt = CGPoint.zero, sz = CGSize.zero
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success, let p { AXValueGetValue(p as! AXValue, .cgPoint, &pt) }
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success, let s { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
        return CGRect(origin: pt, size: sz)
    }

    static let keyCodes: [String: CGKeyCode] = {
        var m: [String: CGKeyCode] = ["return": 36, "enter": 76, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
                                      "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
                                      "forwarddelete": 117]
        let letters: [(String, CGKeyCode)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
            ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22),
            ("5", 23), ("=", 24), ("9", 25), ("7", 26), ("-", 27), ("8", 28), ("0", 29), ("]", 30), ("o", 31), ("u", 32), ("[", 33), ("i", 34),
            ("p", 35), ("l", 37), ("j", 38), ("'", 39), ("k", 40), (";", 41), ("\\", 42), (",", 43), ("/", 44), ("n", 45), ("m", 46), (".", 47)]
        for (k, v) in letters { m[k] = v }
        return m
    }()
}
