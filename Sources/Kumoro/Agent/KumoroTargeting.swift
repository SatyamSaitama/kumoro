import AppKit
import ApplicationServices

/// Why Kumoro won't send input right now. Each case names one condition, so a failed
/// check says what to fix instead of a catch-all "click the game".
enum KumoroFocusProblem: Error, Equatable {
    case noFrontApp
    case privateApp
    case noWindow(String)
    case ambiguous(String)
    case mismatch(String)
    case outsideScope(String)
    case otherWindow(String)

    var message: String {
        switch self {
        case .noFrontApp: "No app is in front to receive input."
        case .privateApp: "The app in front is private or screen sharing is paused."
        case .noWindow(let app): "\(app) has no visible window that can receive input."
        case .ambiguous(let app): "\(app) has more than one window matching the focused window, so Kumoro can’t tell which one has focus."
        case .mismatch(let app): "The focused \(app) window doesn’t match any window Kumoro can capture."
        case .outsideScope(let app): "The focused \(app) window is outside the shared screen."
        case .otherWindow(let app): "Another \(app) window has focus, not the shared one."
        }
    }
}

/// Picks the window that really has keyboard focus out of the on-screen window list.
///
/// Chromium and other apps put small helper surfaces (a 66 × 20 status bubble in the Mavis
/// test) ahead of their real window in stacking order. Those must never become the capture
/// or input target. When Accessibility reports the focused window, the pick must match it
/// uniquely; a dialog stacked over it still wins, because that is where keys go.
enum KumoroWindowPick {
    /// Surfaces smaller than this cannot hold a dialog, a document or a game.
    static let minimum = CGSize(width: 32, height: 24)
    /// Small floating helper overlays (status bubbles, tooltips, pills) must not displace a larger focused window.
    static let tinyOverlayMax = CGSize(width: 120, height: 60)
    /// Accessibility and the window server round differently; allow a few points.
    static let tolerance: CGFloat = 3

    /// Non-content surface selection diagnostics (bounds and counts only, never titles).
    struct SurfaceDiagnostic: Equatable, Sendable {
        var chosenBounds: CGRect?
        var focusedBounds: CGRect?
        var candidateCount: Int
        var rejectedTinyOverlayCount: Int
        var scale: CGFloat
        var scope: String
        var outcome: String
    }

    static func rect(_ w: [String: Any]) -> CGRect? {
        guard let b = w[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: b)
    }

    static func isTinyOverlay(_ candidate: CGRect, over matched: CGRect) -> Bool {
        let candidateArea = candidate.width * candidate.height
        let matchedArea = max(1, matched.width * matched.height)
        return candidate.width <= tinyOverlayMax.width
            && candidate.height <= tinyOverlayMax.height
            && candidateArea < matchedArea * 0.05
    }

    /// Ordinary, visible windows of `pid`, front to back.
    static func candidates(_ windows: [[String: Any]], pid: pid_t) -> [[String: Any]] {
        windows.filter { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let r = rect(w) else { return false }
            return r.width >= minimum.width && r.height >= minimum.height
        }
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance &&
            abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    static func diagnose(_ windows: [[String: Any]], pid: pid_t, focused: CGRect?,
                         app: String = "The app", scope: String = "display", scale: CGFloat = 1)
        -> (result: Result<[String: Any], KumoroFocusProblem>, diagnostic: SurfaceDiagnostic) {
        let real = candidates(windows, pid: pid)
        let rawTiny = windows.filter { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let r = rect(w) else { return false }
            return r.width < minimum.width || r.height < minimum.height
        }.count
        let result = choose(windows, pid: pid, focused: focused, app: app)
        switch result {
        case .success(let picked):
            return (.success(picked), SurfaceDiagnostic(chosenBounds: rect(picked), focusedBounds: focused,
                                                        candidateCount: real.count, rejectedTinyOverlayCount: rawTiny,
                                                        scale: scale, scope: scope, outcome: "matched"))
        case .failure(let problem):
            return (.failure(problem), SurfaceDiagnostic(chosenBounds: nil, focusedBounds: focused,
                                                         candidateCount: real.count, rejectedTinyOverlayCount: rawTiny,
                                                         scale: scale, scope: scope, outcome: String(describing: problem)))
        }
    }

    /// `focused` is the Accessibility frame of the app's focused window (global, top-left origin), when known.
    static func choose(_ windows: [[String: Any]], pid: pid_t, focused: CGRect?, app: String = "The app")
        -> Result<[String: Any], KumoroFocusProblem> {
        let real = candidates(windows, pid: pid)
        guard let front = real.first, let frontRect = rect(front) else { return .failure(.noWindow(app)) }
        guard let focused, focused.width >= minimum.width, focused.height >= minimum.height else {
            return .success(front)
        }
        let matches = real.filter { rect($0).map { close($0, focused) } ?? false }
        // Same-sized windows (two maximized browser windows): the app's frontmost one has the focus.
        if matches.count > 1 {
            let number = { (w: [String: Any]) in (w[kCGWindowNumber as String] as? NSNumber)?.intValue }
            guard let first = matches.first, let id = number(first), id == number(front) else { return .failure(.ambiguous(app)) }
            return .success(front)
        }
        if let match = matches.first, let matchRect = rect(match) {
            // A tiny floating helper overlay over a larger matched window never displaces the focused window.
            if !close(frontRect, matchRect) && isTinyOverlay(frontRect, over: matchRect) {
                return .success(match)
            }
            // The match itself, or a genuine dialog/sheet stacked over it. An unrelated window
            // in front (elsewhere on screen) doesn't have the focus.
            return .success(frontRect.intersects(matchRect) ? front : match)
        }
        // Nothing matches exactly: accept the front window only if it overlaps focus (a sheet
        // mid-animation) and is not a tiny overlay bubble. Otherwise capture and input could diverge.
        if frontRect.intersects(focused) && !isTinyOverlay(frontRect, over: focused) {
            return .success(front)
        }
        return .failure(.mismatch(app))
    }

    /// The Accessibility frame of `pid`'s focused window. Short timeout: this runs before each input.
    @MainActor static func focusedFrame(_ pid: pid_t) -> (frame: CGRect, title: String)? {
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.08)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let win = value as! AXUIElement
        let frame = ScreenControls.axFrame(win)
        guard frame.width > 0, frame.height > 0 else { return nil }
        return (frame, ScreenControls.str(win, kAXTitleAttribute) ?? "")
    }

    /// The focused window of `pid` from the live window list.
    @MainActor static func current(pid: pid_t, app: String) -> Result<(window: [String: Any], title: String), KumoroFocusProblem> {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return .failure(.noWindow(app)) }
        let ax = focusedFrame(pid)
        return choose(list, pid: pid, focused: ax?.frame, app: app).map { ($0, ax?.title ?? "") }
    }
}

/// Where a screen reading was taken: the app, the focused window and the moment. Every input
/// is checked against the anchor of the reading it was planned from.
struct KumoroAnchor: Equatable {
    var pid: pid_t
    var app: String
    var window: CGWindowID?
    var title: String
    var at: TimeInterval

    /// Why input planned on `self` must not go to `now`, or nil when it still applies.
    /// `strict` also compares the window title: the user switched tabs or the page navigated.
    func drift(to now: KumoroAnchor?, strict: Bool) -> String? {
        guard let now else { return "Kumoro can’t confirm which window has focus." }
        if now.pid != pid { return "The active app changed from \(app) to \(now.app) since Kumoro looked." }
        if let window, let other = now.window, other != window {
            return "A different \(app) window or dialog is in front since Kumoro looked."
        }
        if strict, !title.isEmpty, !now.title.isEmpty, title != now.title {
            return "The \(app) window changed (another tab or page) since Kumoro looked."
        }
        return nil
    }

    /// Still the same edit? Before the first keystroke any title change means another tab or page. After it, the page
    /// may retitle itself because of the edit ("Edited", unread counts, a "Verified" status), so only the app and window
    /// must hold; callers check the page address separately.
    static func sameEdit(_ original: KumoroAnchor?, now: KumoroAnchor?, dispatched: Bool) -> Bool {
        guard let original else { return true }
        return original.drift(to: now, strict: !dispatched) == nil
    }

    @MainActor static func current(at t: TimeInterval = ProcessInfo.processInfo.systemUptime) -> KumoroAnchor? {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid(),
              let name = front.localizedName else { return nil }
        let picked = try? KumoroWindowPick.current(pid: front.processIdentifier, app: name).get()
        return KumoroAnchor(pid: front.processIdentifier, app: name,
                             window: picked?.window[kCGWindowNumber as String] as? CGWindowID,
                             title: picked?.title ?? "", at: t)
    }
}
