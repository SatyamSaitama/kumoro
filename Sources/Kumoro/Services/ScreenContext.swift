import AppKit
import ApplicationServices
import ScreenCaptureKit
import Vision

struct WindowChoice: Identifiable, Hashable {
    var id: CGWindowID
    var appName: String
    var title: String
    var label: String { title.isEmpty ? appName : "\(appName) — \(title)" }
}

enum CaptureError: LocalizedError {
    case noFrontWindow, noDisplay, windowGone, failed(String)
    /// The screen moved under the reading (a popup, an autocomplete bubble, a switch): reading again may work.
    case changed(String)
    var errorDescription: String? {
        switch self {
        case .noFrontWindow: "Couldn’t find a window for the app you were using. Try choosing a window from the list."
        case .noDisplay: "Couldn’t find that display."
        case .windowGone: "That window is no longer on screen."
        case .failed(let m): "Screen capture failed: \(m)"
        case .changed(let m): "The screen changed while Kumoro read it: \(m)"
        }
    }
}

/// Screen/window capture and selected-text reading. Every entry point is user-initiated;
/// nothing here polls or runs in the background.
@MainActor
final class ScreenContextService {
    static let shared = ScreenContextService()

    /// The last non-Companion app the user activated — "the window you were looking at".
    private var external: NSRunningApplication?
    var externalIsPrivate: Bool {
        guard let external, !external.isTerminated else { return false }
        return ScreenPrivacy.blocked(external)
    }
    var lastExternalApp: NSRunningApplication? {
        guard let external, !external.isTerminated, !externalIsPrivate else { return nil }
        return external
    }

    private init() {
        external = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated {
                ScreenContextService.shared.external = app
                if ScreenPrivacy.blocked(app) { AppState.shared.pauseScreenAssistance() }
            }
        }
    }

    func windows() async throws -> [WindowChoice] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let me = Bundle.main.bundleIdentifier
        return content.windows
            .filter { $0.windowLayer == 0 && $0.frame.width > 80 && $0.frame.height > 60
                && $0.owningApplication?.bundleIdentifier != me && ScreenPrivacy.permitted($0.owningApplication, extra: ScreenPrivacy.exclusions) }
            .map { WindowChoice(id: $0.windowID, appName: $0.owningApplication?.applicationName ?? "App", title: $0.title ?? "") }
            .sorted { $0.label < $1.label }
    }

    func frontWindowChoice() async throws -> WindowChoice {
        guard let pid = lastExternalApp?.processIdentifier else { throw CaptureError.noFrontWindow }
        // The app's focused window, matched to Accessibility; helper surfaces ahead of it are skipped.
        guard let entry = try? await MainActor.run(body: { try KumoroWindowPick.current(pid: pid, app: "").get().window }),
              let wid = entry[kCGWindowNumber as String] as? CGWindowID else { throw CaptureError.noFrontWindow }
        let all = try await windows()
        guard lastExternalApp?.processIdentifier == pid, let window = all.first(where: { $0.id == wid }) else {
            throw CaptureError.noFrontWindow
        }
        return window
    }

    /// A window's frame in global screen points (AppKit: bottom-left origin), for mapping pixels in its picture back to the screen.
    func windowFrame(_ id: CGWindowID) async -> CGRect? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let w = content.windows.first(where: { $0.windowID == id }), ScreenPrivacy.permitted(w.owningApplication, extra: ScreenPrivacy.exclusions) else { return nil }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: w.frame.minX, y: mainHeight - w.frame.maxY, width: w.frame.width, height: w.frame.height)
    }

    func captureWindow(_ id: CGWindowID) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let w = content.windows.first(where: { $0.windowID == id }), ScreenPrivacy.permitted(w.owningApplication, extra: ScreenPrivacy.exclusions) else { throw CaptureError.windowGone }
        guard !ScreenPrivacy.paused else { throw CaptureError.failed(ScreenPrivacy.notice) }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(w.frame.width * scale)
        config.height = Int(w.frame.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard !ScreenPrivacy.paused, ScreenPrivacy.permitted(w.owningApplication, extra: ScreenPrivacy.exclusions) else { throw CaptureError.windowGone }
        return image
    }

    /// Captures a display, excluding Companion's own windows except `keepWindows` (e.g. the annotation overlay).
    func captureDisplay(_ screen: NSScreen, cropTopLeft: CGRect? = nil, keepWindows: [CGWindowID] = []) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.noDisplay }
        guard !ScreenPrivacy.paused else { throw CaptureError.failed(ScreenPrivacy.notice) }
        let policy = ScreenPrivacy.exclusions
        let filter = try ScreenPrivacy.displayFilter(display, content: content, keep: keepWindows)
        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        config.width = Int(CGFloat(display.width) * scale)
        config.height = Int(CGFloat(display.height) * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard !ScreenPrivacy.paused, policy == ScreenPrivacy.exclusions else { throw CaptureError.failed(ScreenPrivacy.notice) }
        guard let crop = cropTopLeft else { return image }
        let k = CGFloat(image.width) / screen.frame.width
        let px = CGRect(x: crop.minX * k, y: crop.minY * k, width: crop.width * k, height: crop.height * k).integral
        guard let result = image.cropping(to: px) else { throw CaptureError.failed("Invalid capture area.") }
        return result
    }

    /// Reads the selected text in the app the user was using. Requires Accessibility; read-only.
    func selectedText() -> (text: String, app: String)? {
        guard AXIsProcessTrusted(), let app = lastExternalApp else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return nil }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String, !text.isEmpty else { return nil }
        return (text, app.localizedName ?? "App")
    }

    nonisolated static func recognizeText(_ image: CGImage) async -> String {
        await Task.detached(priority: .userInitiated) {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: image).perform([req])
            let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return String(lines.joined(separator: "\n").prefix(40_000))
        }.value
    }

    /// PNG downscaled so its longest side is at most `maxSide` pixels.
    nonisolated static func png(_ image: CGImage, maxSide: CGFloat = 1600) -> Data? {
        let longest = CGFloat(max(image.width, image.height))
        let s = min(1, maxSide / longest)
        let w = Int(CGFloat(image.width) * s), h = Int(CGFloat(image.height) * s)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaled = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
    }
}
