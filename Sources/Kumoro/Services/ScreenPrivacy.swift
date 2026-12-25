import AppKit
import ApplicationServices
import ScreenCaptureKit

/// One policy for every display and window read, including the live feed.
/// Include known processes so a new app cannot appear between enumeration and capture.
enum ScreenPrivacy {
    static let defaultsKey = "screen.excludedBundleIDs"
    static let notice = "Screen assistance paused for a private app."
    static var exclusions: Set<String> {
        parse(UserDefaults.standard.string(forKey: defaultsKey) ?? "")
    }

    static func parse(_ text: String) -> Set<String> {
        Set(text.lowercased().split { $0.isWhitespace || $0 == "," }.map(String.init))
    }

    static func blocked(id: String?, name: String?, extra: Set<String>) -> Bool {
        let key = (id ?? "").lowercased()
        let label = (name ?? "").lowercased()
        return key == "com.citrix" || key.hasPrefix("com.citrix.") || key.hasPrefix("citrix.") ||
            label.hasPrefix("citrix ") || label == "citrix" || extra.contains(key)
    }

    static func blocked(_ app: NSRunningApplication) -> Bool {
        blocked(id: app.bundleIdentifier, name: app.localizedName, extra: exclusions)
    }

    static func permitted(pid: pid_t) -> Bool {
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return !blocked(app)
    }

    static func permitted(_ element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success && permitted(pid: pid)
    }

    static func permitted(_ app: SCRunningApplication?, extra: Set<String>) -> Bool {
        guard let app, !app.bundleIdentifier.isEmpty || !app.applicationName.isEmpty else { return false }
        return !blocked(id: app.bundleIdentifier, name: app.applicationName, extra: extra)
    }

    /// Tests only: a fixed answer, so results don't depend on which app happens to be in front.
    @MainActor static var pausedForTests: Bool?

    static var locked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true || session["kCGSSessionOnConsoleKey"] as? Bool == false
    }

    @MainActor static var paused: Bool {
        if let pausedForTests { return pausedForTests }
        if locked { return true }
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != Bundle.main.bundleIdentifier {
            return blocked(front)
        }
        return ScreenContextService.shared.externalIsPrivate
    }

    /// A filtered image may expose a window *behind* a private window.
    /// Never send a mouse press to the private window covering that location.
    @MainActor static func allowsPress(at point: CGPoint) -> Bool {
        guard !paused else { return false }
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
           let hit, !permitted(hit) { return false }
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]] else { return false }
        for w in windows {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
                  CGRect(x: x, y: y, width: width, height: height).contains(point) else { continue }
            if let app = NSRunningApplication(processIdentifier: pid), blocked(app) { return false }
            if w[kCGWindowLayer as String] as? Int == 0 { return true }
        }
        return true
    }

    @MainActor static func allows(_ type: CGEventType, at point: CGPoint) -> Bool {
        switch type {
        case .leftMouseUp, .rightMouseUp, .otherMouseUp, .keyUp: return true
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: return allowsPress(at: point)
        default: return !paused
        }
    }

    static func displayFilter(_ display: SCDisplay, content: SCShareableContent,
                              keep: [CGWindowID] = []) throws -> SCContentFilter {
        let extra = exclusions
        let me = ProcessInfo.processInfo.processIdentifier
        let apps = content.applications.filter { $0.processID != me && permitted($0, extra: extra) }
        guard !apps.isEmpty else { throw CaptureError.noDisplay }
        // Only an annotation window belonging to this process may be added back.
        let overlays = content.windows.filter { keep.contains($0.windowID) && $0.owningApplication?.processID == me }
        return SCContentFilter(display: display, including: apps, exceptingWindows: overlays)
    }
}
