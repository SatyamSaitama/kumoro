import AppKit
import SwiftUI

/// What the overlay draws, in Kumoro's ink: marks turned into pen strokes, and free sketches. All in global Quartz
/// points (top-left origin of the primary display); each screen's overlay maps its own part.
struct KumoroInk {
    /// A sheet of paper laid over the screen for a lesson (global Quartz points), drawn under the sketch.
    var paper: CGRect? = nil { didSet { model = nil } }
    /// The 3D model standing on that sheet; it goes when the sheet does.
    var model: KumoroModelShow? = nil
    var marks: [DrawShape] = []
    /// An answer written over your apps in chalk: white words where the screen is dark, charcoal ones where it's light.
    var onDark: [DrawShape] = []
    var onLight: [DrawShape] = []
    var marksAt = Date()
    var sketch: [DrawShape] = []
    var sketchAt = Date()
    /// The screen behind the sketch is mostly light, so chalk over it is dark.
    var sketchOnLight = false
}

/// Turns Kumoro marks into hand-drawn strokes: loose circles that overshoot, curved arrows, a wavy
/// underline, see-through highlights, and handwritten labels. Built once per set of marks (stroke ids drive each
/// stroke's wobble, so rebuilding on every frame would make them jitter).
enum KumoroInkBuilder {
    /// Kumoro's pen colour (Settings › cursor colour).
    @MainActor static var accent: Color {
        let i = AppState.shared.settings.cursorColor
        return Palette.cursor[((i % Palette.cursor.count) + Palette.cursor.count) % Palette.cursor.count].color
    }
    static let green = Color(red: 0.02, green: 0.84, blue: 0.63)
    static let highlighter = Color(red: 1, green: 0.86, blue: 0.2).opacity(0.42)

    static func shapes(_ marks: [KumoroOverlayMark], accent: Color) -> [DrawShape] {
        var out: [DrawShape] = []
        for m in marks where m.kind != .text && m.kind != .write {         // text marks are notes on glass cards (KumoroNoteCard)
            guard let r = m.rect else { continue }        // captions without a place are shown as a bubble instead
            out += shapes(m, r, accent: accent)
        }
        // One stroke after another, like a hand: each starts when the one before has been drawn.
        var t = 0.0
        for i in out.indices {
            out[i].at = t
            t += DrawShape.strokeDuration(out[i].length) * (out[i].text == nil ? 0.85 : 0.6)
        }
        return out
    }

    private static func shapes(_ m: KumoroOverlayMark, _ r: CGRect, accent: Color) -> [DrawShape] {
        var out: [DrawShape] = []
        func stroke(_ p: Path, _ color: Color = accent, width: CGFloat = 4, fill: Color? = nil) {
            out.append(DrawShape(path: p, stroke: color, width: width, fill: fill, length: length(p)))
        }
        var label = m.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch m.kind {
        case .circle:
            stroke(loop(around: r))
        case .step:
            stroke(loop(around: r))
            let n = m.number.map { "\($0). " } ?? ""
            label = n + (label ?? "")
            if label == "" { label = nil }
        case .arrow:
            stroke(arrow(to: r))
        case .highlight:
            // A highlighter swipe across the words: one broad translucent stroke, a touch past each end.
            var p = Path()
            p.move(to: CGPoint(x: r.minX - 6, y: r.midY + 1))
            p.addQuadCurve(to: CGPoint(x: r.maxX + 6, y: r.midY - 1), control: CGPoint(x: r.midX, y: r.midY + 2.5))
            stroke(p, highlighter, width: max(12, r.height + 8))
        case .underline:
            var p = Path()
            p.move(to: CGPoint(x: r.minX - 4, y: r.maxY + 5))
            p.addQuadCurve(to: CGPoint(x: r.maxX + 4, y: r.maxY + 4), control: CGPoint(x: r.midX, y: r.maxY + 11))
            stroke(p)
        case .box:
            stroke(Path(roundedRect: r.insetBy(dx: -8, dy: -7), cornerRadius: 9), width: 3.5)
        case .check:
            var p = Path()
            let c = CGPoint(x: r.maxX + 20, y: r.midY)
            p.move(to: CGPoint(x: c.x - 11, y: c.y))
            p.addLine(to: CGPoint(x: c.x - 3, y: c.y + 9))
            p.addLine(to: CGPoint(x: c.x + 13, y: c.y - 12))
            stroke(p, green, width: 5)
        case .text, .write:
            break
        }
        if let label, !label.isEmpty {
            out.append(text(label, near: r, color: m.kind == .check ? green : .white))
        }
        return out
    }

    /// The loops of one answer take turns: the pen's own colour first.
    @MainActor static var loopColors: [Color] {
        [accent, Color(red: 0.1, green: 0.72, blue: 0.68), Color(red: 0.96, green: 0.6, blue: 0.14), Color(red: 0.95, green: 0.38, blue: 0.52)]
    }

    /// One thing pointed out in an answer: a coloured loop, a few words beside it, and a short arrow between.
    /// `taken`: what's already there, so words never land on each other.
    static func pointed(_ m: KumoroOverlayMark, color: Color, light: Bool, screens: [CGRect], taken: inout [CGRect]) -> [DrawShape] {
        guard let whole = m.rect else { return [] }
        // Round a whole window a loop says nothing: its title does.
        let r = whole.width > 460 || whole.height > 170 ? CGRect(x: whole.minX, y: whole.minY, width: min(whole.width, 300), height: min(whole.height, 40)) : whole
        func stroke(_ p: Path, _ width: CGFloat = 3.5) -> DrawShape { DrawShape(path: p, stroke: color, width: width, fill: nil, length: length(p)) }
        // A loop for most things; an underline, a box, a tick or a highlighter keeps its own shape.
        var out = [.circle, .step, .arrow].contains(m.kind) ? [stroke(loop(around: r)), stroke(loop(around: r.insetBy(dx: 5, dy: 3).offsetBy(dx: -3, dy: 3)), 2.5)]
            : shapes(KumoroOverlayMark(kind: m.kind, rect: whole, text: nil), whole, accent: color)
        // A step's full sentence is in the subtitle; beside the control it's a few words.
        let named = m.kind == .step ? [m.number.map { "\($0)." }, m.text.map { KumoroLines.label($0).label }].compactMap { $0 }.joined(separator: " ") : m.text
        guard let words = named?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return out }
        let wide = CGFloat(words.count) * 12 + 8, high: CGFloat = 40
        let screen = (screens.first { $0.contains(CGPoint(x: r.midX, y: r.midY)) } ?? screens.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 18, dy: 34)
        let spots = [CGRect(x: r.maxX + 74, y: r.midY + 14, width: wide, height: high), CGRect(x: r.midX - wide / 2 + 50, y: r.maxY + 58, width: wide, height: high),
                     CGRect(x: r.minX - 74 - wide, y: r.midY + 14, width: wide, height: high), CGRect(x: r.midX - wide / 2 + 50, y: r.minY - 58 - high, width: wide, height: high)]
        var box = spots.first { spot in screen.contains(spot) && !taken.contains { $0.insetBy(dx: -8, dy: -6).intersects(spot) } } ?? spots[1]
        box.origin.x = min(max(box.minX, screen.minX), max(screen.minX, screen.maxX - wide))
        box.origin.y = min(max(box.minY, screen.minY), screen.maxY - high)
        taken += [box, r.insetBy(dx: -16, dy: -14)]
        // From the nearest side of the words, bending a little, to the edge of the loop.
        let from = CGPoint(x: min(max(r.midX, box.minX - 6), box.maxX + 6), y: min(max(r.midY, box.minY + 4), box.maxY + 2))
        let dx = from.x - r.midX, dy = from.y - r.midY, far = max(1, hypot(dx, dy))
        let reach = CGPoint(x: r.midX + dx / far * (r.width / 2 + 26), y: r.midY + dy / far * (r.height / 2 + 20))
        if hypot(from.x - reach.x, from.y - reach.y) > 16 {
            let bend = CGPoint(x: (from.x + reach.x) / 2 - dy / far * 14, y: (from.y + reach.y) / 2 + dx / far * 14)
            var arrow = Path()
            arrow.move(to: from)
            arrow.addQuadCurve(to: reach, control: bend)
            let angle = atan2(reach.y - bend.y, reach.x - bend.x)
            for side in [-1.0, 1.0] {
                arrow.move(to: reach)
                arrow.addLine(to: CGPoint(x: reach.x + 13 * cos(angle + .pi + side * .pi / 6), y: reach.y + 13 * sin(angle + .pi + side * .pi / 6)))
            }
            out.append(stroke(arrow, 3))
        }
        var label = DrawShape(path: Path(), stroke: nil, width: 0, fill: light ? paperInk : .white, text: words, textPoint: CGPoint(x: box.minX + 4, y: box.maxY - 10), fontSize: 30, anchor: 0, length: CGFloat(words.count) * 16)
        label.bare = true
        out.append(label)
        return out
    }

    /// A loose hand-drawn loop around a rect: starts up-left, goes a little past where it began.
    static func loop(around r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY)
        let rx = r.width / 2 + max(14, min(26, r.width * 0.18)), ry = r.height / 2 + max(11, min(20, r.height * 0.3))
        var p = Path()
        let start = -2.4, turns = 1.1, n = 56
        for i in 0...n {
            let f: Double = Double(i) / Double(n)
            let a: Double = start + f * turns * 2 * Double.pi
            let grow: Double = 1 + 0.06 * f             // the overshoot lands slightly outside the first pass
            let across = rx * CGFloat(grow * cos(a)), down = ry * CGFloat(grow * sin(a))
            let pt = CGPoint(x: c.x + across, y: c.y + down)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }

    /// A curved arrow coming in from the upper left (or from below when there's no room above) to the rect's left edge.
    static func arrow(to r: CGRect) -> Path {
        let tip = CGPoint(x: r.minX - 6, y: r.midY)
        let fromAbove = r.minY > 110
        let from = CGPoint(x: max(8, tip.x - 120), y: fromAbove ? tip.y - 80 : tip.y + 80)
        let control = CGPoint(x: from.x + 10, y: tip.y + (fromAbove ? -6 : 6))
        var p = Path()
        p.move(to: from)
        p.addQuadCurve(to: tip, control: control)
        let angle = atan2(tip.y - control.y, tip.x - control.x)
        for side in [-1.0, 1.0] {
            let a = angle + .pi + side * .pi / 6.5
            p.move(to: tip)
            p.addLine(to: CGPoint(x: tip.x + 17 * cos(a), y: tip.y + 17 * sin(a)))
        }
        return p
    }

    /// A handwritten label just below the target, or above it near the bottom of the screen.
    static func text(_ s: String, near r: CGRect, color: Color) -> DrawShape {
        let size: CGFloat = 20
        let screen = NSScreen.screens.first(where: { $0.frame.width > 0 })?.frame.height ?? 1000
        let below = r.maxY + 70 < screen
        let y = below ? r.maxY + 26 + size : r.minY - 20
        return DrawShape(path: Path(), stroke: nil, width: 0, fill: color, text: String(s.prefix(120)),
                         textPoint: CGPoint(x: r.midX, y: y), fontSize: size, anchor: 1, length: CGFloat(min(s.count, 120)) * 16)
    }

    /// A shape from a sketch (in its own viewBox) moved into global points.
    static func moved(_ s: DrawShape, by t: CGAffineTransform, scale sc: CGFloat) -> DrawShape {
        var s = s
        s.path = s.path.applying(t)
        s.textPoint = s.textPoint.applying(t)
        s.width *= sc
        s.fontSize *= sc
        s.dash = s.dash.map { $0 * sc }
        s.length *= sc
        return s
    }

    /// Sketch SVG (in screenshot pixels, or whatever its viewBox says) → shapes covering `frame` (global points).
    static func sketch(_ svg: String, frame: CGRect, pictureSize: CGSize, color: Color, partial: Bool = false) -> [DrawShape] {
        let parsed = SVGDrawing.parse(svg, defaultColor: color, partial: partial)
        let vb = parsed.viewBox.width > 1 && parsed.viewBox.height > 1 ? parsed.viewBox : CGRect(origin: .zero, size: pictureSize)
        guard vb.width > 1, vb.height > 1, frame.width > 1 else { return [] }
        let sx = frame.width / vb.width, sy = frame.height / vb.height
        let t = CGAffineTransform(translationX: -vb.minX, y: -vb.minY)
            .concatenating(CGAffineTransform(scaleX: sx, y: sy))
            .concatenating(CGAffineTransform(translationX: frame.minX, y: frame.minY))
        return parsed.shapes.map { moved($0, by: t, scale: min(sx, sy)) }
    }

    /// Labels written as paper notes are bigger than their words: nudges new labels down until they clear the
    /// labels already drawn (and each other), so notes never pile on top of one another.
    /// Ink on a lesson's white paper.
    static let paperInk = Color(red: 0.12, green: 0.12, blue: 0.12)

    @MainActor static func spaced(_ new: [DrawShape], among existing: [DrawShape]) -> [DrawShape] {
        func card(_ s: DrawShape) -> CGRect { AppState.bounds(of: s).insetBy(dx: -14, dy: -11) }
        var placed = existing.filter { $0.text != nil }.map(card)
        return new.map { s in
            guard s.text != nil else { return s }
            var s = s
            for _ in 0..<10 {
                let r = card(s)
                guard let hit = placed.first(where: { $0.intersects(r) }) else { break }
                s.textPoint.y += hit.maxY - r.minY + 4
            }
            placed.append(card(s))
            return s
        }
    }

    /// Rough drawn length, to pace each stroke.
    static func length(_ p: Path) -> CGFloat {
        var total: CGFloat = 0
        var last = CGPoint.zero, first = CGPoint.zero
        p.forEach { e in
            switch e {
            case .move(let to): last = to; first = to
            case .line(let to): total += hypot(to.x - last.x, to.y - last.y); last = to
            case .quadCurve(let to, _), .curve(let to, _, _): total += hypot(to.x - last.x, to.y - last.y) * 1.15; last = to
            case .closeSubpath: total += hypot(first.x - last.x, first.y - last.y); last = first
            }
        }
        return max(20, total)
    }
}

extension KumoroInkBuilder {
    /// The screenshot with Kumoro's own drawing painted in (its overlay isn't captured), so the model can check what
    /// it drew. Same pen as on screen.
    @MainActor static func composite(jpeg: Data, shapes: [DrawShape], viewport: KumoroViewport, style: DrawingStyle,
                                     sheet: CGRect? = nil, paper: KumoroPaper? = nil, onLight: Bool = false) -> Data? {
        guard !shapes.isEmpty, let image = NSImage(data: jpeg) else { return nil }
        let size = viewport.pictureSize
        let finished = shapes.map { var s = $0; s.at = nil; return s }
        let view = ZStack(alignment: .topLeading) {
            Image(nsImage: image).resizable().frame(width: size.width, height: size.height)
            if let sheet, let paper, viewport.frame.width > 1 {
                let k = size.width / viewport.frame.width
                KumoroPaperView(style: paper).frame(width: sheet.width, height: sheet.height).scaleEffect(k, anchor: .topLeading)
                    .offset(x: (sheet.minX - viewport.frame.minX) * k, y: (sheet.minY - viewport.frame.minY) * k)
            }
            DrawingLayer(shapes: KumoroReadable.fit(finished, ink: style, paper: paper), viewBox: viewport.frame, start: .distantPast, size: size,
                         style: style, paper: paper ?? (style == .chalk ? (onLight ? .plain : .chalkboard) : nil))
        }.frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = 1
        guard let cg = r.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}


// The papers themselves are in KumoroPaper.swift.
