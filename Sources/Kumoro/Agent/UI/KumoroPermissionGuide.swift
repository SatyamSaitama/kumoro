import AppKit
import Observation
import SwiftUI

/// The small card beside System Settings that hands you Kumoro's icon to drag into the Screen Recording or
/// Accessibility list, so nobody has to go looking for the app in Finder. It only points: it never clicks, toggles or
/// answers anything in System Settings or in a macOS prompt.
@MainActor
final class KumoroPermissionGuide {
    static let shared = KumoroPermissionGuide()

    private let model = KumoroPermissionGuideModel()
    private var panel: NSPanel?
    private var flow = KumoroPermissionGuideFlow(at: 0)
    private var watch: Task<Void, Never>?
    private weak var permissions: PermissionCenter?
    /// Where System Settings was at the last look, in AppKit coordinates.
    private var settings: CGRect?
    private var movedAt: TimeInterval = 0
    private var checkedAt: TimeInterval = 0
    private var visible = false
    private var carry: NSPanel?

    private static let settingsID = "com.apple.systempreferences"
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Called whenever Kumoro sends someone to a privacy pane, or macOS's own prompt (which has a button that does).
    /// Nothing shows until System Settings is in front, and nothing at all if the permission is already there.
    func begin(_ asked: PermissionKind, permissions: PermissionCenter) {
        guard let kind = KumoroPermissionGuideCard.subject(asked), KumoroPermissionGuideCard.canDrag(model.bundle),
              permissions.state(kind) != .allowed else { return }
        self.permissions = permissions
        if model.card.kind != kind || watch == nil { model.card = KumoroPermissionGuideCard(kind: kind) }
        flow = KumoroPermissionGuideFlow(at: Self.now)
        guard watch == nil else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let pause = self?.look() else { break }
                try? await Task.sleep(for: pause)
            }
            if !Task.isCancelled { self?.close() }
        }
    }

    func close() {
        watch?.cancel()
        watch = nil
        settings = nil
        showCarry(nil)
        guard visible else { panel?.orderOut(nil); panel = nil; return }
        show(false)
    }

    // MARK: Following System Settings

    /// One look at the Mac. Returns how long to wait for the next, nil when the guide is done.
    private func look() -> Duration? {
        guard let permissions else { return nil }
        let now = Self.now
        if now - checkedAt >= 1 {
            checkedAt = now
            permissions.refresh()
        }
        let found = Self.settingsWindow()
        if let found, found != settings { movedAt = now }
        settings = found ?? settings
        // The button is checked too, so a drag whose end was never reported can't keep the card up for good.
        let dragging = model.dragging && NSEvent.pressedMouseButtons & 1 != 0
        let wasGranted = flow.stage == .granted
        flow.update(.init(window: found != nil,
                          frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.settingsID,
                          granted: permissions.state(model.card.kind) == .allowed, dragging: dragging), at: now)
        switch flow.stage {
        case .finished:
            return nil
        case .waiting, .hidden:
            show(false)
            showCarry(nil)
            return .milliseconds(250)
        case .guiding, .granted:
            if flow.stage == .granted, !wasGranted { announce("Kumoro is on") }
            // Moving the card out from under a drag would look broken; it catches up when the icon is let go.
            if !dragging { place(at: now) }
            showCarry(flow.stage == .guiding && !dragging && !flow.dropped && visible ? panel?.frame : nil)
            return now - movedAt < 0.4 ? .milliseconds(33) : .milliseconds(120)
        }
    }

    private func place(at now: TimeInterval) {
        guard let settings, let spot = KumoroPermissionGuideLayout.place(
            beside: settings, screens: NSScreen.screens.map(\.visibleFrame), keeping: visible ? model.card.side : nil) else {
            show(false)   // no room that leaves the list clear
            return
        }
        var card = model.card
        card.side = spot.side
        card.granted = flow.stage == .granted
        card.dropped = flow.dropped
        card.stale = permissions?.stale.contains(card.kind) == true
        card.offersReopen = card.granted ? card.kind == .screenRecording : flow.offersReopen(at: now)
        if card != model.card { model.card = card }
        let panel = ensurePanel()
        if panel.frame != spot.frame { panel.setFrame(spot.frame, display: true) }
        show(true)
    }

    /// Bounds only, which needs no permission: no titles, no pixels.
    private static func settingsWindow() -> CGRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: settingsID).first?.processIdentifier,
              let primary = NSScreen.screens.first?.frame.height,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let bounds = KumoroPermissionGuideLayout.settingsWindow(in: list, pid: pid) else { return nil }
        return KumoroPermissionGuideLayout.appKit(bounds, primaryHeight: primary)
    }

    // MARK: Showing the drag

    /// Kumoro's cursor carries a see-through copy of the icon from the card into the list, over and over, until you do
    /// it. A picture only: clicks go through it, and nothing is dragged for you.
    private func showCarry(_ card: CGRect?) {
        guard let card, let settings, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            carry?.orderOut(nil)
            carry = nil
            return
        }
        let frame = settings.union(card)
        if let carry, carry.frame == frame { return }
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - frame.minX, y: frame.maxY - p.y) }
        let p = carry ?? {
            let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = .floating
            KumoroCaptureVisibility.manage(p)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            return p
        }()
        p.setFrame(frame, display: false)
        let host = NSHostingView(rootView: KumoroGuideCarry(icon: NSWorkspace.shared.icon(forFile: model.bundle.path),
                                                             from: local(KumoroPermissionGuideLayout.iconSpot(on: card)),
                                                             to: local(KumoroPermissionGuideLayout.dropSpot(in: settings)), size: frame.size))
        host.sizingOptions = []
        p.contentView = host
        carry = p
        p.orderFrontRegardless()
    }

    // MARK: Panel

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: KumoroPermissionGuideLayout.card),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating   // above System Settings, below macOS's password and permission prompts
        KumoroCaptureVisibility.manage(p)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.isReleasedWhenClosed = false
        p.alphaValue = 0
        p.setAccessibilityLabel("Kumoro permission guide")
        let host = KumoroPermissionGuideHost(rootView: KumoroPermissionGuideView(
            model: model,
            onDrop: { [weak self] in self?.dropped(at: $0) },
            onReopen: { Self.reopen() },
            onClose: { [weak self] in self?.close() }))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        return p
    }

    private func show(_ on: Bool) {
        guard on != visible else { return }
        visible = on
        guard let panel else { return }
        if on { panel.orderFrontRegardless() }
        let fade = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fade
            panel.animator().alphaValue = on ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.visible else { return }   // shown again while it was fading
                self.panel?.orderOut(nil)
                // Done for good: let the view and its arrow animation go too.
                if self.watch == nil { self.panel = nil }
            }
        })
    }

    /// Only a drop on System Settings counts; letting go over the desktop must not claim the app was added.
    private func dropped(at point: CGPoint) {
        guard flow.stage == .guiding, settings?.contains(point) == true else { return }
        flow.drop(at: Self.now)
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Only ever from a button the user pressed. Stays open if the helper can't start, rather than quitting for good.
    static func reopen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = KumoroReopen.arguments(pid: getpid(), bundle: Bundle.main.bundlePath)
        do { try p.run() } catch { return }
        NSApp.terminate(nil)
    }
}

@MainActor @Observable
final class KumoroPermissionGuideModel {
    var card = KumoroPermissionGuideCard()
    var dragging = false
    /// The copy that is running, which may be in a build folder: that is the one macOS has to be told about.
    @ObservationIgnored let bundle = Bundle.main.bundleURL
}

/// The panel never becomes key, so without this the first click on a button would only be swallowed.
private final class KumoroPermissionGuideHost: NSHostingView<KumoroPermissionGuideView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct KumoroPermissionGuideView: View {
    let model: KumoroPermissionGuideModel
    var onDrop: (CGPoint) -> Void = { _ in }
    var onReopen: () -> Void = {}
    var onClose: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let card = model.card
        VStack(spacing: 0) {
            HStack {
                Text(card.kind.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Close")
                .accessibilityLabel("Close")
            }
            Spacer(minLength: 4)
            ZStack {
                KumoroAppIconDrag(bundle: model.bundle, onDragging: { model.dragging = $0 }, onDrop: onDrop)
                    .frame(width: 64, height: 64)
                    .opacity(model.dragging ? 0.35 : 1)
                    .overlay(alignment: .bottomTrailing) {
                        if card.granted {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 22)).symbolRenderingMode(.palette).foregroundStyle(.white, .green)
                                .offset(x: 5, y: 5)
                                .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                                .allowsHitTesting(false)
                        }
                    }
                if !card.granted, !card.dropped {
                    KumoroGuideArrow(side: card.side)
                        .id(card.side)
                        .offset(x: card.side.arrow == "arrow.right" ? 62 : -62)
                }
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: 6)
            Text(card.line).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
            Text(card.hint).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85).padding(.top, 2)
            Spacer(minLength: 6)
            HStack(spacing: 8) {
                if card.offersReopen { pill("Reopen Kumoro", prominent: true, action: onReopen) }
                if !card.granted {
                    pill("Show in Finder", prominent: false) { NSWorkspace.shared.activateFileViewerSelecting([model.bundle]) }
                }
            }
            .frame(height: 24)
        }
        .padding(12)
        .frame(width: KumoroPermissionGuideLayout.card.width, height: KumoroPermissionGuideLayout.card.height)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: card)
    }

    /// Drawn by hand: this panel is never key, and macOS greys out its own buttons in windows that aren't.
    private func pill(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, 10).frame(height: 24)
                .background(prominent ? Color.accentColor : Color.primary.opacity(0.08), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct KumoroGuideCarry: View {
    let icon: NSImage
    let from: CGPoint
    let to: CGPoint
    let size: CGSize
    @State private var began = Date.timeIntervalSinceReferenceDate

    var body: some View {
        TimelineView(.animation) { ctx in
            let now = ctx.date.timeIntervalSinceReferenceDate
            let t = (now - began).truncatingRemainder(dividingBy: 3.4)
            // Pick up, carry over, let go, pause.
            let u = min(1, max(0, (t - 0.5) / 1.3)), eased = u * u * (3 - 2 * u)
            let p = CGPoint(x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased - 26 * sin(.pi * eased))
            let shown = min(1, t / 0.25) * (1 - min(1, max(0, (t - 2.1) / 0.4)))
            ZStack(alignment: .topLeading) {
                Image(nsImage: icon).resizable().frame(width: 52, height: 52).opacity(0.7)
                    .scaleEffect(1 - 0.35 * min(1, max(0, (t - 1.85) / 0.3)))
                    .position(p)
                KumoroCursorArt(flight: KumoroFlight(start: p, end: CGPoint(x: p.x + 8, y: p.y + 10), began: 0, returning: false, launchFraction: 1),
                                 now: 0, settled: true, bounds: CGRect(origin: .zero, size: size))
            }
            .opacity(shown)
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}

/// Drifts a few points toward the list and back; still when Reduce Motion is on.
private struct KumoroGuideArrow: View {
    let side: KumoroPermissionGuideLayout.Side
    @State private var out = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: side.arrow)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(Color.accentColor.opacity(0.8))
            .offset(x: out ? side.nudge.width * 6 : 0, y: out ? side.nudge.height * 6 : 0)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { out = true }
            }
            .accessibilityHidden(true)
    }
}

/// The running app's own icon, draggable as the app itself: the same file drag as from Finder.
private struct KumoroAppIconDrag: NSViewRepresentable {
    let bundle: URL
    let onDragging: (Bool) -> Void
    let onDrop: (CGPoint) -> Void

    func makeNSView(context: Context) -> KumoroAppIconDragView { KumoroAppIconDragView(bundle: bundle) }
    func updateNSView(_ view: KumoroAppIconDragView, context: Context) {
        view.onDragging = onDragging
        view.onDrop = onDrop
    }
}

private final class KumoroAppIconDragView: NSView, NSDraggingSource {
    private let bundle: URL
    private let icon: NSImage
    private var pressed: NSEvent?
    var onDragging: (Bool) -> Void = { _ in }
    var onDrop: (CGPoint) -> Void = { _ in }

    init(bundle: URL) {
        self.bundle = bundle
        icon = NSWorkspace.shared.icon(forFile: bundle.path)
        super.init(frame: .zero)
        toolTip = "Drag into the list in System Settings"
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Kumoro app icon")
        setAccessibilityHelp("Drag into the list in System Settings, or use Show in Finder.")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func draw(_ dirtyRect: NSRect) { icon.draw(in: bounds) }

    override func mouseDown(with event: NSEvent) { pressed = event }
    override func mouseUp(with event: NSEvent) { pressed = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed,
              hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 3 else { return }
        pressed = nil
        let item = NSDraggingItem(pasteboardWriter: bundle as NSURL)
        item.setDraggingFrame(bounds, contents: icon)
        beginDraggingSession(with: [item], event: start, source: self).animatesToStartingPositionsOnCancelOrFail = true
    }

    /// Copy only, whatever keys are held: a slip over the Bin or a folder must never move the app that is running.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) { onDragging(true) }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragging(false)
        if operation != [] { onDrop(screenPoint) }
    }
}
