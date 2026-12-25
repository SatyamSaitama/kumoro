import AppKit
import ApplicationServices

/// Brings an app to the front from the background, and says whether it worked. `NSRunningApplication.activate()` is
/// only a request on current macOS: the app in front can turn it down (Kumoro reported "Switched to Chrome" while
/// Chrome stayed behind). Launch Services is allowed to activate an app from the background, and Accessibility can
/// make one frontmost when that's not enough.
@MainActor
enum KumoroFront {
    @discardableResult
    static func bring(_ app: NSRunningApplication, timeout: Duration = .milliseconds(1200), openIfNeeded: Bool = true) async -> Bool {
        guard !Task.isCancelled, !ScreenPrivacy.paused, !ScreenPrivacy.blocked(app) else { return false }
        if isFront(app) { return true }
        // 1. Launch Services: activates it (and opens a window if it has none, like clicking its Dock icon).
        if openIfNeeded, let url = app.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.addsToRecentItems = false
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } else {
            app.activate()
        }
        if await waitFront(app, for: .milliseconds(600)) { return true }
        guard !Task.isCancelled, !ScreenPrivacy.paused, !ScreenPrivacy.blocked(app) else { return false }
        // 2. Accessibility: make it frontmost and raise its main window (also brings its Space forward).
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var window: CFTypeRef?
        if AXUIElementCopyAttributeValue(ax, kAXMainWindowAttribute as CFString, &window) == .success
            || AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &window) == .success,
           let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
            AXUIElementPerformAction(window as! AXUIElement, kAXRaiseAction as CFString)
        }
        return await waitFront(app, for: timeout)
    }

    static func isFront(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private static func waitFront(_ app: NSRunningApplication, for limit: Duration) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: limit)
        while clock.now < end, !Task.isCancelled {
            if isFront(app) { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return isFront(app)
    }
}
