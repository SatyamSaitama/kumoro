import AppKit
import SwiftUI

/// How the companion's drawings look on screen.
enum DrawingStyle: String, Codable, CaseIterable, Identifiable {
    /// Kumoro's own hand: pen-pressure strokes that thin out at the ends, a slight wobble, a soft glow with a halo that
    /// keeps them readable over any app, a glowing pen tip, and handwritten labels that are written out.
    case signature
    /// Plain even lines.
    case classic
    /// An illustrator's sketchbook: inked outlines gone over twice, pencil hatching, highlighter, paper notes.
    case sketchbook
    /// A clean design-tool look: smooth gradient lines, soft shadows, gradient fills and rounded label chips.
    case studio
    /// Graphite on paper: grainy lines that press harder and lighter, shading in strokes, writing straight on the sheet.
    case pencil
    /// A stick of chalk on a board: broad, dusty lines.
    case chalk
    /// A fine technical pen: thin, exact lines and drafting letters.
    case fineliner

    var id: String { rawValue }
    var title: String {
        switch self {
        case .signature: "Signature ink"
        case .classic: "Classic"
        case .sketchbook: "Sketchbook"
        case .studio: "Studio"
        case .pencil: "Pencil"
        case .chalk: "Chalk"
        case .fineliner: "Fineliner"
        }
    }
}

/// One shape, ready to draw in signature ink: its path flattened to points (in screen space), with the widths of a pen
/// stroke that thins at both ends. Built once per shape and size, then only trimmed as the stroke is drawn.
final class InkStroke {
    struct Pt { var p: CGPoint; var s: CGFloat; var w: CGFloat }

    var subs: [[Pt]] = []
    var total: CGFloat = 0
    let width: CGFloat
    let color: Color?
    let halo: Color
    let dash: [CGFloat]
    let phase: Double

    init?(_ shape: DrawShape, transform: CGAffineTransform, scale sc: CGFloat) {
        width = max(1.8, shape.width * sc)
        dash = shape.dash.map { $0 * sc }
        phase = Double(abs(shape.id.hashValue) % 628) / 100
        color = shape.exactColor ? shape.stroke : shape.stroke.map(Self.tuned)
        halo = Self.isDark(shape.stroke) ? Color.white.opacity(0.5) : Color.black.opacity(0.3)
        guard shape.stroke != nil else { return }
        for raw in Self.flatten(shape.path.applying(transform)) where raw.count > 1 {
            var pts: [Pt] = []
            var s: CGFloat = 0
            for (i, p) in raw.enumerated() {
                if i > 0 { s += hypot(p.x - raw[i - 1].x, p.y - raw[i - 1].y) }
                pts.append(Pt(p: p, s: s, w: 1))
            }
            let len = s
            let closed = hypot(raw[0].x - raw.last!.x, raw[0].y - raw.last!.y) < 2
            for i in pts.indices {
                // A pen hand drifts a little: a slow wobble off the true line, never on short strokes (arrow heads).
                if len > 50, dash.isEmpty {
                    let amp = min(1.3, width * 0.28)
                    let q = pts[i].s
                    let off = amp * (sin(Double(q) / 38 + phase) + 0.55 * sin(Double(q) / 17 + phase * 1.7))
                    let j = min(i + 1, pts.count - 1), k = max(j - 1, 0)
                    let dx = pts[j].p.x - pts[k].p.x, dy = pts[j].p.y - pts[k].p.y, d = max(0.001, hypot(dx, dy))
                    pts[i].p.x += CGFloat(off) * -dy / d
                    pts[i].p.y += CGFloat(off) * dx / d
                }
                // Pressure: fuller in the middle, light at the ends (closed shapes just swell and ease).
                let q = pts[i].s
                let swell = 1 + 0.1 * sin(Double(q) / 55 + phase * 2.3)
                var f = swell
                if len >= 60, !closed {
                    let tl = min(len * 0.2, 30)
                    let e = min(q, len - q) / tl
                    let t = max(0, min(1, e))
                    f *= 0.38 + 0.62 * (t * t * (3 - 2 * t))
                }
                pts[i].w = CGFloat(f)
            }
            subs.append(pts)
            total += len
        }
        if subs.isEmpty { return nil }
    }

    /// The points up to `length` along the stroke, for each sub-path that has been reached.
    func upTo(_ length: CGFloat) -> [[Pt]] {
        var out: [[Pt]] = []
        var base: CGFloat = 0
        for sub in subs {
            let len = sub.last?.s ?? 0
            defer { base += len }
            let local = length - base
            if local <= 0 { break }
            if local >= len { out.append(sub); continue }
            var part = sub.filter { $0.s <= local }
            if let last = part.last, let next = sub.first(where: { $0.s > local }), next.s > last.s {
                let t = (local - last.s) / (next.s - last.s)
                part.append(Pt(p: CGPoint(x: last.p.x + (next.p.x - last.p.x) * t, y: last.p.y + (next.p.y - last.p.y) * t), s: local, w: last.w + (next.w - last.w) * t))
            }
            if part.count > 1 { out.append(part) }
            break
        }
        return out
    }

    /// The pen stroke as one filled outline, and its centre line.
    func shapes(_ parts: [[Pt]]) -> (ribbon: Path, caps: Path, centre: Path) {
        var ribbon = Path(), caps = Path(), centre = Path()
        for pts in parts where pts.count > 1 {
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in pts.indices {
                let a = pts[max(i - 1, 0)].p, b = pts[min(i + 1, pts.count - 1)].p
                let d = max(0.001, hypot(b.x - a.x, b.y - a.y))
                let nx = -(b.y - a.y) / d, ny = (b.x - a.x) / d
                let h = width * pts[i].w / 2
                left.append(CGPoint(x: pts[i].p.x + nx * h, y: pts[i].p.y + ny * h))
                right.append(CGPoint(x: pts[i].p.x - nx * h, y: pts[i].p.y - ny * h))
            }
            ribbon.move(to: left[0])
            for p in left.dropFirst() { ribbon.addLine(to: p) }
            for p in right.reversed() { ribbon.addLine(to: p) }
            ribbon.closeSubpath()
            for end in [pts.first!, pts.last!] {
                let r = width * end.w / 2
                caps.addEllipse(in: CGRect(x: end.p.x - r, y: end.p.y - r, width: 2 * r, height: 2 * r))
            }
            centre.move(to: pts[0].p)
            for p in pts.dropFirst() { centre.addLine(to: p.p) }
        }
        return (ribbon, caps, centre)
    }

    // MARK: path → points

    /// One sample about every 5 points of the control polygon.
    private static func steps(along points: [CGPoint]) -> Int {
        var length: CGFloat = 0
        for (a, b) in zip(points, points.dropFirst()) { length += hypot(b.x - a.x, b.y - a.y) }
        return max(4, min(60, Int(length / 5)))
    }

    /// Curves and long lines sampled about every 5 points, so the wobble has something to bend.
    static func flatten(_ path: Path) -> [[CGPoint]] {
        var subs: [[CGPoint]] = []
        var cur: [CGPoint] = []
        var start = CGPoint.zero, last = CGPoint.zero
        func line(to p: CGPoint) {
            let n = max(1, Int(hypot(p.x - last.x, p.y - last.y) / 5))
            for i in 1...n { let t = CGFloat(i) / CGFloat(n); cur.append(CGPoint(x: last.x + (p.x - last.x) * t, y: last.y + (p.y - last.y) * t)) }
            last = p
        }
        func flush() { if cur.count > 1 { subs.append(cur) }; cur = [] }
        path.forEach { (el: Path.Element) -> Void in
            switch el {
            case .move(let p): flush(); cur = [p]; start = p; last = p
            case .line(let p): line(to: p)
            case .quadCurve(let p, let c):
                let p0 = last, n = steps(along: [p0, c, p])
                for i in 1...n { cur.append(Gestures.bezier([p0, c, p], CGFloat(i) / CGFloat(n))) }
                last = p
            case .curve(let p, let c1, let c2):
                let p0 = last, n = steps(along: [p0, c1, c2, p])
                for i in 1...n { cur.append(Gestures.bezier([p0, c1, c2, p], CGFloat(i) / CGFloat(n))) }
                last = p
            case .closeSubpath: if last != start { line(to: start) }; flush()
            }
        }
        flush()
        return subs
    }

    // MARK: colour

    /// Vivid colours come out a touch softer and brighter, so they glow on a dark app and still read on a light one;
    /// black, white and grey stay as they are.
    static func tuned(_ c: Color) -> Color {
        guard let n = NSColor(c).usingColorSpace(.sRGB) else { return c }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        n.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.12 { return c }
        return Color(hue: Double(h), saturation: Double(min(s, 0.8)), brightness: Double(max(b, 0.92)), opacity: Double(a))
    }

    static func isDark(_ c: Color?) -> Bool {
        guard let c, let n = NSColor(c).usingColorSpace(.sRGB) else { return false }
        return 0.299 * n.redComponent + 0.587 * n.greenComponent + 0.114 * n.blueComponent < 0.35
    }

    /// The handwriting face for labels, if this Mac has it (it ships with macOS).
    static let handFont: String? = NSFont(name: "BradleyHandITCTT-Bold", size: 12) != nil ? "BradleyHandITCTT-Bold" : nil
}

/// Keeps each shape's built stroke while the drawing is on screen (rebuilt if the screen size changes).
final class InkCache {
    private var strokes: [UUID: InkStroke?] = [:]
    private var key = ""
    func stroke(for shape: DrawShape, key k: String, transform: CGAffineTransform, scale: CGFloat) -> InkStroke? {
        if k != key { strokes = [:]; key = k }
        if let s = strokes[shape.id] { return s }
        let built = InkStroke(shape, transform: transform, scale: scale)
        strokes[shape.id] = .some(built)
        return built
    }
}

extension DrawingLayer {
    /// Signature ink: pressure strokes with a halo and glow, a glowing pen tip while a stroke is being drawn, and labels
    /// written out in a handwriting face on a soft dark backing.
    func drawSignature(_ g: inout GraphicsContext, elapsed: Double, windows: [(Double, Double)], transform: CGAffineTransform, scale sc: CGFloat) {
        let key = "\(Int(size.width))x\(Int(size.height))|\(viewBox)"
        for (i, shape) in shapes.enumerated() {
            let (a, b) = windows[i]
            let lin = reduceMotion ? 1 : max(0, min(1, (elapsed - a) / max(0.001, b - a)))
            guard lin > 0 else { continue }
            // Slow at the very start and end of a stroke, like a hand.
            let p = reduceMotion ? 1 : CGFloat(0.6 * (lin * lin * (3 - 2 * lin)) + 0.4 * lin)

            if let text = shape.text { drawLabel(&g, shape, text, progress: lin, transform: transform, scale: sc); continue }

            if let fill = shape.fill, lin >= 1 {
                let ramp = reduceMotion ? 1 : max(0, min(1, (elapsed - b) / 0.3))
                g.opacity = ramp
                g.fill(shape.path.applying(transform), with: .color(InkStroke.tuned(fill)))
                g.opacity = 1
            }
            guard let ink = cache.stroke(for: shape, key: key, transform: transform, scale: sc), let color = ink.color else { continue }
            let parts = ink.upTo(ink.total * p)
            guard !parts.isEmpty else { continue }
            let (ribbon, caps, centre) = ink.shapes(parts)

            if ink.dash.isEmpty {
                g.stroke(ribbon, with: .color(ink.halo), style: StrokeStyle(lineWidth: 3.2, lineJoin: .round))
                g.stroke(ribbon, with: .color(color.opacity(0.2)), style: StrokeStyle(lineWidth: ink.width * 1.4 + 5, lineCap: .round, lineJoin: .round))
                g.fill(ribbon, with: .color(color))
                g.fill(caps, with: .color(color))
                g.stroke(centre, with: .color(.white.opacity(0.32)), style: StrokeStyle(lineWidth: max(0.8, ink.width * 0.24), lineCap: .round, lineJoin: .round))
            } else {
                let st = StrokeStyle(lineWidth: ink.width, lineCap: .round, lineJoin: .round, dash: ink.dash)
                g.stroke(centre, with: .color(ink.halo), style: StrokeStyle(lineWidth: ink.width + 3, lineCap: .round, lineJoin: .round, dash: ink.dash))
                g.stroke(centre, with: .color(color), style: st)
            }

            // The pen tip: a small glowing point at the head of the stroke while it's being drawn, fading once it lifts.
            let lift = reduceMotion ? 0 : (lin < 1 ? 1 : max(0, 1 - (elapsed - b) / 0.35))
            if lift > 0, let head = parts.last?.last?.p {
                let r = max(5, ink.width * 1.6)
                g.opacity = lift
                g.fill(Path(ellipseIn: CGRect(x: head.x - r * 3, y: head.y - r * 3, width: r * 6, height: r * 6)),
                       with: .radialGradient(Gradient(colors: [color.opacity(0.55), color.opacity(0)]), center: head, startRadius: 0, endRadius: r * 3))
                g.fill(Path(ellipseIn: CGRect(x: head.x - r * 0.45, y: head.y - r * 0.45, width: r * 0.9, height: r * 0.9)), with: .color(.white))
                g.opacity = 1
            }
        }
    }

    private func drawLabel(_ g: inout GraphicsContext, _ shape: DrawShape, _ text: String, progress p: Double, transform: CGAffineTransform, scale sc: CGFloat) {
        var pt = shape.textPoint.applying(transform)
        let fontSize = shape.fontSize * sc * (InkStroke.handFont == nil ? 1 : 1.08)
        let font: Font = InkStroke.handFont.map { .custom($0, size: fontSize) } ?? .system(size: fontSize, weight: shape.bold ? .semibold : .regular, design: .rounded)
        let color = shape.fill?.opacity(1) ?? .white
        let full = g.resolve(Text(text).font(font).foregroundColor(color))
        let box = full.measure(in: CGSize(width: size.width, height: size.height))
        // Keep labels on screen: shift if they'd run off an edge (anchored start, middle or end).
        let left = pt.x - box.width * (shape.anchor == 1 ? 0.5 : shape.anchor == 2 ? 1 : 0)
        pt.x += min(max(10, left), size.width - box.width - 10) - left
        pt.y = min(max(box.height + 6, pt.y), size.height - 6)
        let origin = CGPoint(x: pt.x - box.width * (shape.anchor == 1 ? 0.5 : shape.anchor == 2 ? 1 : 0), y: pt.y - box.height)
        let back = CGRect(origin: origin, size: box).insetBy(dx: -9, dy: -3)
        let tilt = Double(abs(shape.id.hashValue) % 29) / 10 - 1.4   // each label sits a little off level, like handwriting
        g.drawLayer { l in
            l.translateBy(x: back.midX, y: back.midY)
            l.rotate(by: .degrees(reduceMotion ? 0 : tilt))
            l.translateBy(x: -back.midX, y: -back.midY)
            l.opacity = min(1, p * 4)
            let r = Path(roundedRect: back, cornerRadius: back.height / 2.4)
            l.fill(r, with: .color(.black.opacity(0.66)))
            l.stroke(r, with: .color(.white.opacity(0.14)), lineWidth: 0.6)
            l.opacity = 1
            // Written out letter by letter.
            let shown = reduceMotion ? text.count : max(1, Int(ceil(Double(text.count) * min(1, p * 1.25))))
            let part = l.resolve(Text(String(text.prefix(shown))).font(font).foregroundColor(color))
            l.draw(part, at: origin, anchor: .topLeading)
        }
    }
}
