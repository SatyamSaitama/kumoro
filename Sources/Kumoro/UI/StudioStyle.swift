import AppKit
import SwiftUI

/// Studio pen: a clean design-tool look. Smooth, even lines with a soft gradient, a white edge and a drop shadow;
/// gradient fills; a clean highlighter; labels as rounded chips that pop in. No wobble, no texture.
extension DrawingLayer {
    func drawStudio(_ g: inout GraphicsContext, elapsed: Double, windows: [(Double, Double)], transform: CGAffineTransform, scale sc: CGFloat) {
        func progress(_ i: Int) -> Double {
            let (a, b) = windows[i]
            return reduceMotion ? 1 : max(0, min(1, (elapsed - a) / max(0.001, b - a)))
        }
        // Quick start, soft landing.
        func eased(_ t: Double) -> CGFloat { reduceMotion ? 1 : CGFloat(1 - pow(1 - t, 3)) }

        // Highlighter first, flat under everything.
        for (i, shape) in shapes.enumerated() where shape.text == nil {
            guard let stroke = shape.stroke, SketchbookPen.isMarker(stroke) else { continue }
            let lin = progress(i)
            guard lin > 0 else { continue }
            let w = max(2, shape.width * sc)
            g.stroke(shape.path.applying(transform).trimmedPath(from: 0, to: eased(lin)), with: .color(stroke),
                     style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
        }

        g.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(0.24), radius: 6 * max(0.6, sc), x: 0, y: 3))
            for (i, shape) in shapes.enumerated() where shape.text == nil {
                let lin = progress(i)
                guard lin > 0 else { continue }
                let path = shape.path.applying(transform)
                let box = path.boundingRect.insetBy(dx: -4, dy: -4)
                if let fill = shape.fill, lin >= 1 {
                    let ramp = reduceMotion ? 1 : max(0, min(1, (elapsed - windows[i].1) / 0.3))
                    let a = NSColor(fill).usingColorSpace(.sRGB)?.alphaComponent ?? 1
                    let solid = Self.opaque(fill)
                    l.opacity = ramp * (a < 0.5 ? 0.5 : Double(a))
                    l.fill(path, with: .linearGradient(Gradient(colors: [Self.lighter(solid, 0.35), solid]),
                                                       startPoint: CGPoint(x: box.minX, y: box.minY), endPoint: CGPoint(x: box.maxX, y: box.maxY)),
                           style: shape.fillStyle)
                    l.opacity = 1
                }
                guard let stroke = shape.stroke, !SketchbookPen.isMarker(stroke) else { continue }
                let w = max(2, shape.width * sc)
                let dash = shape.dash.map { $0 * sc }
                let part = path.trimmedPath(from: 0, to: eased(lin))
                l.stroke(part, with: .color((paper?.tone.color ?? .white).opacity(0.95)), style: StrokeStyle(lineWidth: w + 4, lineCap: .round, lineJoin: .round, dash: dash))
                l.stroke(part, with: .linearGradient(Gradient(colors: [Self.lighter(stroke, 0.28), stroke]),
                                                     startPoint: CGPoint(x: box.minX, y: box.minY), endPoint: CGPoint(x: box.maxX, y: box.maxY)),
                         style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round, dash: dash))
            }
        }

        for (i, shape) in shapes.enumerated() {
            guard let text = shape.text else { continue }
            let lin = progress(i)
            guard lin > 0 else { continue }
            drawChip(&g, shape, text, progress: lin, transform: transform, scale: sc)
        }
    }

    /// A label as a rounded chip: white type on the label's colour (or near-black), popping in with a little overshoot.
    private func drawChip(_ g: inout GraphicsContext, _ shape: DrawShape, _ text: String, progress p: Double, transform: CGAffineTransform, scale sc: CGFloat) {
        var pt = shape.textPoint.applying(transform)
        let fontSize = max(13, shape.fontSize * sc * 0.9)
        let font: Font = Self.chipFont.map { .custom($0, size: fontSize) } ?? .system(size: fontSize, weight: .semibold, design: .rounded)
        let label = g.resolve(Text(text).font(font).foregroundColor(.white))
        let box = label.measure(in: CGSize(width: min(size.width * 0.6, 640), height: size.height))
        let shift = box.width * (shape.anchor == 1 ? 0.5 : shape.anchor == 2 ? 1 : 0)
        let left = pt.x - shift
        pt.x += min(max(14, left), size.width - box.width - 14) - left
        pt.y = min(max(box.height + 12, pt.y), size.height - 10)
        let origin = CGPoint(x: pt.x - shift, y: pt.y - box.height)
        let chip = CGRect(origin: origin, size: box).insetBy(dx: -12, dy: -6)
        let bg = Self.chipColor(shape.fill)
        // Ease out with a small overshoot.
        let t = reduceMotion ? 1 : min(1, p * 1.6)
        let pop = reduceMotion ? 1 : 1 + 2.2 * pow(t - 1, 3) + 1.2 * pow(t - 1, 2)
        g.drawLayer { l in
            l.opacity = min(1, t * 2)
            l.translateBy(x: chip.midX, y: chip.midY)
            l.scaleBy(x: pop, y: pop)
            l.translateBy(x: -chip.midX, y: -chip.midY)
            l.drawLayer { s in
                s.addFilter(.shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 3))
                s.fill(Path(roundedRect: chip, cornerRadius: min(chip.height / 2, 14)),
                       with: .linearGradient(Gradient(colors: [Self.lighter(bg, 0.18), bg]),
                                             startPoint: CGPoint(x: chip.midX, y: chip.minY), endPoint: CGPoint(x: chip.midX, y: chip.maxY)))
            }
            l.stroke(Path(roundedRect: chip, cornerRadius: min(chip.height / 2, 14)), with: .color(.white.opacity(0.22)), lineWidth: 1)
            l.draw(label, at: origin, anchor: .topLeading)
        }
    }

    static let chipFont: String? = ["AvenirNext-DemiBold", "HelveticaNeue-Medium"].first { NSFont(name: $0, size: 12) != nil }

    /// The chip behind a label: its own colour when it's vivid and dark enough for white type, else near-black.
    static func chipColor(_ c: Color?) -> Color {
        let ink = Color(red: 0.12, green: 0.13, blue: 0.2)
        guard let c, let n = NSColor(c).usingColorSpace(.sRGB) else { return ink }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        n.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        guard s > 0.3 else { return ink }
        return Color(hue: Double(h), saturation: Double(min(0.85, max(s, 0.55))), brightness: Double(min(b, 0.72)))
    }

    /// The same colour, fully opaque (`Color.opacity` multiplies, it can't undo a see-through colour).
    static func opaque(_ c: Color) -> Color {
        guard let n = NSColor(c).usingColorSpace(.sRGB) else { return c }
        return Color(red: Double(n.redComponent), green: Double(n.greenComponent), blue: Double(n.blueComponent))
    }

    static func lighter(_ c: Color, _ amount: CGFloat) -> Color {
        guard let n = NSColor(c).usingColorSpace(.sRGB) else { return c }
        return Color(red: Double(n.redComponent + (1 - n.redComponent) * amount), green: Double(n.greenComponent + (1 - n.greenComponent) * amount),
                     blue: Double(n.blueComponent + (1 - n.blueComponent) * amount), opacity: Double(n.alphaComponent))
    }
}

/// Shared by the pens.
enum SketchbookPen {
    static func isMarker(_ c: Color) -> Bool { (NSColor(c).usingColorSpace(.sRGB)?.alphaComponent ?? 1) < 0.6 }
}
