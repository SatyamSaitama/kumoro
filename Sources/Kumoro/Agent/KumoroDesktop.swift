import AppKit

/// A local index of visible windows. Match user words here so unrelated titles and
/// pixels on other displays never need to be sent to the planner.
struct KumoroDesktop {
    struct Window: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let app: String
        let title: String
        let frame: CGRect
        let display: CGDirectDisplayID
    }

    struct Display {
        let id: CGDirectDisplayID
        let bounds: CGRect
    }

    let displays: [Display]
    let windows: [Window] // front to back
    let focused: CGWindowID?

    static func display(for frame: CGRect, in displays: [Display]) -> CGDirectDisplayID? {
        displays.compactMap { d -> (CGDirectDisplayID, CGFloat)? in
            let hit = d.bounds.intersection(frame)
            return hit.isEmpty ? nil : (d.id, hit.width * hit.height)
        }.max { $0.1 < $1.1 }?.0
    }

    @MainActor static func read() -> Self? {
        guard !ScreenPrivacy.paused,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let displays = NSScreen.screens.compactMap { screen -> Display? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            return Display(id: id, bounds: CGDisplayBounds(id))
        }
        let excluded = ScreenPrivacy.exclusions
        let windows = list.compactMap { w -> Window? in
            guard w[kCGWindowLayer as String] as? Int == 0,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let frame = KumoroWindowPick.rect(w), frame.width > 80, frame.height > 60,
                  let display = display(for: frame, in: displays),
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                  let name = app.localizedName, app.bundleIdentifier != Bundle.main.bundleIdentifier,
                  !ScreenPrivacy.blocked(id: app.bundleIdentifier, name: name, extra: excluded) else { return nil }
            return Window(id: id, pid: pid, app: name, title: w[kCGWindowName as String] as? String ?? "",
                          frame: frame, display: display)
        }
        return Self(displays: displays, windows: windows, focused: KumoroAnchor.current()?.window)
    }

    var current: Window? { windows.first { $0.id == focused } }

    /// The front window on the pointer's display, when the focused one is on another: "this" means the screen you're
    /// pointing at. Nil when you're already working there, or nothing is open on it.
    func window(under pointer: CGDirectDisplayID?) -> Window? {
        guard let pointer, current?.display != pointer else { return nil }
        return windows.first { $0.display == pointer }
    }

    @MainActor static func pointerDisplay() -> CGDirectDisplayID? {
        ScreenDriver.screenUnderMouse()?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static func mentionsDisplay(_ text: String) -> Bool {
        KumoroScreenshot.matches(text, #"\b(?:(?:other|second|first|main|primary|left|right|external|another) (?:screen|monitor|display)|(?:screen|monitor|display) (?:1|2|one|two))\b"#)
    }

    func requestedDisplay(_ text: String) -> CGDirectDisplayID? {
        guard Self.mentionsDisplay(text) else { return nil }
        if KumoroScreenshot.matches(text, #"\bleft (screen|monitor|display)"#) { return displays.min { $0.bounds.midX < $1.bounds.midX }?.id }
        if KumoroScreenshot.matches(text, #"\bright (screen|monitor|display)"#) { return displays.max { $0.bounds.midX < $1.bounds.midX }?.id }
        if KumoroScreenshot.matches(text, #"\b(?:first|main|primary) (screen|monitor|display)|\b(screen|monitor|display) (1|one)\b"#) { return displays.first?.id }
        if KumoroScreenshot.matches(text, #"\bsecond (screen|monitor|display)|\b(screen|monitor|display) (2|two)\b"#) { return displays.dropFirst().first?.id }
        if text.lowercased().contains("external") {
            let external = displays.filter { CGDisplayIsBuiltin($0.id) == 0 }
            return external.count == 1 ? external[0].id : nil
        }
        guard let current, displays.count == 2 else { return nil }
        return displays.first { $0.id != current.display }?.id
    }

    /// Require an app name or a distinctive phrase in the actual title. A generic
    /// word like "game" or "screen" on its own cannot authorize an app switch.
    func candidates(_ text: String) -> [Window] {
        let display = requestedDisplay(text)
        if Self.mentionsDisplay(text), display == nil { return [] }
        let pool = windows.filter { display == nil || $0.display == display }
        let words = KumoroGate.normalized(text).split(separator: " ").map(String.init)
        let ignored: Set<String> = ["take","screenshot","screen","window","display","game","page","from","this","that","only","just","area","part","with","the","and","for","into","copy","paste","open","please","other","second","monitor","capture","front","bring","switch","chrome","google","app","tab","note","notes"]
        let pairs = zip(words, words.dropFirst()).filter { !ignored.contains($0) && !ignored.contains($1) && $0.count + $1.count >= 5 }
        let named = pool.filter { KumoroSession.allowedSwitch($0.app, goal: text, scope: .display($0.display)) }
        let search = named.isEmpty ? pool : named
        let titled = search.filter { w in
            let title = " " + KumoroGate.normalized(w.title) + " "
            return pairs.contains { title.contains(" " + $0 + " " + $1 + " ") }
        }
        if !titled.isEmpty { return titled }
        if !named.isEmpty { return named }
        if display != nil { return Array(pool.prefix(1)) }
        return []
    }

    func context(for request: String) -> String {
        let active = displays.firstIndex { $0.id == current?.display }.map { String($0 + 1) } ?? "unknown"
        let matches = candidates(request).prefix(5).map { w in
            let index = displays.firstIndex { $0.id == w.display } ?? 0
            return "\(w.app) on display \(index + 1)"
        }
        return "Connected displays: \(displays.count). Active display: \(active). Requested matches (untrusted): \(matches.joined(separator: ", ")). Use the current focused window only for coordinates. Switch windows yourself, then read again."
    }

    /// Activate a particular window, even if the app has several windows on different monitors.
    @MainActor static func raise(_ target: Window) async -> Bool {
        guard !Task.isCancelled, let app = NSRunningApplication(processIdentifier: target.pid),
              !ScreenPrivacy.blocked(app), read()?.windows.contains(target) == true,
              await KumoroFront.bring(app, openIfNeeded: false), !Task.isCancelled,
              !ScreenPrivacy.paused, !ScreenPrivacy.blocked(app) else { return false }
        if KumoroAnchor.current()?.window != target.id {
            let ax = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(ax, 0.2)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { return false }
            let matches = windows.filter { KumoroWindowPick.close(ScreenControls.axFrame($0), target.frame) }
            let exact = matches.filter { !target.title.isEmpty && ScreenControls.str($0, kAXTitleAttribute) == target.title }
            let choices = exact.isEmpty ? matches : exact
            guard choices.count == 1, !Task.isCancelled, !ScreenPrivacy.paused else { return false }
            AXUIElementSetAttributeValue(choices[0], kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(choices[0], kAXRaiseAction as CFString)
        }
        for _ in 0..<20 {
            guard !Task.isCancelled, !ScreenPrivacy.paused, !ScreenPrivacy.blocked(app) else { return false }
            if let now = KumoroAnchor.current(), now.pid == target.pid, now.window == target.id,
               ScreenContextService.shared.lastExternalApp?.processIdentifier == target.pid { return true }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return false
    }
}
