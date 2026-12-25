import AppKit
import QuartzCore

/// Draws the user's circle/scribble. A plain AppKit view so it receives every mouse button:
/// while ⌃ is held, macOS turns clicks and drags into *right*-mouse events, which SwiftUI gestures ignore.
final class CircleCanvasView: NSView {
    private(set) var strokes: [[CGPoint]] = []   // view coordinates (bottom-left origin)
    private var current: [CGPoint] = []
    private(set) var taps: [CGPoint] = []
    private let lineLayer = CAShapeLayer()
    private let glowLayer = CAShapeLayer()
    private let tapLayer = CAShapeLayer()
    private let dim = CALayer()
    var color: NSColor = .systemPurple { didSet { applyColors() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        // Must not be fully transparent: macOS passes clicks on 0-alpha pixels through to the window below.
        dim.backgroundColor = NSColor.black.withAlphaComponent(0.012).cgColor
        layer?.addSublayer(dim)
        for l in [glowLayer, lineLayer, tapLayer] {
            l.fillColor = nil
            l.lineCap = .round
            l.lineJoin = .round
            layer?.addSublayer(l)
        }
        glowLayer.lineWidth = 12
        lineLayer.lineWidth = 5
        tapLayer.lineWidth = 4
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyColors() {
        lineLayer.strokeColor = color.cgColor
        glowLayer.strokeColor = color.withAlphaComponent(0.3).cgColor
        tapLayer.strokeColor = color.cgColor
    }

    override func layout() {
        super.layout()
        dim.frame = bounds
    }

    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    private func begin(_ e: NSEvent) { current = [point(e)]; refresh() }
    private func drag(_ e: NSEvent) { current.append(point(e)); refresh() }
    private func finish(_ e: NSEvent) {
        let p = point(e)
        if current.count <= 3 || hypot(p.x - (current.first?.x ?? p.x), p.y - (current.first?.y ?? p.y)) < 4 && current.count < 6 {
            taps.append(p)   // a click points at a spot
        } else {
            strokes.append(current)
        }
        current = []
        refresh()
    }

    override func mouseDown(with e: NSEvent) { begin(e) }
    override func mouseDragged(with e: NSEvent) { drag(e) }
    override func mouseUp(with e: NSEvent) { finish(e) }
    override func rightMouseDown(with e: NSEvent) { begin(e) }
    override func rightMouseDragged(with e: NSEvent) { drag(e) }
    override func rightMouseUp(with e: NSEvent) { finish(e) }
    override func otherMouseDown(with e: NSEvent) { begin(e) }
    override func otherMouseDragged(with e: NSEvent) { drag(e) }
    override func otherMouseUp(with e: NSEvent) { finish(e) }
    override func menu(for event: NSEvent) -> NSMenu? { nil }   // no context menu on ⌃-click

    private func refresh() {
        let path = CGMutablePath()
        for s in strokes + [current] where s.count > 1 { path.addLines(between: s) }
        lineLayer.path = path
        glowLayer.path = path
        let taps = CGMutablePath()
        for t in self.taps {
            taps.addEllipse(in: CGRect(x: t.x - 22, y: t.y - 22, width: 44, height: 44))
            taps.addEllipse(in: CGRect(x: t.x - 4, y: t.y - 4, width: 8, height: 8))
        }
        tapLayer.path = taps
        dim.backgroundColor = NSColor.black.withAlphaComponent(strokes.isEmpty && self.taps.isEmpty && current.isEmpty ? 0.012 : 0.06).cgColor
    }

    /// The selected area in view coordinates (bottom-left origin), if any.
    var selection: CGRect? {
        let pts = strokes.flatMap { $0 } + current
        if pts.count > 6 {
            let xs = pts.map(\.x), ys = pts.map(\.y)
            let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            if r.width > 12 && r.height > 12 { return r }
        }
        if let t = taps.last { return CGRect(x: t.x - 160, y: t.y - 120, width: 320, height: 240) }
        return nil
    }
}

/// Circle to Search: while the talk keys are held, circle (drag) or click anything on screen. On release, the area
/// becomes the focus of the question, and the layer disappears.
@MainActor
final class CircleSelectController {
    private var panels: [(NSScreen, NSPanel, CircleCanvasView)] = []
    private var safety: DispatchWorkItem?

    private var searching = false

    /// `lesson`: over the teacher's sheet and its 3D model, while Space is held.
    func begin(search: Bool = false, lesson: Bool = false) {
        end(commit: false)
        searching = search
        AppState.shared.circling = true
        let color = NSColor(Palette.cursor[AppState.shared.settings.cursorColor % Palette.cursor.count].color)
        for screen in NSScreen.screens {
            let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = lesson ? NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2) : .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = false
            p.acceptsMouseMovedEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let v = CircleCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.color = color
            if search, !lesson {
                let hint = NSTextField(labelWithString: "    Circle or click, then release ⌃⌥ to search    ·    Esc to cancel    ")
                hint.font = .systemFont(ofSize: 14, weight: .medium)
                hint.textColor = .white
                hint.alignment = .center
                hint.sizeToFit()
                hint.setFrameOrigin(CGPoint(x: (v.bounds.width - hint.frame.width) / 2, y: v.bounds.height - 76))
                hint.wantsLayer = true
                hint.layer?.cornerRadius = 8
                hint.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
                v.addSubview(hint)
            }
            p.contentView = v
            p.setFrame(screen.frame, display: false)
            p.orderFrontRegardless()
            panels.append((screen, p, v))
        }
        if search {
            if !panels.isEmpty, !lesson { UISound.land.play() }
        } else {
            AppState.shared.showBubble("Circle or click anything, then ask", seconds: 4)
        }
        // Never leave the layer up if the release is missed for any reason.
        let work = DispatchWorkItem { [weak self] in self?.end(commit: false) }
        safety = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    /// Talk keys released: turn any circle or click into the question's focus, then clear the layer.
    @discardableResult
    func end(commit: Bool = true) -> (NSScreen, CGRect)? {
        safety?.cancel()
        AppState.shared.circling = false
        guard !panels.isEmpty else { return nil }
        var result: (NSScreen, CGRect)?
        if commit {
            for (screen, _, v) in panels {
                guard let local = v.selection else { continue }
                let f = screen.frame
                if searching {
                    result = (screen, Self.crop(local, size: f.size))
                    break
                }
                let global = CGRect(x: f.minX + local.minX, y: f.minY + local.minY, width: local.width, height: local.height)
                AppState.shared.circledRegion = (screen, global.insetBy(dx: -12, dy: -12).intersection(f))
                AppState.shared.record("circle.selected", "w=\(Int(global.width)) h=\(Int(global.height)) taps=\(v.taps.count)")
                AppState.shared.showBubble("Got it — looking there…", seconds: 20)
                // The companion flies to what you circled straight away, before any thinking, so it feels heard.
                Router.shared.bridgePoint(NSPoint(x: global.midX, y: global.midY), nil, 0.9)
            }
        }
        let old = panels
        panels = []
        for (_, p, v) in old {
            p.ignoresMouseEvents = true
            if !searching && commit && v.selection != nil {
                // Keep the circle visible for a moment, then fade it away.
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.5
                    p.animator().alphaValue = 0
                }, completionHandler: { p.orderOut(nil) })
            } else {
                p.orderOut(nil)
            }
        }
        return result
    }

    /// Canvas points are relative to the selected display, even on a left or upper monitor.
    nonisolated static func crop(_ local: CGRect, size: CGSize) -> CGRect {
        CGRect(x: local.minX, y: size.height - local.maxY, width: local.width, height: local.height)
            .intersection(CGRect(origin: .zero, size: size))
    }
}
