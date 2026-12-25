import AppKit
import ApplicationServices
import Foundation

/// Pure geometry for pointer motion: curved, eased paths (after senoldogann/computer-use's Bezier driver), smoothing
/// for hand-drawn strokes, and shapes drawn as strokes. All points are global Quartz points (top-left origin).
enum Gestures {
    /// How long a move should take: ~130 ms for a nudge, ~430 ms across a screen, never more than 800 ms.
    static func moveDuration(from a: CGPoint, to b: CGPoint) -> Double {
        let distance = Double(hypot(b.x - a.x, b.y - a.y))
        return min(800, 130 + distance * 0.25) / 1000
    }

    /// A gently bowed cubic Bezier from a to b (bow = 1/12 of the distance, to one side), sampled with an ease-in-out
    /// so points bunch up at the start and end like a hand slowing onto a target. Endpoints are exact.
    static func trajectory(from a: CGPoint, to b: CGPoint, steps: Int) -> [CGPoint] {
        let dx = b.x - a.x, dy = b.y - a.y
        let d = hypot(dx, dy)
        guard d > 0.5, steps > 1 else { return [b] }
        let nx = -dy / d, ny = dx / d, bow = d / 12
        let c1 = CGPoint(x: a.x + dx / 3 + nx * bow, y: a.y + dy / 3 + ny * bow)
        let c2 = CGPoint(x: b.x - dx / 3 - nx * bow, y: b.y - dy / 3 - ny * bow)
        return (1...steps).map { (i: Int) -> CGPoint in
            if i == steps { return b }
            let lin: Double = Double(i) / Double(steps)
            let ease: Double = lin * (lin * 6 - 15) + 10
            return bezier([a, c1, c2, b], CGFloat(lin * lin * lin * ease))   // minimum-jerk ease
        }
    }

    /// The point at `t` on a Bézier curve of any degree (de Casteljau).
    static func bezier(_ points: [CGPoint], _ t: CGFloat) -> CGPoint {
        var level = points
        while level.count > 1 {
            level = zip(level, level.dropFirst()).map { a, b in CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        }
        return level[0]
    }

    /// A smooth curve through the given points (Catmull-Rom), so a few model-given points draw a clean curve rather
    /// than a zig-zag. Corners are kept for straight-edged shapes by passing `smooth: false` upstream.
    static func smooth(_ pts: [CGPoint], perSegment: Int = 8) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        var out: [CGPoint] = [pts[0]]
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            for s in 1...perSegment {
                let t = CGFloat(s) / CGFloat(perSegment), t2 = t * t, t3 = t2 * t
                func c(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
                }
                out.append(CGPoint(x: c(p0.x, p1.x, p2.x, p3.x), y: c(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        return out
    }

    /// Evenly spaced points along a polyline (every `spacing` points), so strokes are drawn at a steady speed.
    static func resample(_ pts: [CGPoint], spacing: CGFloat = 4) -> [CGPoint] {
        guard var prev = pts.first else { return [] }
        var out = [prev]
        var carry: CGFloat = 0
        for p in pts.dropFirst() {
            var seg = hypot(p.x - prev.x, p.y - prev.y)
            var start = prev
            while carry + seg >= spacing, seg > 0 {
                let t = (spacing - carry) / seg
                let q = CGPoint(x: start.x + (p.x - start.x) * t, y: start.y + (p.y - start.y) * t)
                out.append(q)
                seg -= spacing - carry
                start = q
                carry = 0
            }
            carry += seg
            prev = p
        }
        if let last = pts.last, out.last != last { out.append(last) }
        return out
    }

    /// Named shapes as strokes inside `box` (global points). Returns nil for an unknown shape.
    /// line, arrow, rectangle/square, rounded_rectangle, ellipse/circle, triangle, polygon (sides), star (points),
    /// heart, spiral (turns), wave (waves), check, cross, arc (degrees).
    static func shape(_ name: String, in box: CGRect, sides: Int = 6, points starPoints: Int = 5, turns: Double = 3,
                      waves: Double = 3, degrees: Double = 180) -> [[CGPoint]]? {
        let r = box.standardized
        let cx = r.midX, cy = r.midY, rx = r.width / 2, ry = r.height / 2
        func ring(_ n: Int, start: Double = -.pi / 2, radius: (Int) -> CGFloat = { _ in 1 }) -> [CGPoint] {
            (0...n).map { i in
                let a = start + Double(i) / Double(n) * 2 * .pi
                let k = radius(i % n)
                return CGPoint(x: cx + CGFloat(cos(a)) * rx * k, y: cy + CGFloat(sin(a)) * ry * k)
            }
        }
        switch name.lowercased().replacingOccurrences(of: " ", with: "_") {
        case "line":
            return [[CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY)]]
        case "arrow":
            let a = CGPoint(x: r.minX, y: r.minY), b = CGPoint(x: r.maxX, y: r.maxY)
            let ang = atan2(b.y - a.y, b.x - a.x), head = min(max(hypot(b.x - a.x, b.y - a.y) * 0.2, 10), 40)
            let l = CGPoint(x: b.x - head * cos(ang - 0.45), y: b.y - head * sin(ang - 0.45))
            let rr = CGPoint(x: b.x - head * cos(ang + 0.45), y: b.y - head * sin(ang + 0.45))
            return [[a, b], [l, b, rr]]
        case "rectangle", "rect", "square", "box":
            var q = r
            if name.lowercased() == "square" { let s = min(r.width, r.height); q = CGRect(x: cx - s / 2, y: cy - s / 2, width: s, height: s) }
            return [[CGPoint(x: q.minX, y: q.minY), CGPoint(x: q.maxX, y: q.minY), CGPoint(x: q.maxX, y: q.maxY),
                     CGPoint(x: q.minX, y: q.maxY), CGPoint(x: q.minX, y: q.minY)]]
        case "rounded_rectangle", "rounded_rect":
            let rad = min(r.width, r.height) * 0.18
            var p: [CGPoint] = []
            let corners = [(r.maxX - rad, r.minY + rad, -Double.pi / 2), (r.maxX - rad, r.maxY - rad, 0.0),
                           (r.minX + rad, r.maxY - rad, Double.pi / 2), (r.minX + rad, r.minY + rad, Double.pi)]
            for (x, y, s) in corners {
                for i in 0...6 { let a = s + Double(i) / 6 * .pi / 2; p.append(CGPoint(x: x + rad * CGFloat(cos(a)), y: y + rad * CGFloat(sin(a)))) }
            }
            p.append(p[0])
            return [p]
        case "ellipse", "oval", "circle":
            if name.lowercased() == "circle" {
                let s = min(rx, ry)
                return [(0...72).map { i in let a = Double(i) / 72 * 2 * .pi; return CGPoint(x: cx + s * CGFloat(cos(a)), y: cy + s * CGFloat(sin(a))) }]
            }
            return [ring(72, start: 0)]
        case "triangle":
            return [[CGPoint(x: cx, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: cx, y: r.minY)]]
        case "polygon", "hexagon", "pentagon", "octagon":
            let n = ["pentagon": 5, "hexagon": 6, "octagon": 8][name.lowercased()] ?? max(3, min(sides, 24))
            return [ring(n)]
        case "star":
            let n = max(3, min(starPoints, 12))
            return [ring(n * 2, radius: { $0 % 2 == 0 ? 1 : 0.42 })]
        case "heart":
            return [(0...80).map { i in
                let t = Double(i) / 80 * 2 * .pi
                let x = 16 * pow(sin(t), 3), y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
                return CGPoint(x: cx + CGFloat(x / 17) * rx, y: cy - CGFloat(y / 17) * ry)
            }]
        case "spiral":
            let n = Int(max(1, min(turns, 10)) * 48)
            return [(0...n).map { i in
                let f = Double(i) / Double(n), a = f * max(1, turns) * 2 * .pi
                return CGPoint(x: cx + CGFloat(cos(a) * f) * rx, y: cy + CGFloat(sin(a) * f) * ry)
            }]
        case "wave", "sine":
            return [(0...96).map { i in
                let f = Double(i) / 96
                return CGPoint(x: r.minX + CGFloat(f) * r.width, y: cy + CGFloat(sin(f * max(0.5, waves) * 2 * .pi)) * ry)
            }]
        case "check", "tick":
            return [[CGPoint(x: r.minX, y: r.minY + r.height * 0.55), CGPoint(x: r.minX + r.width * 0.38, y: r.maxY), CGPoint(x: r.maxX, y: r.minY)]]
        case "cross", "x":
            return [[CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY)], [CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY)]]
        case "arc", "semicircle":
            let n = 48, span = max(10, min(degrees, 360)) * .pi / 180
            return [(0...n).map { i in let a = .pi + Double(i) / Double(n) * span; return CGPoint(x: cx + CGFloat(cos(a)) * rx, y: cy + CGFloat(sin(a)) * ry) }]
        default:
            return nil
        }
    }

    /// "shift", "cmd+option", ["cmd","shift"] → event flags.
    static func flags(_ v: Any?) -> CGEventFlags {
        let names: [String] = (v as? [String]) ?? ((v as? String)?.lowercased().split { "+, ".contains($0) }.map(String.init) ?? [])
        var f: CGEventFlags = []
        for n in names {
            switch n.lowercased() {
            case "shift": f.insert(.maskShift)
            case "cmd", "command", "⌘": f.insert(.maskCommand)
            case "option", "opt", "alt", "⌥": f.insert(.maskAlternate)
            case "ctrl", "control", "⌃": f.insert(.maskControl)
            default: break
            }
        }
        return f
    }
}

/// Posts real pointer events the way a hand makes them: glides instead of teleports, presses with pressure,
/// drags with deltas at a steady ~120 Hz, scrolls in smooth pixel steps. Tagged so our own monitors can tell them apart.
@MainActor
enum Pointer {
    private static var source: CGEventSource? { CGEventSource(stateID: .hidSystemState) }
    private static var last = CGPoint.zero

    static var location: CGPoint { NSEvent.mouseLocationQuartz }

    /// Tests only: receives events instead of the system, so nothing reaches the real pointer.
    static var testSink: ((CGEventType, CGPoint) -> Void)?
    /// Passive overlay feedback. Never observe physical mouse events or other app gestures.
    static var kumoroFeedback: ((CGEventType, CGPoint) -> Void)?

    @discardableResult
    static func post(_ type: CGEventType, _ p: CGPoint, button: CGMouseButton = .left, flags: CGEventFlags = [],
                     clicks: Int = 1, pressure: Double? = nil) -> Bool {
        if let testSink { testSink(type, p); last = p; return true }
        guard ScreenPrivacy.allows(type, at: p), let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return false }
        e.setIntegerValueField(.eventSourceUserData, value: ScreenDriver.eventTag)
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        if [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved].contains(type) {
            // Canvas and game-style views read the deltas, not just the position.
            e.setIntegerValueField(.mouseEventDeltaX, value: Int64((p.x - last.x).rounded()))
            e.setIntegerValueField(.mouseEventDeltaY, value: Int64((p.y - last.y).rounded()))
        }
        if let pressure { e.setDoubleValueField(.mouseEventPressure, value: pressure) }
        // Always explicit: a modifier left down elsewhere must not turn a click into ⌘-click.
        e.flags = flags.union(holding)
        e.post(tap: .cghidEventTap)
        KumoroInputTiming.current?.post(moving: type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged)
        if KumoroInputTiming.current != nil { kumoroFeedback?(type, p) }
        last = p
        return true
    }

    /// Glides from where the pointer is to `target` along a curved, eased path (hover menus and drop targets see it pass).
    @discardableResult
    static func glide(to target: CGPoint, flags: CGEventFlags = [], dragging button: CGMouseButton? = nil, speed: Double = 1) async -> Bool {
        let from = location
        last = from
        if button == nil, hypot(from.x - target.x, from.y - target.y) < 1 { return !Task.isCancelled }
        let duration = Gestures.moveDuration(from: from, to: target) / max(0.25, speed)
        let steps = max(2, Int(duration * 120))
        let type: CGEventType = button == nil ? .mouseMoved : button == .right ? .rightMouseDragged : .leftMouseDragged
        KumoroInputTiming.current?.beginGlide()
        let path = Gestures.trajectory(from: from, to: target, steps: steps)
        let start = ContinuousClock.now
        // Deadlines avoid accumulating event-posting time. Skip late samples, keeping the exact endpoint.
        for (index, p) in path.enumerated() {
            guard !Task.isCancelled else { return false }
            let deadline = start + .seconds(duration * Double(index + 1) / Double(steps))
            if index + 1 < path.count && deadline < .now { continue }
            guard post(type, p, button: button ?? .left, flags: flags, pressure: button == nil ? nil : 1) else { return false }
            try? await Task.sleep(until: deadline, clock: .continuous)
        }
        return !Task.isCancelled
    }

    /// A physical press belongs to one gesture. Stop and normal completion race
    /// on the main actor, so only the first release for that press is posted.
    @MainActor final class Press {
        private var pending: (CGEventType, CGMouseButton, CGEventFlags, Int)?
        func begin(_ up: CGEventType, _ button: CGMouseButton, _ flags: CGEventFlags, _ count: Int = 1) {
            pending = (up, button, flags, count)
        }
        func release(at point: CGPoint) {
            guard let (up, button, flags, count) = pending else { return }
            pending = nil
            Pointer.post(up, point, button: button, flags: flags, clicks: count, pressure: 0)
        }
    }

    static func click(_ p: CGPoint, button: CGMouseButton = .left, count: Int = 1, flags: CGEventFlags = [], glide: Bool = true, positioned: Bool = false, owner: Press? = nil) async {
        let press = owner ?? Press()
        if !positioned {
            if glide { guard await self.glide(to: p) else { return } }
            else { post(.mouseMoved, p); try? await Task.sleep(for: .milliseconds(40)) }
            try? await Task.sleep(for: .milliseconds(40))
        }
        let (down, up): (CGEventType, CGEventType) = switch button {
        case .right: (.rightMouseDown, .rightMouseUp)
        case .left: (.leftMouseDown, .leftMouseUp)
        default: (.otherMouseDown, .otherMouseUp)
        }
        for i in 1...max(1, min(count, 3)) {
            guard !Task.isCancelled else { return }
            guard post(down, p, button: button, flags: flags, clicks: i, pressure: 1) else { return }
            press.begin(up, button, flags, i)
            try? await Task.sleep(for: .milliseconds(positioned ? 12 : 35))
            press.release(at: p)
            if i < count { try? await Task.sleep(for: .milliseconds(70)) }
        }
    }

    /// One continuous pen stroke through `points` (already smoothed/resampled): press, drag at `speed` points/second, release.
    static func stroke(_ points: [CGPoint], flags: CGEventFlags = [], speed: Double = 900, button: CGMouseButton = .left, owner: Press? = nil) async {
        let press = owner ?? Press()
        guard let first = points.first else { return }
        guard await glide(to: first) else { return }
        let (down, drag, up): (CGEventType, CGEventType, CGEventType) = button == .right
            ? (.rightMouseDown, .rightMouseDragged, .rightMouseUp) : (.leftMouseDown, .leftMouseDragged, .leftMouseUp)
        guard !Task.isCancelled, post(down, first, button: button, flags: flags, pressure: 1) else { return }
        press.begin(up, button, flags)
        try? await Task.sleep(for: .milliseconds(30))
        var prev = first
        var debt = 0.0
        for p in points.dropFirst() {
            guard !Task.isCancelled, post(drag, p, button: button, flags: flags, pressure: 1) else { break }
            debt += Double(hypot(p.x - prev.x, p.y - prev.y)) / max(100, speed)
            if debt >= 0.008 { try? await Task.sleep(for: .milliseconds(Int(debt * 1000))); debt = 0 }   // ~120 Hz
            prev = p
        }
        try? await Task.sleep(for: .milliseconds(20))
        press.release(at: prev)
    }

    /// Drag and drop: press, hold (long-press to pick up), nudge past the drag threshold, glide with the button down,
    /// hover so the target highlights or springs open, release.
    static func dragDrop(from a: CGPoint, to b: CGPoint, flags: CGEventFlags = [], hold: Double = 0.15, owner: Press? = nil) async {
        let press = owner ?? Press()
        guard await glide(to: a) else { return }
        guard !Task.isCancelled, post(.leftMouseDown, a, flags: flags, pressure: 1) else { return }
        press.begin(.leftMouseUp, .left, flags)
        var arrived = false
        defer { press.release(at: arrived && !Task.isCancelled && !ScreenPrivacy.paused ? b : location) }
        try? await Task.sleep(for: .milliseconds(Int(max(0.05, min(hold, 3)) * 1000)))
        guard !Task.isCancelled, post(.leftMouseDragged, CGPoint(x: a.x + 5, y: a.y + 5), flags: flags, pressure: 1) else { return }
        try? await Task.sleep(for: .milliseconds(70))
        arrived = await glide(to: b, flags: flags, dragging: .left, speed: 0.7)
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// Smooth, precise scrolling in pixels (positive dy = show what's below), spread over a few frames with an ease-out
    /// like a trackpad flick, so lazy-loading pages and scroll-snapping lists keep up.
    static func scroll(dx: Int = 0, dy: Int, at p: CGPoint? = nil, speed: Double = 1) async {
        if let p {
            guard await glide(to: p, speed: speed) else { return }
        }
        guard ScreenPrivacy.allowsPress(at: p ?? location) else { return }
        let frames = max(4, min(24, (abs(dx) + abs(dy)) / 40))
        var doneX = 0, doneY = 0
        for i in 1...frames {
            guard !Task.isCancelled, !ScreenPrivacy.paused else { return }
            let f = Double(i) / Double(frames), eased = 1 - pow(1 - f, 3)
            let wantX = Int(Double(dx) * eased), wantY = Int(Double(dy) * eased)
            // Quartz: a positive wheel value scrolls content up, so "show below" is negative.
            if let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                               wheel1: Int32(-(wantY - doneY)), wheel2: Int32(-(wantX - doneX)), wheel3: 0) {
                e.setIntegerValueField(.eventSourceUserData, value: ScreenDriver.eventTag)
                e.post(tap: .cghidEventTap)
                KumoroInputTiming.current?.post()
            }
            doneX = wantX; doneY = wantY
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Holds modifier keys down around `body` (shift-click several items, option-drag to copy).
    /// Modifiers `withModifiers` is holding; mouse events carry exactly these plus their own.
    private static var holding: CGEventFlags = []

    static func withModifiers(_ flags: CGEventFlags, _ body: () async -> Void) async {
        guard !ScreenPrivacy.paused else { return }
        holding = holding.union(flags)
        defer { holding = [] }
        let keys: [(CGEventFlags, CGKeyCode)] = [(.maskShift, 56), (.maskCommand, 55), (.maskAlternate, 58), (.maskControl, 59)]
        let held = keys.filter { flags.contains($0.0) }
        var down: CGEventFlags = []
        for (f, code) in held {
            down.insert(f)
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
            e?.flags = down
            e?.setIntegerValueField(.eventSourceUserData, value: ScreenDriver.eventTag)
            e?.post(tap: .cghidEventTap)
        }
        await body()
        for (f, code) in held.reversed() {
            down.remove(f)
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            e?.flags = down
            e?.setIntegerValueField(.eventSourceUserData, value: ScreenDriver.eventTag)
            e?.post(tap: .cghidEventTap)
        }
    }
}

/// Scroll areas through Accessibility: which part of the window scrolls, how far down it is, and jumping straight to
/// the top or bottom (after MacOS-Use, which lists scrollable areas for the model).
enum ScrollAreas {
    /// The scroll area under a global Quartz point.
    @MainActor static func area(at p: CGPoint) -> AXUIElement? {
        guard var el = ScreenControls.element(at: p) else { return nil }
        for _ in 0..<30 {
            if ScreenControls.str(el, kAXRoleAttribute) == "AXScrollArea" { return el }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let p = parent else { return nil }
            el = p as! AXUIElement
        }
        return nil
    }

    /// 0 = top, 1 = bottom (nil when it doesn't scroll vertically).
    static func position(_ area: AXUIElement) -> Double? {
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(area, kAXVerticalScrollBarAttribute as CFString, &bar) == .success, let b = bar else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(b as! AXUIElement, kAXValueAttribute as CFString, &v) == .success else { return nil }
        // Some apps report NaN or a value outside 0…1 for a bar with nothing to scroll.
        guard let d = (v as? NSNumber)?.doubleValue, d.isFinite else { return nil }
        return min(1, max(0, d))
    }

    /// Jumps to the top (0) or bottom (1). True if the app accepted it.
    static func jump(_ area: AXUIElement, to value: Double) -> Bool {
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(area, kAXVerticalScrollBarAttribute as CFString, &bar) == .success, let b = bar else { return false }
        return AXUIElementSetAttributeValue(b as! AXUIElement, kAXValueAttribute as CFString, NSNumber(value: value)) == .success
    }
}
