import AppKit
import SwiftUI

/// Borderless panel that can take keyboard focus without activating the app,
/// so the app you were using stays frontmost (and "front window" capture still means that app).
final class KeyablePanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

// MARK: - Top-edge home panel

/// The notch silhouette: concave flares where it meets the top edge, rounded bottom corners.
struct NotchShape: Shape {
    var flare: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(flare, bottom) }
        set { flare = newValue.first; bottom = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let f = min(flare, r.width / 4), b = min(bottom, r.height / 2, (r.width - 2 * f) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + f, y: r.minY + f), control: CGPoint(x: r.minX + f, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + f, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + f + b, y: r.maxY), control: CGPoint(x: r.minX + f, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - f - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - f, y: r.maxY - b), control: CGPoint(x: r.maxX - f, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - f, y: r.minY + f))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - f, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Is the app in front showing a full-screen window (a movie, game, presentation or full-screen Space)?
enum FullScreenDetector {
    @MainActor static func frontAppIsFullScreen() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return false }
        // Native full screen (videos, Stremio, Keynote…): the window says so. On notched Macs its frame sits below
        // the notch strip, same as a maximized window, so geometry alone can't tell.
        if AXIsProcessTrusted() {
            let ax = AXUIElementCreateApplication(front.processIdentifier)
            var win: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win) == .success, let win {
                var fs: CFTypeRef?
                if AXUIElementCopyAttributeValue(win as! AXUIElement, "AXFullScreen" as CFString, &fs) == .success,
                   (fs as? Bool) == true { return true }
            }
        }
        let pid = Int(front.processIdentifier)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let screens = NSScreen.screens.map(\.frame.size)
        for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat], let width = b["Width"], let height = b["Height"],
                  (b["Y"] ?? 1) <= 0 else { continue }
            // Covers a whole display including the menu-bar strip.
            if screens.contains(where: { width >= $0.width - 1 && height >= $0.height - 1 }) { return true }
        }
        return false
    }
}

/// Where the camera notch is, so the island can hug it like the Dynamic Island.
struct NotchGeometry: Equatable {
    var hasNotch: Bool
    var width: CGFloat
    var height: CGFloat

    @MainActor static func of(_ s: NSScreen) -> NotchGeometry {
        let top = s.safeAreaInsets.top
        if top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            return NotchGeometry(hasNotch: true, width: s.frame.width - l.width - r.width, height: top)
        }
        return NotchGeometry(hasNotch: false, width: 0, height: max(24, s.frame.maxY - s.visibleFrame.maxY))
    }

    /// Room on each side of the notch for status (voice, agent icons).
    static let ear: CGFloat = 76
    /// The small ear that shows just the eye when the pointer comes near.
    static let revealEar: CGFloat = 34
}

/// When the pointer is "near" the notch: within `reach` points of it (AppKit screen coordinates).
enum NotchProximity {
    static let reach: CGFloat = 40

    /// The notch (or the menu-bar pill) on `screenFrame`: centered on the top edge.
    static func rect(screenFrame f: CGRect, notch: NotchGeometry, pillWidth: CGFloat = 150) -> CGRect {
        let w = notch.hasNotch ? notch.width : pillWidth
        return CGRect(x: f.midX - w / 2, y: f.maxY - notch.height, width: w, height: notch.height)
    }

    /// Distance from `p` to the nearest point of `r` (0 inside).
    static func distance(_ p: CGPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    static func isNear(_ p: CGPoint, _ r: CGRect, reach: CGFloat = reach) -> Bool { distance(p, to: r) <= reach }
}

@MainActor @Observable
final class HomePanelModel {
    enum Mode { case collapsed, message, peek, expanded }
    var mode: Mode = .collapsed
    /// The physical notch (or, without one, the menu bar strip) the island grows out of.
    var notch = NotchGeometry(hasNotch: false, width: 0, height: 24)
    var expanded: Bool { mode == .expanded }
    /// Bumped to ask the composer to take focus ("Type…").
    var focusComposer = 0
    /// The pointer is near the notch: the eye peeks out of a small leading ear.
    var revealed = false
    /// Something is being dragged over the notch.
    var dropTargeted = false
    /// The notch is being held down to talk.
    var holding = false
}

@MainActor
final class HomePanelController {
    let model = HomePanelModel()
    private var panel: KeyablePanel?
    private var outsideClickMonitor: Any?
    private var hoverWork: DispatchWorkItem?
    private var proximityMonitors: [Any] = []
    private var unrevealWork: DispatchWorkItem?
    private var lastScrollOpen = Date.distantPast
    private var pressedAt: Date?
    private var holdWork: DispatchWorkItem?
    static let holdAfter = 0.35

    @MainActor static var notch: NotchGeometry { NotchGeometry.of(NSScreen.screens.first ?? NSScreen.main!) }
    /// The window around the resting island (the visible shape inside is narrower when idle).
    @MainActor static var collapsedSize: NSSize {
        let n = notch
        return n.hasNotch ? NSSize(width: n.width + NotchGeometry.ear * 2 + 16, height: n.height) : NSSize(width: 276, height: n.height)
    }
    /// Taller when there's a problem to fix or something at a glance to show.
    @MainActor static var peekSize: NSSize {
        let app = AppState.shared
        let issues = min(PeekView.maxIssues, app.healthIssues.count)
        let glance = PeekView.glanceRows(app)
        let extra = (issues > 0 ? 10 + issues * 30 : 0) + (glance > 0 ? 8 + glance * 18 : 0)
        return NSSize(width: 400, height: CGFloat(250 + extra) + notch.height)
    }
    /// A coding agent's red message dropping out of the notch.
    @MainActor static var messageSize: NSSize {
        let n = notch
        if let q = AppState.shared.pendingQuestion {
            // Title, the command, a warning if it's serious, and the buttons.
            let h = n.height + 88 + (q.detail.isEmpty ? 0 : 34) + (q.warning == nil ? 0 : 22)
            return NSSize(width: max(460, n.width + 270), height: h)
        }
        return NSSize(width: max(380, n.width + 190), height: n.height + 62)
    }
    @MainActor static var expandedSize: NSSize {
        let s = AppState.shared.settings
        return NSSize(width: min(1600, max(640, s.homeWidth)), height: min(1100, max(440, s.homeHeight)) + notch.height)
    }

    /// Live resize from the panel's drag handle; the window follows the new size immediately.
    func resized() {
        guard model.mode == .expanded else { return }
        setWindow(for: .expanded)
    }

    func show() {
        if panel == nil { build() }
        position(animated: false)
        panel?.orderFrontRegardless()
    }

    func hide() {
        collapse()
        panel?.orderOut(nil)
    }

    /// Steps aside while another app is full screen; comes back when it isn't. Opening it (hotkey) still works.
    private(set) var suppressed = false
    /// Called twice a second with whether the app in front is full screen. In full screen the island stays out of the
    /// way but isn't gone: pointing at the top-center brings it in, and it shows while it's talking with you or an
    /// agent is waiting for you.
    func setSuppressed(_ s: Bool) {
        if s != suppressed {
            suppressed = s
            AppState.shared.record("island.fullscreen", s ? "on (\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))" : "off")
        }
        updateVisibility()
    }

    private var shownInFullScreen = true

    /// Shows or hides the panel for the full-screen rule above (a no-op outside full screen).
    func updateVisibility() {
        guard let panel, AppState.shared.settings.homePanelEnabled else { return }
        let app = AppState.shared
        let attention = app.voiceState != .idle || app.conversationActive || app.ringingAlarm != nil || app.notchMessage != nil
        let show = !suppressed || model.revealed || model.mode != .collapsed || model.holding || attention
        guard show != shownInFullScreen || show != panel.isVisible else { return }
        shownInFullScreen = show
        if show {
            guard !panel.isVisible || panel.alphaValue < 1 else { return }   // already up (opened by the hotkey)
            panel.alphaValue = 0
            position(animated: false)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        } else {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 }) { [weak self] in
                guard let self, !self.shownInFullScreen else { return }
                panel.orderOut(nil)
            }
        }
    }

    private func build() {
        let p = KeyablePanel(contentRect: NSRect(origin: .zero, size: Self.collapsedSize),
                             styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                             backing: .buffered, defer: false)
        let custom = UserDefaults.standard.integer(forKey: "islandLevel")
        p.level = NSWindow.Level(rawValue: custom != 0 ? custom : NSWindow.Level.mainMenu.rawValue + 3)   // over the menu bar, like the notch itself
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false   // a window shadow draws a rim that gives the island away; SwiftUI shades the open panel
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.setAccessibilityLabel("Kumoro home panel")
        p.onCancel = { [weak self] in self?.collapse() }
        let host = FirstMouseHostingView(rootView: HomePanelView(model: model, controller: self))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        applySharing()
        watchPointer()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.position(animated: false) }
        }
    }

    func applySharing() {
        panel?.sharingType = AppState.shared.settings.showInScreenRecordings ? .readOnly : .none
    }

    /// The screen to use: the one with the mouse when opening, else the menu-bar screen.
    private var screen: NSScreen {
        if model.mode == .peek || model.mode == .expanded, let s = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) { return s }
        return NSScreen.screens.first ?? NSScreen.main!
    }

    static func size(for mode: HomePanelModel.Mode) -> NSSize {
        switch mode {
        case .collapsed: collapsedSize
        case .message: messageSize
        case .peek: peekSize
        case .expanded: expandedSize
        }
    }

    /// Places the (transparent) window; the visible shape inside animates on its own.
    private func setWindow(for mode: HomePanelModel.Mode) {
        guard let panel else { return }
        let s = screen
        model.notch = NotchGeometry.of(s)
        let size = Self.size(for: mode)
        let top = s.frame.maxY   // flush with the top edge, around the notch
        panel.setFrame(NSRect(x: s.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    private func position(animated: Bool) { setWindow(for: model.mode) }

    private var spring: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.38, dampingFraction: 0.84)
    }

    /// Grow: window first (invisible), then spring the shape. Shrink: spring the shape, then the window.
    private func transition(to mode: HomePanelModel.Mode) {
        let from = model.mode
        guard from != mode else { return }
        let growing = Self.size(for: mode).height >= Self.size(for: from).height
        if growing { setWindow(for: mode) }
        withAnimation(spring, completionCriteria: .logicallyComplete) {
            model.mode = mode
        } completion: { [weak self] in
            guard let self, self.model.mode == mode, !growing else { return }
            self.setWindow(for: mode)
        }
    }

    func expand(focusComposer: Bool = false) {
        if panel == nil { build() }
        panel?.alphaValue = 1
        hoverWork?.cancel()
        if focusComposer { model.focusComposer += 1 }
        AppState.shared.greetIfFirstOpenToday()
        AppState.shared.resultsSeenAt = Date()
        AppState.shared.markMessagesSeen()
        transition(to: .expanded)
        panel?.orderFrontRegardless()
        panel?.makeKey()
        if outsideClickMonitor == nil {
            // Clicks in other apps collapse the panel. Mouse monitoring doesn't require Accessibility.
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.collapse() }
            }
        }
    }

    private var messageWork: DispatchWorkItem?

    /// The red message drops down for a few seconds (longer while you hover it), then tucks back into the badge.
    /// Never over the open panel or the peek.
    func showMessage() {
        if panel == nil { build() }
        guard model.mode == .collapsed || model.mode == .message else { return }
        if model.mode == .message { setWindow(for: .message) }        // a question can be taller than the message it replaces
        else { transition(to: .message) }
        // A question stays until it's answered; something else waiting on you stays up longer than a plain "done".
        if AppState.shared.pendingQuestion != nil { messageWork?.cancel() }
        else { scheduleMessageTuck(after: AppState.shared.notchMessage?.kind == .needsYou ? 11 : 7) }
    }

    /// Folds the message away (the question was answered).
    func tuckMessage() {
        messageWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.mode == .message, AppState.shared.pendingQuestion == nil else { return }
            self.transition(to: .collapsed)
        }
        messageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func scheduleMessageTuck(after seconds: Double) {
        guard AppState.shared.pendingQuestion == nil else { return }
        messageWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.mode == .message else { return }
            self.transition(to: .collapsed)
        }
        messageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Clicked the message: open Kumoro on it (that counts as seen).
    func openMessage() {
        messageWork?.cancel()
        let app = AppState.shared
        app.openNotchMessage(app.notchMessage)
        if case .file? = app.notchMessage?.target {
            app.markMessagesSeen()   // the file opened in its own app
            transition(to: .collapsed)
        } else {
            expand()
        }
    }

    func collapse() {
        hoverWork?.cancel()
        guard model.mode != .collapsed else { return }
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
        panel?.resignKey()
        if AppState.shared.settings.homePanelEnabled {
            transition(to: .collapsed)
            // A question is still waiting: bring it back out of the notch.
            if AppState.shared.pendingQuestion != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showMessage() } }
        } else {
            model.mode = .collapsed
            panel?.orderOut(nil)
        }
    }

    func toggle() {
        if model.mode == .expanded && panel?.isKeyWindow == true { collapse() } else { expand(focusComposer: true) }
    }

    /// Pointer near the notch → the eye peeks out; away for 0.4 s → it tucks back in. Also: scrolling down on the
    /// notch opens the peek (up closes it). Mouse monitors don't need Accessibility.
    private func watchPointer() {
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved(NSEvent.mouseLocation) } }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: moved) { proximityMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { e in moved(e); return e }) {
            proximityMonitors.append(l)
        }
        // Press and hold the collapsed island to talk; a short press is a click. Done here rather than with a SwiftUI
        // gesture: a non-activating panel's first mouse-down doesn't reliably reach SwiftUI when another window is key.
        if let press = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp], handler: { [weak self] e in
            MainActor.assumeIsolated { self?.pressEvent(e) } ?? false ? nil : e
        }) { proximityMonitors.append(press) }
        if let sc = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.scrolled(e) } ?? false ? nil : e
        }) { proximityMonitors.append(sc) }
    }

    private var lastHoverFeedback = Date.distantPast

    private func pointerMoved(_ p: NSPoint) {
        // Hidden for a full-screen app still counts: pointing at the notch is how you bring it back.
        guard panel != nil, AppState.shared.settings.homePanelEnabled else { return }
        let s = NSScreen.screens.first ?? NSScreen.main!
        let near = model.mode == .collapsed && NotchProximity.isNear(p, NotchProximity.rect(screenFrame: s.frame, notch: NotchGeometry.of(s)))
        if near {
            unrevealWork?.cancel()
            if !model.revealed {
                withAnimation(spring) { model.revealed = true }
                updateVisibility()
                AppState.shared.lastEventAt = Date()   // being looked at wakes it up
                hoverFeedback()
            }
        } else if model.revealed, unrevealWork == nil || unrevealWork!.isCancelled {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                withAnimation(self.spring) { self.model.revealed = false }
                self.unrevealWork = nil
                self.updateVisibility()
            }
            unrevealWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
    }

    /// A small "I see you" when the pointer arrives: the eye blinks and the trackpad ticks. At most every 3 s, so
    /// passing by on the way to the menu bar doesn't buzz.
    private func hoverFeedback() {
        guard Date().timeIntervalSince(lastHoverFeedback) > 3 else { return }
        lastHoverFeedback = Date()
        AppState.shared.eyeBlinkAt = Date()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// True when the event was a press on the collapsed island (and is handled here).
    private func pressEvent(_ e: NSEvent) -> Bool {
        if e.type == .leftMouseDown, e.window === panel, model.mode == .message {
            if AppState.shared.pendingQuestion != nil { return false }   // its buttons handle the click
            openMessage()   // the whole message is one button
            return true
        }
        if e.type == .leftMouseDown {
            guard e.window === panel, model.mode == .collapsed else { return false }
            pressedAt = Date()
            hoverWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.pressedAt != nil else { return }
                withAnimation(self.spring) { self.model.holding = true }
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                AppState.shared.holdNotchToTalk(true)
            }
            holdWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdAfter, execute: work)
            return true
        }
        guard let start = pressedAt else { return false }   // a mouse-up that isn't ours
        pressedAt = nil
        holdWork?.cancel()
        holdWork = nil
        AppState.shared.record("notch.press", "ms=\(Int(Date().timeIntervalSince(start) * 1000)) holding=\(model.holding)")
        if model.holding {
            withAnimation(spring) { model.holding = false }
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            AppState.shared.holdNotchToTalk(false)
        } else {
            expand(focusComposer: true)
        }
        return true
    }

    /// True when the scroll was ours (on the island) and used.
    private func scrolled(_ e: NSEvent) -> Bool {
        guard e.window === panel, model.mode != .expanded, abs(e.scrollingDeltaY) > 2 else { return false }
        guard Date().timeIntervalSince(lastScrollOpen) > 0.5 else { return true }   // one gesture, one step
        lastScrollOpen = Date()
        // Fingers moving down, whichever way "natural scrolling" is set.
        let down = (e.isDirectionInvertedFromDevice ? e.scrollingDeltaY : -e.scrollingDeltaY) > 0
        if down, model.mode == .collapsed || model.mode == .message { hoverWork?.cancel(); messageWork?.cancel(); transition(to: .peek) }
        else if !down, model.mode == .peek || model.mode == .message { messageWork?.cancel(); transition(to: .collapsed) }   // flick it away
        return true
    }

    /// Quick peek: hovering the capsule briefly shows agent status and latest files without taking focus.
    func hover(_ inside: Bool) {
        if model.mode == .message {
            // Reading it: stay. Moved away: tuck in shortly (never while a question is waiting).
            if inside { messageWork?.cancel() } else { scheduleMessageTuck(after: 1.5) }
            return
        }
        guard AppState.shared.settings.quickPeekOnHover else { return }
        hoverWork?.cancel()
        if inside && model.mode == .collapsed && !model.holding {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.model.mode == .collapsed else { return }
                self.transition(to: .peek)
            }
            hoverWork = work
            // The eye peeks out the moment the pointer comes near; the peek waits for a real hover (and a press cancels it).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        } else if !inside && model.mode == .peek {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.model.mode == .peek else { return }
                self.transition(to: .collapsed)
            }
            hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
}

// MARK: - Generic hosted window

@MainActor
final class HostedWindowController<Content: View>: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let make: () -> Content
    private let title: String
    private let size: NSSize
    private let autosave: String
    var onClose: (() -> Void)?

    init(title: String, size: NSSize, autosave: String, content: @escaping () -> Content) {
        self.title = title; self.size = size; self.autosave = autosave; self.make = content
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = title
            if autosave == "KumoroWindow" {
                w.titleVisibility = .hidden
                w.titlebarAppearsTransparent = true
                w.titlebarSeparatorStyle = .none
                w.isMovableByWindowBackground = true
            }
            w.isReleasedWhenClosed = false
            let host = NSHostingController(rootView: make())
            host.sizingOptions = [.minSize]  // window can't shrink below what SwiftUI needs (prevents clipping)
            w.contentViewController = host
            w.setContentSize(size)
            w.center()
            w.setFrameAutosaveName(autosave)
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    /// Closes without firing onClose (the owner already handled it).
    func close() {
        let handler = onClose
        onClose = nil
        window?.close()
        onClose = handler
    }
}

// MARK: - Capture indicator

/// Visible "reading your screen" indicator shown for the whole capture + text-recognition step.
@MainActor
enum CaptureIndicator {
    private static var panel: NSPanel?

    static func show() {
        let s = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let size = NSSize(width: 230, height: 34)
        let p = panel ?? {
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView:
                HStack(spacing: 8) {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                    Text("Reading screen — not sent yet").font(.callout.weight(.medium))
                }
                .padding(.horizontal, 12).frame(width: size.width, height: size.height)
                .background(.regularMaterial, in: Capsule())
                .accessibilityElement(children: .combine)
            )
            return p
        }()
        panel = p
        p.setFrameOrigin(NSPoint(x: s.visibleFrame.maxX - size.width - 16, y: s.visibleFrame.maxY - size.height - 12))
        p.orderFrontRegardless()
    }

    static func hide() { panel?.orderOut(nil) }
}

// MARK: - Region selection

@MainActor
enum RegionSelector {
    private static var panels: [NSPanel] = []

    /// Lets the user drag a rectangle on any display. Returns the screen and a top-left-origin rect in points.
    static func select() async -> (NSScreen, CGRect)? {
        AppState.shared.banner = nil
        return await withCheckedContinuation { continuation in
          MainActor.assumeIsolated {
            var finished = false
            @MainActor func finish(_ result: (NSScreen, CGRect)?) {
                guard !finished else { return }
                finished = true
                panels.forEach { $0.orderOut(nil) }
                panels = []
                // Let the overlay leave the screen before capturing.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { continuation.resume(returning: result) }
            }
            for screen in NSScreen.screens {
                let p = KeyablePanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
                p.level = .screenSaver
                p.isOpaque = false
                p.backgroundColor = .clear
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.onCancel = { finish(nil) }
                p.contentView = NSHostingView(rootView: RegionSelectView(
                    onDone: { rect in finish(rect.map { (screen, $0) }) }))
                p.setFrame(screen.frame, display: true)
                p.orderFrontRegardless()
                panels.append(p)
            }
            let key = panels.first { $0.screen == NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } } ?? panels.first
            key?.makeKey()
          }
        }
    }
}

struct RegionSelectView: View {
    var onDone: (CGRect?) -> Void
    @State private var start: CGPoint?
    @State private var current: CGPoint?

    private var rect: CGRect? {
        guard let start, let current else { return nil }
        return CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                      width: abs(start.x - current.x), height: abs(start.y - current.y))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
            if let rect {
                Rectangle().fill(Color.white.opacity(0.08))
                    .overlay(Rectangle().strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
            HStack(spacing: 10) {
                Image(systemName: "rectangle.dashed")
                Text("Drag to select a region to ask about · Esc to cancel")
                Button("Cancel") { onDone(nil) }.keyboardShortcut(.cancelAction)
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 60)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .local)
            .onChanged { v in
                if start == nil { start = v.startLocation }
                current = v.location
            }
            .onEnded { _ in
                if let r = rect, r.width > 8, r.height > 8 { onDone(r) } else { start = nil; current = nil }
            })
        .onHover { inside in if inside { NSCursor.crosshair.push() } else { NSCursor.pop() } }
        .ignoresSafeArea()
    }
}

/// The notch is a panel that doesn't take focus, so a click on it would otherwise be used up "waking" it: this lets the
/// first click reach the buttons (Allow / Deny) while another app is in front.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
