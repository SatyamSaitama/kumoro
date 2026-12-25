import AppKit
import SwiftUI

/// Sketchbook pen: drawings look like they were made in an illustrator's sketchbook and laid over the screen.
/// Inked outlines with a second, rougher pass (the way a hand goes over a line twice), marker grain, a paper edge and a
/// soft shadow so they read over any app; fills become pencil hatching over a light wash; translucent strokes are
/// highlighter swipes; labels are written on paper notes, held the way their sheet is (taped, pinned, or just laid down).
extension DrawingLayer {
    func drawSketchbook(_ g: inout GraphicsContext, elapsed: Double, windows: [(Double, Double)], transform: CGAffineTransform, scale sc: CGFloat) {
        let key = "\(Int(size.width))x\(Int(size.height))|\(viewBox)"
        func progress(_ i: Int) -> Double {
            let (a, b) = windows[i]
            return reduceMotion ? 1 : max(0, min(1, (elapsed - a) / max(0.001, b - a)))
        }
        func eased(_ lin: Double) -> CGFloat { reduceMotion ? 1 : CGFloat(0.6 * (lin * lin * (3 - 2 * lin)) + 0.4 * lin) }

        // 1. Under everything, flat on the page: washes with hatching, and highlighter swipes.
        for (i, shape) in shapes.enumerated() where shape.text == nil {
            let lin = progress(i)
            guard lin > 0 else { continue }
            if let fill = shape.fill, lin >= 1 {
                let ramp = reduceMotion ? 1 : max(0, min(1, (elapsed - windows[i].1) / 0.45))
                if shape.solidFill {
                    // Artwork (an icon or illustration) keeps its real colours.
                    g.opacity = ramp
                    g.fill(shape.path.applying(transform), with: .color(fill), style: shape.fillStyle)
                    g.opacity = 1
                } else {
                    Self.hatch(&g, shape.path.applying(transform), color: fill, reveal: ramp, seed: shape.id.hashValue, scale: sc)
                }
            }
            guard let ink = cache.stroke(for: shape, key: key, transform: transform, scale: sc), let color = ink.color,
                  Self.isMarker(color) else { continue }
            let (ribbon, caps, _) = ink.shapes(ink.upTo(ink.total * eased(lin)))
            g.fill(ribbon, with: .color(color))
            g.fill(caps, with: .color(color))
        }

        // 2. The ink, on one layer that casts a single soft shadow.
        var tip: (CGPoint, Color, CGFloat, Double)?
        g.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(0.3), radius: 2.2 * max(0.6, sc), x: 0, y: 1.4))
            for (i, shape) in shapes.enumerated() where shape.text == nil {
                let lin = progress(i)
                guard lin > 0, let ink = cache.stroke(for: shape, key: key, transform: transform, scale: sc),
                      let color = ink.color, !Self.isMarker(color) else { continue }
                let parts = ink.upTo(ink.total * eased(lin))
                guard !parts.isEmpty else { continue }
                let (ribbon, caps, centre) = ink.shapes(parts)
                let edge = (paper?.tone.color ?? .white).opacity(0.94)
                if !ink.dash.isEmpty {
                    l.stroke(centre, with: .color(edge), style: StrokeStyle(lineWidth: ink.width + 4, lineCap: .round, lineJoin: .round, dash: ink.dash))
                    l.stroke(centre, with: .color(color), style: StrokeStyle(lineWidth: ink.width, lineCap: .round, lineJoin: .round, dash: ink.dash))
                } else {
                    // Paper edge, then the ink, a rougher second pass, and grain where the marker skipped.
                    l.stroke(ribbon, with: .color(edge), style: StrokeStyle(lineWidth: 4.2, lineJoin: .round))
                    l.stroke(caps, with: .color(edge), lineWidth: 4.2)
                    l.fill(ribbon, with: .color(color))
                    l.fill(caps, with: .color(color))
                    if ink.total > 24 {
                        l.stroke(Self.roughPass(parts, amp: min(2.4, max(0.9, ink.width * 0.42)), phase: ink.phase),
                                 with: .color(color.opacity(0.6)), style: StrokeStyle(lineWidth: max(1, ink.width * 0.34), lineCap: .round, lineJoin: .round))
                    }
                    l.stroke(centre, with: .color(.white.opacity(0.26)),
                             style: StrokeStyle(lineWidth: max(0.7, ink.width * 0.28), lineCap: .round, dash: [0.6, 3.4], dashPhase: CGFloat(ink.phase * 3)))
                }
                let lift = reduceMotion ? 0 : (lin < 1 ? 1 : max(0, 1 - (elapsed - windows[i].1) / 0.3))
                if lift > 0, let head = parts.last?.last?.p { tip = (head, color, ink.width, lift) }
            }
        }

        // The pen nib while a stroke is going down: a dark point with a little ink bloom.
        if let (head, color, w, lift) = tip {
            let r = max(3, w * 0.9)
            g.opacity = lift
            g.fill(Path(ellipseIn: CGRect(x: head.x - r * 2.4, y: head.y - r * 2.4, width: r * 4.8, height: r * 4.8)),
                   with: .radialGradient(Gradient(colors: [color.opacity(0.45), color.opacity(0)]), center: head, startRadius: 0, endRadius: r * 2.4))
            g.fill(Path(ellipseIn: CGRect(x: head.x - r * 0.5, y: head.y - r * 0.5, width: r, height: r)), with: .color(.white))
            g.opacity = 1
        }

        // 3. Notes on top.
        for (i, shape) in shapes.enumerated() {
            guard let text = shape.text else { continue }
            let lin = progress(i)
            guard lin > 0 else { continue }
            drawNote(&g, shape, text, progress: lin, transform: transform, scale: sc)
        }
    }

    /// A label written on a small paper note, a little off level.
    private func drawNote(_ g: inout GraphicsContext, _ shape: DrawShape, _ text: String, progress p: Double, transform: CGAffineTransform, scale sc: CGFloat) {
        var pt = shape.textPoint.applying(transform)
        let fontSize = max(13, shape.fontSize * sc)
        let font: Font = Self.noteFont.map { .custom($0, size: fontSize) } ?? .system(size: fontSize, weight: .semibold, design: .rounded)
        let ink = Self.noteInk(shape.fill)
        let full = g.resolve(Text(text).font(font).foregroundColor(ink))
        let box = full.measure(in: CGSize(width: min(size.width * 0.6, 640), height: size.height))
        let shift = box.width * (shape.anchor == 1 ? 0.5 : shape.anchor == 2 ? 1 : 0)
        let left = pt.x - shift
        pt.x += min(max(14, left), size.width - box.width - 14) - left
        pt.y = min(max(box.height + 12, pt.y), size.height - 10)
        let origin = CGPoint(x: pt.x - shift, y: pt.y - box.height)
        let paper = CGRect(origin: origin, size: box).insetBy(dx: -11, dy: -6)
        let tilt = Double(abs(shape.id.hashValue) % 31) / 10 - 1.5
        let appear = reduceMotion ? 1 : min(1, p * 4)
        g.drawLayer { l in
            l.translateBy(x: paper.midX, y: paper.midY)
            l.rotate(by: .degrees(reduceMotion ? 0 : tilt))
            l.translateBy(x: -paper.midX, y: -paper.midY)
            l.opacity = appear
            l.drawLayer { s in
                s.addFilter(.shadow(color: .black.opacity(0.32), radius: 5, x: 0, y: 2.5))
                s.fill(Path(roundedRect: paper, cornerRadius: 3.5), with: .color(Color(red: 1, green: 0.988, blue: 0.95)))
            }
            // A faint ruled line under the writing, like a page from a notebook.
            var rule = Path()
            rule.move(to: CGPoint(x: paper.minX + 6, y: paper.maxY - 5))
            rule.addLine(to: CGPoint(x: paper.maxX - 6, y: paper.maxY - 5))
            l.stroke(rule, with: .color(Color(red: 0.55, green: 0.68, blue: 0.9).opacity(0.35)), lineWidth: 0.8)
            holdNote(&l, paper, tilt: tilt)
            l.opacity = 1
            // Written out letter by letter.
            let shown = reduceMotion ? text.count : max(1, Int(ceil(Double(text.count) * min(1, p * 1.25))))
            let part = l.resolve(Text(String(text.prefix(shown))).font(font).foregroundColor(ink))
            l.draw(part, at: origin, anchor: .topLeading)
        }
    }

    // MARK: pieces

    /// Translucent ink is a highlighter: it goes on flat, under the outlines, with no edge or shadow.
    static func isMarker(_ c: Color) -> Bool { SketchbookPen.isMarker(c) }

    /// Dark ink on paper: the label's own colour when it's dark enough to read on paper, else graphite.
    static func noteInk(_ c: Color?) -> Color {
        let graphite = Color(red: 0.14, green: 0.14, blue: 0.19)
        guard let c, let n = NSColor(c).usingColorSpace(.sRGB) else { return graphite }
        let lum = 0.299 * n.redComponent + 0.587 * n.greenComponent + 0.114 * n.blueComponent
        guard lum < 0.62 else { return graphite }
        // Vivid colours darkened a little so they hold up as ink on paper.
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        n.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: Double(h), saturation: Double(min(1, s * 1.05)), brightness: Double(min(b, 0.62)))
    }

    /// Caveat (bundled, SIL OFL) when the notes assets are there; otherwise macOS's own handwriting faces.
    static let noteFont: String? = KumoroAssets.handwriting(.note)
        ?? ["Noteworthy-Bold", "MarkerFelt-Wide", "BradleyHandITCTT-Bold"].first { NSFont(name: $0, size: 12) != nil }

    /// The line a second time, a little off: offset along its normal by a slow, uneven drift.
    static func roughPass(_ parts: [[InkStroke.Pt]], amp: CGFloat, phase: Double) -> Path {
        var path = Path()
        for pts in parts where pts.count > 1 {
            for i in pts.indices {
                let a = pts[max(i - 1, 0)].p, b = pts[min(i + 1, pts.count - 1)].p
                let d = max(0.001, hypot(b.x - a.x, b.y - a.y))
                let q = Double(pts[i].s)
                let off = amp * CGFloat(0.75 * sin(q / 23 + phase * 3.1) + 0.4 * sin(q / 8.5 + phase * 1.3))
                let p = CGPoint(x: pts[i].p.x - (b.y - a.y) / d * off, y: pts[i].p.y + (b.x - a.x) / d * off)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
        }
        return path
    }

    /// Pencil hatching inside a shape over a light wash; lines go down one after another as `reveal` goes 0 → 1.
    static func hatch(_ g: inout GraphicsContext, _ shape: Path, color: Color, reveal: Double, seed: Int, scale sc: CGFloat) {
        let r = shape.boundingRect
        guard r.width > 2, r.height > 2, reveal > 0 else { return }
        let base = (NSColor(color).usingColorSpace(.sRGB)?.alphaComponent ?? 1)
        let tint = color.opacity(1)
        g.drawLayer { l in
            l.clip(to: shape)
            l.opacity = reveal
            l.fill(shape, with: .color(tint.opacity(min(0.22, 0.08 + base * 0.3))))
            l.opacity = 1
            let angle = -0.82 + Double(abs(seed) % 9) / 60
            let dx = CGFloat(cos(angle)), dy = CGFloat(sin(angle))
            let nx = -dy, ny = dx
            let c = CGPoint(x: r.midX, y: r.midY), half = hypot(r.width, r.height) / 2
            let gap = max(5, 7 * sc)
            let count = Int(half * 2 / gap)
            let shown = Int(ceil(Double(count) * min(1, reveal)))
            var lines = Path()
            for k in 0..<max(0, shown) {
                let o = -half + CGFloat(k) * gap
                let wob = CGFloat(sin(Double(k) * 1.7 + Double(seed % 97)) * 1.4)
                let p0 = CGPoint(x: c.x + nx * o - dx * half, y: c.y + ny * o - dy * half + wob)
                let p1 = CGPoint(x: c.x + nx * o + dx * half, y: c.y + ny * o + dy * half - wob)
                lines.move(to: p0)
                lines.addLine(to: p1)
            }
            l.stroke(lines, with: .color(tint.opacity(min(0.75, 0.4 + base))), style: StrokeStyle(lineWidth: max(1.1, 1.5 * sc), lineCap: .round))
        }
    }
}
