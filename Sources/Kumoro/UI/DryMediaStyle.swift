import AppKit
import SwiftUI

/// Pencil, chalk and fineliner: pens that write straight onto the sheet. No taped notes, no chips, no glow. The strokes
/// are the same ones signature ink builds (InkStroke); what changes is how hard the hand presses and what the tip
/// leaves behind. Texture is one small tile per colour, so a stroke still costs a fill or two.
extension DrawingLayer {
    func drawDryMedia(_ g: inout GraphicsContext, elapsed: Double, windows: [(Double, Double)], transform: CGAffineTransform, scale sc: CGFloat) {
        let key = "\(Int(size.width))x\(Int(size.height))|\(viewBox)"
        let dark = paper?.isDark == true
        func progress(_ i: Int) -> Double {
            let (a, b) = windows[i]
            return reduceMotion ? 1 : max(0, min(1, (elapsed - a) / max(0.001, b - a)))
        }
        func eased(_ lin: Double) -> CGFloat { reduceMotion ? 1 : CGFloat(0.6 * (lin * lin * (3 - 2 * lin)) + 0.4 * lin) }

        // 1. Shading, and highlighter swipes, flat under the lines.
        for (i, shape) in shapes.enumerated() where shape.text == nil {
            let lin = progress(i)
            guard lin > 0 else { continue }
            if let fill = shape.fill, lin >= 1 {
                let ramp = reduceMotion ? 1 : max(0, min(1, (elapsed - windows[i].1) / 0.45))
                let path = shape.path.applying(transform)
                if shape.solidFill { drawArtwork(&g, path, shape, fill, reveal: ramp) }
                else { shade(&g, path, fill, reveal: ramp, seed: shape.id.hashValue, scale: sc, style: shape.fillStyle) }
            }
            if let c = shape.stroke, SketchbookPen.isMarker(c) {
                g.stroke(shape.path.applying(transform).trimmedPath(from: 0, to: eased(lin)), with: .color(c.opacity(dark ? 0.5 : 0.8)),
                         style: StrokeStyle(lineWidth: max(2, shape.width * sc), lineCap: .butt, lineJoin: .round))
            }
        }

        // 2. The lines.
        for (i, shape) in shapes.enumerated() where shape.text == nil {
            let lin = progress(i)
            guard lin > 0, let c = shape.stroke, !SketchbookPen.isMarker(c) else { continue }
            let raw = KumoroReadable.RGB(c) ?? .init(0.12, 0.12, 0.12)
            let rgb = KumoroReadable.line(raw, style, paper)
            if style == .fineliner || !shape.dash.isEmpty {
                fineLine(&g, shape, rgb.color, to: eased(lin), transform: transform, scale: sc)
                continue
            }
            guard let ink = cache.stroke(for: shape, key: key, transform: transform, scale: sc) else { continue }
            let parts = ink.upTo(ink.total * eased(lin))
            guard !parts.isEmpty else { continue }
            let w = max(1.6, ink.width * (style == .chalk ? 1.02 : 0.68))
            if paper == nil { // Over your apps there's no paper to draw on, so each line brings its own pale edge.
                g.stroke(Self.centre(parts), with: .color(KumoroReadable.note.color.opacity(0.92)),
                         style: StrokeStyle(lineWidth: w + 5, lineCap: .round, lineJoin: .round))
            }
            let line = Self.pressed(parts, width: w, phase: ink.phase, give: style == .chalk ? 0.16 : 0.34)
            switch style {
            case .chalk:
                // A little dust beside the line, then the stick catching the board.
                g.fill(Self.pressed(parts, width: w * 2.1, phase: ink.phase + 1, give: 0.4), with: KumoroGrainTile.shading(rgb, .dust))
                g.fill(line, with: KumoroGrainTile.shading(rgb, .chalk))
            default:
                // Light construction pass a hair off the line, the line itself, then its darker heart where the hand leans in.
                if ink.total > 40 {
                    g.stroke(Self.roughPass(parts, amp: min(2.2, max(1, w * 0.62)), phase: ink.phase + 0.7), with: .color(rgb.color.opacity(0.3)),
                             style: StrokeStyle(lineWidth: max(0.7, w * 0.3), lineCap: .round, lineJoin: .round))
                }
                g.fill(line, with: KumoroGrainTile.shading(rgb, .graphite))
                g.fill(Self.pressed(parts, width: w * 0.5, phase: ink.phase * 1.7, give: 0.7), with: KumoroGrainTile.shading(rgb, .graphite))
            }
        }

        // 3. The writing.
        for (i, shape) in shapes.enumerated() {
            guard let text = shape.text else { continue }
            let lin = progress(i)
            if lin > 0 { letter(&g, shape, text, progress: lin, transform: transform, scale: sc) }
        }
    }

    // MARK: pieces

    /// A stroke whose width follows the hand: `give` is how much the pressure wanders (0 an even line).
    static func pressed(_ parts: [[InkStroke.Pt]], width: CGFloat, phase: Double, give: CGFloat) -> Path {
        var out = Path()
        for pts in parts where pts.count > 1 {
            var left: [CGPoint] = [], right: [CGPoint] = []
            left.reserveCapacity(pts.count); right.reserveCapacity(pts.count)
            for i in pts.indices {
                let a = pts[max(i - 1, 0)].p, b = pts[min(i + 1, pts.count - 1)].p
                let d = max(0.001, hypot(b.x - a.x, b.y - a.y))
                let nx = -(b.y - a.y) / d, ny = (b.x - a.x) / d
                let h = width / 2 * pts[i].w * pressure(at: pts[i].s, phase: phase, give: give)
                left.append(CGPoint(x: pts[i].p.x + nx * h, y: pts[i].p.y + ny * h))
                right.append(CGPoint(x: pts[i].p.x - nx * h, y: pts[i].p.y - ny * h))
            }
            out.move(to: left[0])
            for p in left.dropFirst() { out.addLine(to: p) }
            for p in right.reversed() { out.addLine(to: p) }
            out.closeSubpath()
        }
        return out
    }

    /// How hard the hand presses this far along a stroke: slow swells with a quicker tremble on top, never lifting off.
    static func pressure(at s: CGFloat, phase: Double, give: CGFloat) -> CGFloat {
        let q = Double(s)
        return max(0.35, 1 + give * CGFloat(0.7 * sin(q / 47 + phase * 2.1) + 0.3 * sin(q / 13 + phase)))
    }

    private static func centre(_ parts: [[InkStroke.Pt]]) -> Path {
        var p = Path()
        for pts in parts where pts.count > 1 { p.move(to: pts[0].p); for q in pts.dropFirst() { p.addLine(to: q.p) } }
        return p
    }

    /// An even line that goes exactly where it was put (technical drawings, graphs, and anything dashed).
    private func fineLine(_ g: inout GraphicsContext, _ shape: DrawShape, _ color: Color, to end: CGFloat, transform: CGAffineTransform, scale sc: CGFloat) {
        let full = shape.path.applying(transform)
        let path = end >= 1 ? full : full.trimmedPath(from: 0, to: end)
        let w = max(1.3, min(5, shape.width * sc * 0.62))
        let dash = shape.dash.map { $0 * sc }
        if paper == nil {
            g.stroke(path, with: .color(KumoroReadable.note.color.opacity(0.92)), style: StrokeStyle(lineWidth: w + 4.5, lineCap: .round, lineJoin: .round))
        }
        g.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round, dash: dash))
    }

    /// Shading: pencil strokes laid side by side (crossed for a dark fill), the side of the chalk, or ruled hatching.
    private func shade(_ g: inout GraphicsContext, _ path: Path, _ fill: Color, reveal: Double, seed: Int, scale sc: CGFloat, style fillStyle: FillStyle) {
        let r = path.boundingRect
        guard r.width > 2, r.height > 2, reveal > 0, let raw = KumoroReadable.RGB(fill) else { return }
        let base = paper?.tone ?? KumoroReadable.note
        let dark = paper?.isDark == true
        // A tint chosen for white paper is deepened until it shows here, and no further: it's behind the words.
        let tint = KumoroReadable.fit(KumoroReadable.medium(raw, style, dark: dark), on: base, atLeast: Self.shadeRatio)
        let heavy = KumoroReadable.contrast(raw, .white) > 6 && !dark
        g.drawLayer { l in
            l.clip(to: path, style: fillStyle)
            if paper == nil { l.fill(path, with: .color(base.color.opacity(0.75 * reveal)), style: fillStyle) }
            l.opacity = reveal
            l.fill(path, with: .color(tint.color.opacity(Self.washAlpha(style))), style: fillStyle)
            if style == .chalk { l.fill(path, with: KumoroGrainTile.shading(tint, .side), style: fillStyle) }
            l.opacity = 1
            let ruled = style == .fineliner
            let gap = max(ruled ? 7 : 4.5, (ruled ? 9 : 5.5) * sc)
            let angle = ruled ? -.pi / 4 : -0.9 + Double(abs(seed % 9)) / 50
            let lines = Self.hatching(r, angle: angle, gap: gap, uneven: ruled ? 0 : 1, seed: seed, reveal: reveal)
            switch style {
            case .fineliner: l.stroke(lines, with: .color(tint.color.opacity(0.5)), lineWidth: 0.9)
            case .chalk: break
            default:
                l.stroke(lines, with: KumoroGrainTile.shading(tint, .graphite), style: StrokeStyle(lineWidth: max(1.5, 2.2 * sc), lineCap: .round))
                if heavy {
                    l.stroke(Self.hatching(r, angle: angle + 1.15, gap: gap * 1.25, uneven: 1, seed: seed &+ 7, reveal: reveal),
                             with: KumoroGrainTile.shading(tint, .graphite), style: StrokeStyle(lineWidth: max(1.3, 1.8 * sc), lineCap: .round))
                }
            }
        }
    }

    /// How far a fill's colour may stand out from the paper: enough to see, not enough to fight the writing.
    static let shadeRatio = 1.6
    static func washAlpha(_ ink: DrawingStyle) -> Double { ink == .fineliner ? 0.12 : 0.16 }

    /// Parallel strokes across a box; `uneven` lets each start, end and lean a little differently, like a hand.
    static func hatching(_ r: CGRect, angle: Double, gap: CGFloat, uneven: CGFloat, seed: Int, reveal: Double) -> Path {
        var p = Path()
        guard gap > 0.5 else { return p }
        let dx = CGFloat(cos(angle)), dy = CGFloat(sin(angle)), half = hypot(r.width, r.height) / 2
        let count = min(600, Int(half * 2 / gap))
        for k in 0..<max(0, Int(ceil(Double(count) * min(1, reveal)))) {
            let lean = uneven * CGFloat(sin(Double(k) * 1.7 + Double(seed % 97))) * 1.8
            let o = -half + CGFloat(k) * gap + uneven * CGFloat(sin(Double(k) * 2.9)) * gap * 0.22
            p.move(to: CGPoint(x: r.midX - dy * o - dx * half, y: r.midY + dx * o - dy * half + lean))
            p.addLine(to: CGPoint(x: r.midX - dy * o + dx * half, y: r.midY + dx * o + dy * half - lean))
        }
        return p
    }

    /// Icons and illustrations keep their colours, softened to sit with the hand-drawn parts and lifted off a dark board.
    private func drawArtwork(_ g: inout GraphicsContext, _ path: Path, _ shape: DrawShape, _ fill: Color, reveal: Double) {
        guard let raw = KumoroReadable.RGB(fill) else { return }
        let base = paper?.tone ?? KumoroReadable.note
        let shown = paper?.isDark == true ? KumoroReadable.fit(raw, on: base, atLeast: 2.2) : raw
        let alpha = NSColor(fill).usingColorSpace(.sRGB).map { Double($0.alphaComponent) } ?? 1
        g.opacity = reveal * alpha
        if style == .fineliner { g.fill(path, with: .color(shown.color), style: shape.fillStyle) }
        else {
            g.fill(path, with: .color(shown.color.opacity(0.42)), style: shape.fillStyle)
            g.fill(path, with: KumoroGrainTile.shading(shown, style == .chalk ? .chalk : .graphite), style: shape.fillStyle)
        }
        g.opacity = 1
    }

    /// A word written on the sheet itself, over a lightly rubbed-out patch so ruling and shading don't run through it.
    /// With no sheet it goes on a plain slip of paper.
    private func letter(_ g: inout GraphicsContext, _ shape: DrawShape, _ text: String, progress p: Double, transform: CGAffineTransform, scale sc: CGFloat) {
        var pt = shape.textPoint.applying(transform)
        let fontSize = max(13, shape.fontSize * sc * (style == .fineliner ? 0.88 : 1.02))
        let font: Font = Self.dryFont(style).map { .custom($0, size: fontSize) } ?? .system(size: fontSize, weight: .medium, design: .rounded)
        let raw = shape.fill.flatMap(KumoroReadable.RGB.init) ?? .init(0.12, 0.12, 0.12)
        let rgb = KumoroReadable.word(raw, style, paper)
        let full = g.resolve(Text(text).font(font))
        let box = full.measure(in: CGSize(width: min(size.width * 0.6, 640), height: size.height))
        let shift = box.width * (shape.anchor == 1 ? 0.5 : shape.anchor == 2 ? 1 : 0)
        let left = pt.x - shift
        pt.x += min(max(14, left), size.width - box.width - 14) - left
        pt.y = min(max(box.height + 12, pt.y), size.height - 10)
        // SVG text sits on its baseline; the box hangs from its top.
        let origin = CGPoint(x: pt.x - shift, y: pt.y - box.height + (paper == nil ? 0 : fontSize * 0.22))
        let back = CGRect(origin: origin, size: box).insetBy(dx: paper == nil ? -11 : -5, dy: paper == nil ? -6 : -1)
        let tilt = style == .fineliner || reduceMotion ? 0 : Double(abs(shape.id.hashValue % 17)) / 10 - 0.8
        g.drawLayer { l in
            l.translateBy(x: back.midX, y: back.midY)
            l.rotate(by: .degrees(tilt))
            l.translateBy(x: -back.midX, y: -back.midY)
            l.opacity = reduceMotion ? 1 : min(1, p * 4)
            if shape.bare {
            } else if let paper {
                l.fill(Path(roundedRect: back, cornerRadius: back.height * 0.4), with: .color(paper.tone.color.opacity(Self.patchAlpha)))
            } else {
                l.drawLayer { s in
                    s.addFilter(.shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2))
                    s.fill(Path(roundedRect: back, cornerRadius: 3), with: .color(KumoroReadable.note.color))
                }
            }
            l.opacity = 1
            // Written out letter by letter.
            let shown = reduceMotion ? text.count : max(1, Int(ceil(Double(text.count) * min(1, p * 1.25))))
            var part = l.resolve(Text(String(text.prefix(shown))).font(font))
            part.shading = style == .fineliner ? .color(rgb.color) : KumoroGrainTile.shading(rgb, .lettering)
            l.draw(part, at: origin, anchor: .topLeading)
        }
    }

    /// How much of what's behind a word is rubbed out.
    static let patchAlpha = 0.8

    /// Each pen has its own hand.
    static func dryFont(_ ink: DrawingStyle) -> String? {
        switch ink {
        case .fineliner: KumoroAssets.handwriting(.technical)
        case .chalk: KumoroAssets.handwriting(.heading)
        default: KumoroAssets.handwriting(.note)
        }
    }
}

/// How a sketchbook note is held, to match its sheet. Over your apps it's a plain slip of paper.
extension DrawingLayer {
    func holdNote(_ g: inout GraphicsContext, _ note: CGRect, tilt: Double) {
        switch paper?.hold {
        case .tape:
            KumoroPaperView.tape(&g, at: CGPoint(x: note.midX, y: note.minY - 0.6), length: min(54, max(28, note.width * 0.36)), width: 13,
                                  degrees: -3 - tilt * 0.6, color: Color(red: 1, green: 0.83, blue: 0.42), opacity: 0.78)
        case .pins: KumoroPaperView.pin(&g, at: CGPoint(x: note.midX, y: note.minY + 1), radius: 4.5, color: Color(red: 0.84, green: 0.22, blue: 0.24))
        case .frame: KumoroPaperView.pin(&g, at: CGPoint(x: note.midX, y: note.minY + 2), radius: 5.5, color: Color(white: 0.42))
        default: break
        }
    }
}

/// What a tip leaves on paper: a small tile of its colour with the gaps the paper's tooth makes. One per colour and tip.
@MainActor enum KumoroGrainTile {
    enum Tip: Hashable { case graphite, chalk, dust, side, lettering }

    /// The least and most cover each tip leaves (alpha), and how often it skips altogether.
    nonisolated static func cover(_ tip: Tip) -> (low: Double, high: Double, skip: Double) {
        switch tip {
        case .graphite: (0.5, 0.98, 0.1)
        case .chalk: (0.62, 1, 0.13)
        case .dust: (0, 0.2, 0.55)
        case .side: (0, 0.3, 0.45)
        case .lettering: (0.84, 1, 0)
        }
    }

    private struct Key: Hashable { let color: KumoroReadable.RGB; let tip: Tip }
    private static var tiles: [Key: Image] = [:]
    nonisolated private static let side = 192

    static func shading(_ c: KumoroReadable.RGB, _ tip: Tip) -> GraphicsContext.Shading {
        let key = Key(color: c, tip: tip)
        if let hit = tiles[key] { return .tiledImage(hit) }
        guard let cg = image(c, tip) else { return .color(c.color) }
        // Two pixels to a point, so the grain is as fine as a real pencil's on a Retina screen.
        let tile = Image(decorative: cg, scale: 2)
        if tiles.count > 80 { tiles.removeAll() }
        tiles[key] = tile
        return .tiledImage(tile)
    }

    nonisolated static func image(_ c: KumoroReadable.RGB, _ tip: Tip) -> CGImage? {
        let n = side, (low, high, skip) = cover(tip)
        var grain = KumoroGrain(seed: 0x9E37_79B9)
        // Two sizes of noise, wrapped at the edges so the tile doesn't show: the tooth, and the specks in it.
        let coarse = tip == .graphite || tip == .lettering ? 3 : 4, cells = n / coarse
        let tooth = (0..<(cells * cells)).map { _ in Double(grain.next()) }
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let fx = Double(x) / Double(coarse), fy = Double(y) / Double(coarse)
                let x0 = Int(fx) % cells, y0 = Int(fy) % cells, x1 = (x0 + 1) % cells, y1 = (y0 + 1) % cells
                let tx = fx - fx.rounded(.down), ty = fy - fy.rounded(.down)
                let smooth = (tooth[y0 * cells + x0] * (1 - tx) + tooth[y0 * cells + x1] * tx) * (1 - ty)
                    + (tooth[y1 * cells + x0] * (1 - tx) + tooth[y1 * cells + x1] * tx) * ty
                let v = smooth * 0.65 + Double(grain.next()) * 0.35
                let a = v < skip + 0.12 ? low * (skip > 0 ? 0.35 : 1) : low + (high - low) * min(1, (v - skip) / (0.75 - skip * 0.5))
                let i = (y * n + x) * 4
                px[i] = UInt8(max(0, min(255, c.r * a * 255)))
                px[i + 1] = UInt8(max(0, min(255, c.g * a * 255)))
                px[i + 2] = UInt8(max(0, min(255, c.b * a * 255)))
                px[i + 3] = UInt8(max(0, min(255, a * 255)))
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}
