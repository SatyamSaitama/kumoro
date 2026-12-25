import AppKit
import ApplicationServices

/// Take-control mode (Claude-style computer use): the agent looks at screenshots of your display and drives the
/// real mouse and keyboard — click, type, press keys, scroll, drag — at pixel coordinates in that screenshot.
/// While it's in control a banner and an orange frame show on screen; pressing Esc takes control back.
@MainActor
final class ScreenDriver {
    struct Shot {
        var png: Data                 // with numbered boxes on the controls (set-of-mark), for vision models
        var size: CGSize              // the coordinate space the model works in (screenshot pixels)
        var elements: [ScreenElement] // text and controls, rects normalized to the screen (top-left origin); ids are #numbers
        var full: CGImage             // full resolution, for zoom
        var app: String
        /// Changes when anything readable on screen changes; equal before/after an action means it likely did nothing.
        var signature: Int {
            var h = Hasher()
            h.combine(app)
            for e in elements { h.combine(e.text); h.combine(Int(e.rect.midX * 200)); h.combine(Int(e.rect.midY * 200)) }
            return h.finalize()
        }
    }

    /// Screenshots are scaled so the longest side is at most this; coordinates use the scaled size.
    static let maxSide: CGFloat = 1280
    /// Tags our own synthetic events so the Esc monitor ignores keys the agent presses.
    nonisolated static let eventTag: Int64 = 0x4C43_4354   // "LCCT"

    private(set) var screen: NSScreen?
    private var cachedShot: Shot?
    private var capturePolicy = Set<String>()
    var lastShot: Shot? {
        guard !ScreenPrivacy.paused, capturePolicy == ScreenPrivacy.exclusions else { return nil }
        return cachedShot
    }
    private var overlay: ControlOverlay?
    private var escMonitor: Any?
    private var localEscMonitor: Any?
    private var takeoverMonitor: Any?
    /// While the agent is acting (and a moment after) input events are its own, not the user taking over.
    private var busyUntil = Date.distantPast
    /// Called with why control ended: Esc, or the user clicking/typing in another app (taking over, like Comet).
    var onStop: (String) -> Void = { _ in }

    var isActive: Bool { overlay != nil }

    // MARK: session

    /// Shows the "in control" banner and starts listening for Esc. Call before every action: if Companion took focus
    /// (say, the user clicked Approve), it hands focus back to the app being driven. Returns true when it did.
    @discardableResult
    func begin(taskName: String) throws -> Bool {
        guard AXIsProcessTrusted() else {
            throw ToolError.failed("Accessibility permission is off, so I can't control the mouse and keyboard. Turn it on in Settings › Computer control.")
        }
        var refocused = false
        if NSApp.isActive {
            Router.shared.hideHomeForCapture()
            // Our own windows aren't in the screenshots, so keep them from catching clicks meant for what's behind them.
            for w in NSApp.windows where w.isVisible && w.level == .normal { w.orderBack(nil) }
            ScreenContextService.shared.lastExternalApp?.activate()
            refocused = true
        }
        if screen == nil { screen = Self.screenUnderMouse() }
        guard overlay == nil, let screen else { return refocused }
        overlay = ControlOverlay(screen: screen, title: "\(taskName) is controlling your Mac — Esc stops, or just click to take over")
        let handler: (NSEvent) -> Void = { [weak self] e in
            guard e.keyCode == 53, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag else { return }
            MainActor.assumeIsolated { self?.stopByUser("You pressed Esc") }
        }
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        localEscMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in handler(e); return e }
        // Taking over: a real click or keystroke in another app while the agent isn't acting hands control back.
        takeoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] e in
            // (Esc has its own handler; keyCode is only valid on key events.)
            guard e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag, !(e.type == .keyDown && e.keyCode == 53) else { return }
            MainActor.assumeIsolated {
                guard let self, Date() > self.busyUntil else { return }
                self.stopByUser("You took over (clicked or typed)")
            }
        }
        return refocused
    }

    func end() {
        releaseButtons()
        overlay?.close()
        overlay = nil
        if let m = escMonitor { NSEvent.removeMonitor(m) }
        if let m = localEscMonitor { NSEvent.removeMonitor(m) }
        if let m = takeoverMonitor { NSEvent.removeMonitor(m) }
        escMonitor = nil
        localEscMonitor = nil
        takeoverMonitor = nil
    }

    /// Marks the agent as acting for the next `seconds`, so its own input isn't mistaken for the user taking over.
    func acting(for seconds: TimeInterval) { busyUntil = max(busyUntil, Date().addingTimeInterval(seconds)) }

    private func stopByUser(_ why: String) {
        guard isActive else { return }
        end()
        onStop(why)
    }

    // MARK: looking

    func screenshot() async throws -> Shot {
        let screen = screen ?? Self.screenUnderMouse()
        self.screen = screen
        guard let screen else { throw ToolError.failed("Couldn't find a display.") }
        let policy = ScreenPrivacy.exclusions
        let image = try await ScreenContextService.shared.captureDisplay(screen)
        let s = min(1, Self.maxSide / CGFloat(max(image.width, image.height)))
        let size = CGSize(width: (CGFloat(image.width) * s).rounded(), height: (CGFloat(image.height) * s).rounded())
        let elements = await ScreenControls.readWithText(image, on: screen)
        guard !ScreenPrivacy.paused, policy == ScreenPrivacy.exclusions else { throw CaptureError.failed(ScreenPrivacy.notice) }
        guard let png = Self.marked(image, elements: elements, size: size) ?? ScreenContextService.png(image, maxSide: Self.maxSide) else {
            throw ToolError.failed("Couldn't encode the screenshot.")
        }
        let shot = Shot(png: png, size: size, elements: elements, full: image,
                        app: ScreenContextService.shared.lastExternalApp?.localizedName ?? "")
        capturePolicy = policy
        cachedShot = shot
        return shot
    }

    /// Set-of-mark: the screenshot with a numbered box on each control and short label, so a vision model can say
    /// "element 12" instead of estimating pixels.
    static func marked(_ image: CGImage, elements: [ScreenElement], size: CGSize, jpegQuality: Double? = nil) -> Data? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                        bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        ctx.cgContext.interpolationQuality = .high
        ctx.cgContext.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Scroll areas are whole panes: listed for the model, but a box over half the screen would hide everything under it.
        let marks = elements.filter { ($0.text.hasPrefix("[") || $0.text.count <= 30) && !$0.text.hasPrefix("[scroll area]") }.prefix(90)
        let font = NSFont.boldSystemFont(ofSize: 10)
        for (i, e) in marks.enumerated() {
            let color = [NSColor.systemRed, .systemBlue, .systemGreen, .systemOrange, .systemPurple][i % 5]
            // Normalized top-left rect → bitmap (bottom-left origin).
            let r = CGRect(x: e.rect.minX * CGFloat(w), y: (1 - e.rect.maxY) * CGFloat(h), width: e.rect.width * CGFloat(w), height: e.rect.height * CGFloat(h))
            color.withAlphaComponent(0.9).setStroke()
            let box = NSBezierPath(rect: r)
            box.lineWidth = 1.5
            box.stroke()
            let label = NSAttributedString(string: "\(e.id)", attributes: [.font: font, .foregroundColor: NSColor.white])
            let ls = label.size()
            let tag = CGRect(x: r.minX, y: min(CGFloat(h) - ls.height - 2, r.maxY), width: ls.width + 4, height: ls.height + 1)
            color.setFill()
            NSBezierPath(rect: tag).fill()
            label.draw(at: CGPoint(x: tag.minX + 2, y: tag.minY))
        }
        if let jpegQuality { return rep.representation(using: .jpeg, properties: [.compressionFactor: jpegQuality]) }
        return rep.representation(using: .png, properties: [:])
    }

    /// Element #id from the latest screen.
    func element(_ id: Int) throws -> ScreenElement {
        guard let e = lastShot?.elements.first(where: { $0.id == id }) else {
            throw ToolError.badArgument("No element #\(id) on the latest screen. Take a fresh screenshot and use its numbers.")
        }
        return e
    }

    /// An element's center in screenshot pixels.
    func center(of e: ScreenElement) -> CGPoint {
        let s = lastShot?.size ?? .zero
        return CGPoint(x: e.rect.midX * s.width, y: e.rect.midY * s.height)
    }

    /// Elements whose text matches a description, best first ("search", "Create repository", "message box").
    func find(_ query: String) -> [ScreenElement] {
        guard let shot = lastShot else { return [] }
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let words = q.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 }
        func score(_ e: ScreenElement) -> Int {
            let t = e.text.lowercased()
            var s = 0
            if t.replacingOccurrences(of: "[", with: "").hasSuffix(q) || t == q { s += 10 }
            if t.contains(q) { s += 6 }
            s += words.filter { t.contains($0) }.count * 2
            if t.hasPrefix("[") { s += 1 }   // a real control
            return s
        }
        return shot.elements.map { ($0, score($0)) }.filter { $0.1 > 1 }.sorted { $0.1 > $1.1 }.prefix(8).map(\.0)
    }

    /// A closer look at part of the screen: full-resolution crop (png) and the text in it with screen coordinates.
    func zoom(_ region: CGRect) async throws -> (png: Data, text: String) {
        guard let shot = lastShot else { throw ToolError.badArgument("Take a screenshot first.") }
        let r = region.standardized.intersection(CGRect(origin: .zero, size: shot.size))
        guard r.width >= 8, r.height >= 8 else { throw ToolError.badArgument("zoom needs region [x1, y1, x2, y2] inside the screenshot.") }
        let k = CGFloat(shot.full.width) / shot.size.width
        guard let crop = shot.full.cropping(to: CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral),
              let png = ScreenContextService.png(crop, maxSide: Self.maxSide) else { throw ToolError.failed("Couldn't zoom there.") }
        let words = await ScreenGuide.elements(from: crop)
        let lines = words.prefix(120).map { e in
            "- \(e.text) @ (\(Int(r.minX + e.rect.midX * r.width)), \(Int(r.minY + e.rect.midY * r.height)))"
        }
        return (png, "Zoomed into (\(Int(r.minX)), \(Int(r.minY)))–(\(Int(r.maxX)), \(Int(r.maxY))). Text there (screen coordinates):\n"
                + (lines.isEmpty ? "(no text)" : lines.joined(separator: "\n")))
    }

    /// The screen as text: size plus every recognized word and control with its center, in screenshot pixels.
    func describe(_ shot: Shot, limit: Int = 110) -> String {
        let w = shot.size.width, h = shot.size.height
        var lines = ["Screen \(Int(w))×\(Int(h)) (coordinates are screenshot pixels, origin top-left). Front app: \(ScreenContextService.shared.lastExternalApp?.localizedName ?? "unknown")."]
        let p = pointerInShot()
        if let p { lines.append("Pointer at (\(Int(p.x)), \(Int(p.y))).") }
        lines.append("On screen — #id, text or [control], center. Act on an element with click_element/type_into and its #id:")
        for e in shot.elements.prefix(limit) {
            lines.append("#\(e.id) \(e.text) @ (\(Int(e.rect.midX * w)), \(Int(e.rect.midY * h)))")
        }
        if shot.elements.count > limit { lines.append("…and \(shot.elements.count - limit) more.") }
        if shot.elements.isEmpty { lines.append("(nothing readable found)") }
        return lines.joined(separator: "\n")
    }

    /// The recognized text or control under a point, used to spot send/delete/buy-type clicks.
    func label(at p: CGPoint) -> String? {
        guard let shot = lastShot else { return nil }
        let n = CGPoint(x: p.x / shot.size.width, y: p.y / shot.size.height)
        return shot.elements.filter { $0.rect.insetBy(dx: -0.004, dy: -0.004).contains(n) }
            .min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }?.text
    }

    // MARK: coordinates

    static func screenUnderMouse() -> NSScreen? {
        let m = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main
    }

    /// Screenshot pixels → global Quartz coordinates (top-left origin on the primary display).
    func toGlobal(_ p: CGPoint) throws -> CGPoint {
        guard let screen, let shot = lastShot else { throw ToolError.badArgument("Take a screenshot first so I know the coordinates.") }
        guard p.x >= 0, p.y >= 0, p.x <= shot.size.width, p.y <= shot.size.height else {
            throw ToolError.badArgument("(\(Int(p.x)), \(Int(p.y))) is outside the \(Int(shot.size.width))×\(Int(shot.size.height)) screenshot.")
        }
        let f = screen.frame
        let primaryHeight = NSScreen.screens.first?.frame.height ?? f.height
        return CGPoint(x: f.minX + p.x * f.width / shot.size.width,
                       y: primaryHeight - f.maxY + p.y * f.height / shot.size.height)
    }

    func pointerInShot() -> CGPoint? {
        guard let screen, let shot = lastShot else { return nil }
        let m = NSEvent.mouseLocation, f = screen.frame
        guard NSMouseInRect(m, f, false) else { return nil }
        return CGPoint(x: (m.x - f.minX) * shot.size.width / f.width, y: (f.maxY - m.y) * shot.size.height / f.height)
    }

    // MARK: acting

    enum Button { case left, right, middle }

    private func post(_ e: CGEvent?) {
        guard let event = e, ScreenPrivacy.allows(event.type, at: event.location) else { return }
        acting(for: 0.8)
        e?.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
        e?.post(tap: .cghidEventTap)
        KumoroInputTiming.current?.post()
        if KumoroWire.shared.enabled {
            var f: [String: Any] = ["type": Int(event.type.rawValue), "x": event.location.x, "y": event.location.y, "by": "steps"]
            if event.type == .keyDown || event.type == .keyUp { f["code"] = Int(event.getIntegerValueField(.keyboardEventKeycode)) }
            KumoroWire.add("event", f)
        }
    }

    private var source: CGEventSource? { CGEventSource(stateID: .hidSystemState) }

    /// True between left_mouse_down and left_mouse_up, so moves become drags (drawing with a pen tool).
    private(set) var leftDown = false

    func move(to p: CGPoint) async throws {
        let g = try toGlobal(p)
        post(CGEvent(mouseEventSource: source, mouseType: leftDown ? .leftMouseDragged : .mouseMoved, mouseCursorPosition: g, mouseButton: .left))
        try? await Task.sleep(for: .milliseconds(leftDown ? 12 : 60))
    }

    func mouseDown(at p: CGPoint?) async throws {
        if let p { try await move(to: p) }
        let g = try p.map { try self.toGlobal($0) } ?? NSEvent.mouseLocationQuartz
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: g, mouseButton: .left))
        leftDown = true
    }

    func mouseUp(at p: CGPoint?) async throws {
        if let p { try await move(to: p) }
        let g = try p.map { try self.toGlobal($0) } ?? NSEvent.mouseLocationQuartz
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: g, mouseButton: .left))
        leftDown = false
    }

    /// Presses at the first point, drags smoothly through the rest, releases at the last: freehand pen strokes and shapes.
    func drawPath(_ points: [CGPoint]) async throws {
        guard points.count >= 2 else { return }
        // Smooth through the given points (a curve, not a zig-zag), space evenly, and draw at a steady hand speed.
        let g = try points.map { try toGlobal($0) }
        acting(for: 30)
        await Pointer.stroke(Gestures.resample(g.count > 2 ? Gestures.smooth(g) : g, spacing: 3))
        acting(for: 0.8)
    }

    /// A named shape inside a screenshot-pixel box (see Gestures.shape).
    func drawShape(_ name: String, box: CGRect, sides: Int = 6, points: Int = 5) async throws {
        let a = try toGlobal(CGPoint(x: box.minX, y: box.minY)), b = try toGlobal(CGPoint(x: box.maxX, y: box.maxY))
        guard let strokes = Gestures.shape(name, in: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), sides: sides, points: points) else {
            throw ToolError.badArgument("Unknown shape “\(name)”.")
        }
        acting(for: 30)
        for s in strokes { await Pointer.stroke(Gestures.resample(s, spacing: 3)); try? await Task.sleep(for: .milliseconds(60)) }
        acting(for: 0.8)
    }

    /// Lets go of a held button (Esc or the task ending mid-stroke) so the Mac isn't left dragging.
    func releaseButtons() {
        guard leftDown else { return }
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: NSEvent.mouseLocationQuartz, mouseButton: .left))
        leftDown = false
    }

    func click(_ p: CGPoint, button: Button = .left, count: Int = 1, modifiers: CGEventFlags = []) async throws {
        try await move(to: p)
        let g = try toGlobal(p)
        let (down, up, b): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        for i in 1...max(1, count) {
            for type in [down, up] {
                let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: g, mouseButton: b)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                e?.flags = modifiers
                post(e)
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    /// Drag and drop the way a hand does it, so Finder, Trello-style boards, sliders and canvases all notice:
    /// press, pause, nudge past the drag threshold, glide (eased), hover over the target, release. `modifiers` are
    /// held throughout (option = copy in Finder, shift = constrain in drawing apps).
    func drag(from a: CGPoint, to b: CGPoint, modifiers: CGEventFlags = [], holdSeconds: Double = 0.15) async throws {
        try await move(to: a)
        let ga = try toGlobal(a), gb = try toGlobal(b)
        func ev(_ type: CGEventType, _ p: CGPoint) {
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
            e?.flags = modifiers
            post(e)
        }
        ev(.leftMouseDown, ga)
        leftDown = true
        defer { leftDown = false }
        try? await Task.sleep(for: .milliseconds(Int(max(0.05, min(holdSeconds, 3)) * 1000)))   // long-press to pick up
        ev(.leftMouseDragged, CGPoint(x: ga.x + 4, y: ga.y + 4))                                  // past the drag threshold
        try? await Task.sleep(for: .milliseconds(60))
        let distance = hypot(gb.x - ga.x, gb.y - ga.y)
        let steps = max(12, min(80, Int(distance / 8)))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2   // ease in-out
            ev(.leftMouseDragged, CGPoint(x: ga.x + (gb.x - ga.x) * e, y: ga.y + (gb.y - ga.y) * e))
            try? await Task.sleep(for: .milliseconds(12))
        }
        ev(.leftMouseDragged, gb)
        try? await Task.sleep(for: .milliseconds(250))   // hover so the drop target highlights / springs open
        ev(.leftMouseUp, gb)
    }

    /// Holds a key (or modifier) down for a while, e.g. "shift" for 2 s while the next clicks happen, or "space".
    func holdKey(_ combo: String, seconds: Double) async throws {
        let name = combo.lowercased().trimmingCharacters(in: .whitespaces)
        let modifierKeys: [String: (CGKeyCode, CGEventFlags)] = ["shift": (56, .maskShift), "cmd": (55, .maskCommand), "command": (55, .maskCommand),
                                                                  "option": (58, .maskAlternate), "opt": (58, .maskAlternate), "alt": (58, .maskAlternate),
                                                                  "ctrl": (59, .maskControl), "control": (59, .maskControl)]
        if let mk = modifierKeys[name] {
            let (code, flag) = mk
            let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
            down?.type = .flagsChanged
            down?.flags = flag
            post(down)
            try? await Task.sleep(for: .milliseconds(Int(max(0.1, min(seconds, 10)) * 1000)))
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            up?.type = .flagsChanged
            up?.flags = []
            post(up)
            return
        }
        guard let code = Self.keyCode(name) else { throw ToolError.badArgument("Unknown key “\(combo)”.") }
        post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true))
        try? await Task.sleep(for: .milliseconds(Int(max(0.1, min(seconds, 10)) * 1000)))
        post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false))
    }

    /// Puts text in the clipboard, pastes it, then restores what was there — fast and exact for long text and emoji.
    func paste(_ text: String) async throws {
        let pb = NSPasteboard.general
        let saved = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(text, forType: .string)
        try await key("cmd+v")
        try? await Task.sleep(for: .milliseconds(400))
        pb.clearContents()
        if let saved { pb.setString(saved, forType: .string) }
    }

    /// Scrolls until something matching `text` shows up (up to `maxScrolls`); returns it, or nil.
    func scrollUntil(_ text: String, direction: String, at p: CGPoint?, maxScrolls: Int = 12) async throws -> ScreenElement? {
        for _ in 0..<maxScrolls {
            if let hit = find(text).first, hit.text.lowercased().contains(text.lowercased()) { return hit }
            let before = lastShot?.signature
            try await scroll(at: p, direction: direction, amount: 4)
            try? await Task.sleep(for: .milliseconds(350))
            let shot = try await screenshot()
            if shot.signature == before { break }   // reached the end
        }
        return find(text).first { $0.text.lowercased().contains(text.lowercased()) }
    }

    // MARK: windows and apps

    /// Moves, resizes, minimizes, closes or full-screens the front window of the app being driven.
    func window(_ command: String) throws -> String {
        guard let app = NSWorkspace.shared.frontmostApplication.flatMap({ $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0 })
                ?? ScreenContextService.shared.lastExternalApp, !ScreenPrivacy.blocked(app) else { throw ToolError.failed("No app window to change.") }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &ref) == .success, let win = ref else {
            throw ToolError.failed("\(app.localizedName ?? "That app") has no window in front.")
        }
        let w = win as! AXUIElement
        let name = app.localizedName ?? "the window"
        let c = command.lowercased().replacingOccurrences(of: "_", with: " ")
        func press(_ attr: String) -> Bool {
            var b: CFTypeRef?
            guard AXUIElementCopyAttributeValue(w, attr as CFString, &b) == .success, let b else { return false }
            return AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) == .success
        }
        if c.contains("minimi") { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue); return "Minimized \(name)." }
        if c.contains("close") { return press(kAXCloseButtonAttribute) ? "Closed \(name)'s window." : "Couldn't close that window." }
        if c.contains("full") {
            var cur: CFTypeRef?
            AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &cur)
            let on = !((cur as? Bool) ?? false)
            AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, on as CFBoolean)
            return on ? "\(name) is full screen." : "\(name) left full screen."
        }
        // Frames in AX coordinates (top-left origin on the primary display).
        let screen = self.screen ?? Self.screenUnderMouse() ?? NSScreen.main!
        let vf = screen.visibleFrame
        let primaryHeight = NSScreen.screens.first?.frame.height ?? vf.maxY
        let full = CGRect(x: vf.minX, y: primaryHeight - vf.maxY, width: vf.width, height: vf.height)
        let target: CGRect
        switch true {
        case c.contains("left"): target = CGRect(x: full.minX, y: full.minY, width: full.width / 2, height: full.height)
        case c.contains("right"): target = CGRect(x: full.midX, y: full.minY, width: full.width / 2, height: full.height)
        case c.contains("top"): target = CGRect(x: full.minX, y: full.minY, width: full.width, height: full.height / 2)
        case c.contains("bottom"): target = CGRect(x: full.minX, y: full.midY, width: full.width, height: full.height / 2)
        case c.contains("center"): target = CGRect(x: full.midX - full.width * 0.35, y: full.midY - full.height * 0.4, width: full.width * 0.7, height: full.height * 0.8)
        case c.contains("max"), c.contains("fill"), c.contains("big"): target = full
        default: throw ToolError.badArgument("window: maximize, left half, right half, top half, bottom half, center, minimize, close or fullscreen.")
        }
        var origin = target.origin, size = target.size
        if let p = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p) }
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s) }
        return "Moved \(name) (\(c))."
    }

    /// Brings a running app to the front (or opens it).
    func switchTo(_ name: String) async throws -> String {
        let n = name.lowercased()
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && ($0.localizedName ?? "").lowercased() == n })
            ?? NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && ($0.localizedName ?? "").lowercased().contains(n) }) {
            guard await KumoroFront.bring(app) else {
                throw ToolError.failed("Couldn't bring \(app.localizedName ?? name) to the front; another app kept the focus.")
            }
            return "Switched to \(app.localizedName ?? name)."
        }
        return try await SystemControls.openApp(name)
    }

    /// Scrolls at a point. `amount` is in notches (about three lines each).
    func scroll(at p: CGPoint?, direction: String, amount: Int) async throws {
        if let p { try await move(to: p) }
        let px = max(1, min(amount, 30)) * 60   // smooth pixel scrolling, ~60 px per notch
        acting(for: 1.5)
        switch direction.lowercased() {
        case "up": await Pointer.scroll(dy: -px)
        case "down": await Pointer.scroll(dy: px)
        case "left": await Pointer.scroll(dx: -px, dy: 0)
        case "right": await Pointer.scroll(dx: px, dy: 0)
        default: throw ToolError.badArgument("scroll_direction must be up, down, left or right.")
        }
    }

    /// Types text into whatever has keyboard focus, as unicode key events (layout-independent).
    func type(_ text: String) async {
        for ch in text {
            guard !Task.isCancelled else { return }
            if ch == "\n" || ch == "\r" { try? await key("return"); continue }
            var utf16 = Array(String(ch).utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                post(e)
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    /// Presses a combo such as "cmd+a", "shift+tab", "Return" or "ctrl+shift+t" (xdotool names work too).
    /// Presses keys: one combo ("cmd+s"), a sequence ("cmd+a, cmd+c"), or a repeat ("down*3", "tab*2").
    func key(_ combo: String) async throws {
        try Task.checkCancellation()
        let steps = combo.components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if steps.count > 1 {
            for s in steps { try await key(s); try? await Task.sleep(for: .milliseconds(60)) }
            return
        }
        if let star = combo.lastIndex(of: "*"), let n = Int(combo[combo.index(after: star)...].trimmingCharacters(in: .whitespaces)), n > 1 {
            for _ in 0..<min(n, 50) { try await key(String(combo[..<star])); try? await Task.sleep(for: .milliseconds(40)) }
            return
        }
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let name = parts.last, let code = Self.keyCode(name) else { throw ToolError.badArgument("Unknown key “\(combo)”.") }
        var flags: CGEventFlags = []
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command", "super", "meta", "win": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: throw ToolError.badArgument("Unknown modifier “\(m)”.")
            }
        }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            post(e)
            try? await Task.sleep(for: .milliseconds(20))
        }
        // Let go of the modifiers too: without a modifier-up, macOS keeps reporting Command (or Shift...) as held
        // until some other input arrives, and the user's next keystroke would act as a shortcut.
        if !flags.isEmpty {
            for (flag, mod) in [(CGEventFlags.maskCommand, CGKeyCode(55)), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59)]
            where flags.contains(flag) {
                let up = CGEvent(keyboardEventSource: source, virtualKey: mod, keyDown: false)
                up?.type = .flagsChanged
                up?.flags = []
                post(up)
            }
        }
    }

    static func keyCode(_ name: String) -> CGKeyCode? {
        let aliases: [String: String] = ["kp_enter": "enter", "back_space": "backspace", "page_up": "pageup", "page_down": "pagedown",
                                         "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right", "del": "forwarddelete",
                                         "spacebar": "space", "minus": "-", "equal": "=", "comma": ",", "period": ".", "slash": "/"]
        let n = aliases[name] ?? name
        if n == "grave" || n == "backtick" || n == "`" { return 50 }
        if n == "backslash" { return 42 }
        if let c = ComputerControl.keyCodes[n] { return c }
        let fkeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        if n.hasPrefix("f"), let i = Int(n.dropFirst()), (1...12).contains(i) { return fkeys[i - 1] }
        return nil
    }
}

/// The "in control" indicator: an orange frame around the display and a banner at the top. Click-through,
/// and hidden from screen capture so the agent's screenshots don't see it.
@MainActor
final class ControlOverlay {
    private var windows: [NSWindow] = []

    init(screen: NSScreen, title: String) {
        let frame = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        let border = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        border.wantsLayer = true
        border.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.85).cgColor
        border.layer?.borderWidth = 4
        frame.contentView = border

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 36, height: 32)
        let vf = screen.visibleFrame
        let banner = NSWindow(contentRect: NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 10, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let pill = NSView(frame: NSRect(origin: .zero, size: size))
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.92).cgColor
        pill.layer?.cornerRadius = size.height / 2
        label.frame.origin = NSPoint(x: 18, y: (size.height - label.frame.height) / 2)
        pill.addSubview(label)
        banner.contentView = pill

        for w in [frame, banner] {
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = w === banner
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.sharingType = .none
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            w.orderFrontRegardless()
        }
        windows = [frame, banner]
    }

    func close() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }
}

extension NSEvent {
    /// The pointer in global Quartz coordinates (top-left origin on the primary display), as CGEvents expect.
    static var mouseLocationQuartz: CGPoint {
        let m = mouseLocation
        return CGPoint(x: m.x, y: (NSScreen.screens.first?.frame.height ?? 0) - m.y)
    }
}
