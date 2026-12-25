import AppKit
import SwiftUI

/// The sheet a lesson or picture is drawn on, generated in code (no image files). Each one sits on the screen its own
/// way, so a lesson on machines doesn't look like a lesson on poems.
enum KumoroPaper: String, CaseIterable, Identifiable {
    case ruled, dots, grid, plain, kraft, sketchpad, blueprint, chalkboard
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ruled: "Ruled notebook"
        case .dots: "Dot grid"
        case .grid: "Graph paper"
        case .plain: "Plain ivory"
        case .kraft: "Kraft"
        case .sketchpad: "Sketchbook page"
        case .blueprint: "Blueprint"
        case .chalkboard: "Chalkboard"
        }
    }

    /// How the sheet is held in place. Tape is one way of many, not the frame for everything.
    enum Hold: String, CaseIterable { case punched, tape, clip, curl, pins, torn, folds, frame }
    var hold: Hold {
        switch self {
        case .ruled: .punched
        case .dots: .tape
        case .grid: .clip
        case .plain: .curl
        case .kraft: .pins
        case .sketchpad: .torn
        case .blueprint: .folds
        case .chalkboard: .frame
        }
    }

    /// The sheet's own colour: what writing on it has to stand out from.
    var tone: KumoroReadable.RGB {
        switch self {
        case .ruled, .plain: .init(0.995, 0.985, 0.96)
        case .dots: .init(0.985, 0.985, 0.975)
        case .grid: .init(0.975, 0.99, 0.975)
        case .kraft: .init(0.84, 0.73, 0.56)
        case .sketchpad: .init(0.965, 0.945, 0.9)
        case .blueprint: .init(0.075, 0.22, 0.45)
        case .chalkboard: .init(0.115, 0.215, 0.18)
        }
    }
    var isDark: Bool { self == .blueprint || self == .chalkboard }
    /// What plain writing on it is done in.
    var lettering: KumoroReadable.RGB { isDark ? .init(0.95, 0.965, 0.96) : .init(0.12, 0.12, 0.12) }

    /// The words models and people use for it.
    static func named(_ word: String) -> KumoroPaper? {
        let w = word.lowercased()
        if let exact = KumoroPaper(rawValue: w) { return exact }
        return switch w {
        case "graph", "squared", "millimeter", "millimetre": .grid
        case "notebook", "lined", "notes": .ruled
        case "dot", "dotted", "journal": .dots
        case "blank", "white", "ivory": .plain
        case "brown", "cardboard", "parchment": .kraft
        case "sketchpaper", "cartridge": .sketchpad
        case "blackboard", "slate": .chalkboard
        default: nil
        }
    }
}

/// A sheet of paper: its colour, a faint grain, its ruling, and what holds it up. The frame it's given is the sheet
/// itself; pins, clips and the board's wooden frame reach a little outside it.
struct KumoroPaperView: View {
    var style: KumoroPaper

    /// Room around the sheet for what holds it.
    private static let margin: CGFloat = 34

    var body: some View {
        Canvas { g, size in
            let sheet = CGRect(origin: .zero, size: size).insetBy(dx: Self.margin, dy: Self.margin)
            guard sheet.width > 40, sheet.height > 40 else { return }
            var grain = KumoroGrain(seed: 0x5EED)
            let outline = Self.outline(style, sheet, &grain)
            if style.hold == .frame { Self.woodFrame(&g, sheet) }
            g.drawLayer { l in
                l.addFilter(.shadow(color: .black.opacity(style.hold == .frame ? 0 : 0.3), radius: style.hold == .pins ? 12 : 18, y: style.hold == .pins ? 5 : 9))
                l.fill(outline, with: .color(style.tone.color), style: FillStyle(eoFill: true))
            }
            g.drawLayer { l in
                l.clip(to: outline, style: FillStyle(eoFill: true))
                Self.surface(&l, style, sheet, &grain)
                Self.ruling(&l, style, sheet)
            }
            g.stroke(outline, with: .color(.black.opacity(style.isDark ? 0.3 : 0.1)), lineWidth: 0.8)
            Self.hold(&g, style, sheet)
        }
        .padding(-Self.margin)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: the sheet

    /// The sheet's edge. Holes are cut out of it (even-odd), so what's behind shows through.
    private static func outline(_ style: KumoroPaper, _ r: CGRect, _ grain: inout KumoroGrain) -> Path {
        switch style.hold {
        case .punched:
            var p = Path(roundedRect: r, cornerRadius: 5)
            for f in [0.14, 0.5, 0.86] {
                let c = CGPoint(x: r.minX + 26, y: r.minY + r.height * f)
                p.addEllipse(in: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16))
            }
            return p
        case .torn:
            // Pulled out of a wire-bound pad: a ragged edge, with what's left of the holes along the top.
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + 7))
            var x = r.minX
            let pitch: CGFloat = 24
            while x < r.maxX {
                let next = min(r.maxX, x + pitch)
                if next - x > 18 {
                    let a = x + 7 + grain.next() * 2, b = x + 16 + grain.next() * 2
                    let deep = r.minY + 13 + grain.next() * 3
                    p.addLine(to: CGPoint(x: x + 3, y: r.minY + grain.next() * 4))
                    p.addLine(to: CGPoint(x: a, y: r.minY + 1 + grain.next() * 5))
                    // Some holes tore right through, some kept a sliver.
                    if grain.next() > 0.25 {
                        p.addCurve(to: CGPoint(x: b, y: r.minY + 2 + grain.next() * 5),
                                   control1: CGPoint(x: a - 1.5, y: deep), control2: CGPoint(x: b + 1.5, y: deep))
                    } else {
                        p.addLine(to: CGPoint(x: b, y: r.minY - grain.next() * 2))
                    }
                }
                p.addLine(to: CGPoint(x: next, y: r.minY + grain.next() * 5))
                x = next
            }
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.closeSubpath()
            return p
        case .curl:
            // The bottom right corner lifts off the screen.
            let c = curlSize
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
            p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX - c * 0.42, y: r.maxY - c * 0.42))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
            return p
        case .frame, .folds: return Path(r)
        case .tape, .clip, .pins: return Path(roundedRect: r, cornerRadius: 3)
        }
    }

    private static let curlSize: CGFloat = 46

    /// What the material looks like before anything is printed on it. The same flecks every time.
    private static func surface(_ g: inout GraphicsContext, _ style: KumoroPaper, _ r: CGRect, _ grain: inout KumoroGrain) {
        func flecks(_ per: CGFloat, _ size: CGFloat, _ color: Color) {
            var p = Path()
            for _ in 0..<Int(r.width * r.height / per) {
                p.addEllipse(in: CGRect(x: r.minX + grain.next() * r.width, y: r.minY + grain.next() * r.height, width: size, height: size))
            }
            g.fill(p, with: .color(color))
        }
        func fibres(_ per: CGFloat, _ color: Color, width: CGFloat) {
            var p = Path()
            for _ in 0..<Int(r.width * r.height / per) {
                let a = CGPoint(x: r.minX + grain.next() * r.width, y: r.minY + grain.next() * r.height)
                p.move(to: a)
                p.addLine(to: CGPoint(x: a.x + 4 + grain.next() * 9, y: a.y + (grain.next() - 0.5) * 3))
            }
            g.stroke(p, with: .color(color), lineWidth: width)
        }
        switch style {
        case .ruled, .dots, .grid, .plain: flecks(900, 1.1, .black.opacity(0.035))
        case .kraft:
            flecks(900, 1.1, .black.opacity(0.07))
            fibres(2600, Color(red: 0.45, green: 0.32, blue: 0.18).opacity(0.13), width: 0.8)
        case .sketchpad:
            // Heavier paper with a tooth that catches the pencil.
            flecks(260, 1.2, Color(red: 0.45, green: 0.38, blue: 0.28).opacity(0.07))
            flecks(420, 1.4, .white.opacity(0.35))
        case .blueprint:
            flecks(500, 1.3, .white.opacity(0.035))
            fibres(5200, .white.opacity(0.04), width: 0.8)
        case .chalkboard:
            // Yesterday's lesson, wiped off in broad strokes.
            for _ in 0..<9 {
                let c = CGPoint(x: r.minX + grain.next() * r.width, y: r.minY + grain.next() * r.height)
                var p = Path()
                p.move(to: CGPoint(x: c.x - 170, y: c.y + 30))
                p.addQuadCurve(to: CGPoint(x: c.x + 170, y: c.y - 24), control: CGPoint(x: c.x, y: c.y - 40 + grain.next() * 50))
                g.stroke(p, with: .color(.white.opacity(0.014)), style: StrokeStyle(lineWidth: 70 + grain.next() * 50, lineCap: .round))
            }
            flecks(620, 1.3, .white.opacity(0.05))
        }
    }

    private static func ruling(_ g: inout GraphicsContext, _ style: KumoroPaper, _ r: CGRect) {
        let blue = Color(red: 0.36, green: 0.55, blue: 0.85)
        func lines(x: StrideTo<CGFloat>? = nil, y: StrideTo<CGFloat>? = nil) -> Path {
            var p = Path()
            for v in x.map(Array.init) ?? [] { p.move(to: CGPoint(x: r.minX + v, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + v, y: r.maxY)) }
            for v in y.map(Array.init) ?? [] { p.move(to: CGPoint(x: r.minX, y: r.minY + v)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + v)) }
            return p
        }
        func squares(_ color: Color, minor: Double, major: Double, step: CGFloat) {
            g.stroke(lines(x: stride(from: step, to: r.width, by: step), y: stride(from: step, to: r.height, by: step)), with: .color(color.opacity(minor)), lineWidth: 0.7)
            g.stroke(lines(x: stride(from: step * 5, to: r.width, by: step * 5), y: stride(from: step * 5, to: r.height, by: step * 5)),
                     with: .color(color.opacity(major)), lineWidth: 1)
        }
        switch style {
        case .ruled:
            g.stroke(lines(y: stride(from: 64, to: r.height - 10, by: 30)), with: .color(blue.opacity(0.22)), lineWidth: 1)
            g.stroke(lines(x: stride(from: 58, to: 59, by: 10)), with: .color(Color(red: 0.9, green: 0.35, blue: 0.4).opacity(0.38)), lineWidth: 1.2)
        case .dots:
            var dots = Path()
            for y in stride(from: CGFloat(22), to: r.height, by: 24) {
                for x in stride(from: CGFloat(22), to: r.width, by: 24) { dots.addEllipse(in: CGRect(x: r.minX + x - 1.1, y: r.minY + y - 1.1, width: 2.2, height: 2.2)) }
            }
            g.fill(dots, with: .color(.black.opacity(0.2)))
        case .grid: squares(Color(red: 0.2, green: 0.56, blue: 0.5), minor: 0.13, major: 0.27, step: 20)
        case .blueprint:
            squares(.white, minor: 0.055, major: 0.12, step: 22)
            g.stroke(Path(r.insetBy(dx: 14, dy: 14)), with: .color(.white.opacity(0.5)), lineWidth: 1.2)
        case .plain, .kraft, .sketchpad, .chalkboard: break
        }
    }

    // MARK: what holds it

    private static func hold(_ g: inout GraphicsContext, _ style: KumoroPaper, _ r: CGRect) {
        switch style.hold {
        case .punched, .torn, .frame: break
        case .tape:
            tape(&g, at: CGPoint(x: r.minX + 20, y: r.minY + 16), length: 92, width: 25, degrees: -41, color: Color(red: 0.45, green: 0.76, blue: 0.78))
            tape(&g, at: CGPoint(x: r.maxX - 20, y: r.minY + 16), length: 92, width: 25, degrees: 41, color: Color(red: 1, green: 0.76, blue: 0.4))
        case .clip: bulldogClip(&g, at: CGPoint(x: r.midX, y: r.minY))
        case .pins:
            pin(&g, at: CGPoint(x: r.minX + 26, y: r.minY + 22), radius: 9, color: Color(red: 0.84, green: 0.22, blue: 0.24))
            pin(&g, at: CGPoint(x: r.maxX - 26, y: r.minY + 22), radius: 9, color: Color(red: 0.16, green: 0.44, blue: 0.72))
        case .curl:
            let c = curlSize
            // The underside of the lifted corner, in its own shade.
            var flap = Path()
            flap.move(to: CGPoint(x: r.maxX, y: r.maxY - c))
            flap.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX - c * 0.42, y: r.maxY - c * 0.42))
            flap.addQuadCurve(to: CGPoint(x: r.maxX - c * 0.94, y: r.maxY - c * 0.82), control: CGPoint(x: r.maxX - c * 1.0, y: r.maxY - c * 0.42))
            flap.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - c), control: CGPoint(x: r.maxX - c * 0.42, y: r.maxY - c * 0.98))
            g.drawLayer { l in
                l.addFilter(.shadow(color: .black.opacity(0.28), radius: 5, x: -2, y: -1))
                l.fill(flap, with: .linearGradient(Gradient(colors: [Color(white: 0.8), Color(red: 0.97, green: 0.955, blue: 0.92)]),
                                                   startPoint: CGPoint(x: r.maxX - c * 0.4, y: r.maxY - c * 0.4), endPoint: CGPoint(x: r.maxX - c, y: r.maxY - c)))
            }
        case .folds:
            // It was folded to fit a drawer: a soft light and dark side to each crease.
            func crease(_ a: CGPoint, _ b: CGPoint, _ d: CGSize) {
                var p = Path(); p.move(to: a); p.addLine(to: b)
                g.stroke(p, with: .color(.white.opacity(0.1)), lineWidth: 1.2)
                g.stroke(p.offsetBy(dx: d.width, dy: d.height), with: .color(.black.opacity(0.16)), lineWidth: 1.6)
            }
            for f in [1.0 / 3, 2.0 / 3] {
                let x = r.minX + r.width * f
                crease(CGPoint(x: x, y: r.minY), CGPoint(x: x, y: r.maxY), CGSize(width: 1.5, height: 0))
            }
            crease(CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY), CGSize(width: 0, height: 1.5))
        }
    }

    /// A strip of washi tape.
    static func tape(_ g: inout GraphicsContext, at c: CGPoint, length: CGFloat, width: CGFloat, degrees: Double, color: Color, opacity: Double = 0.72) {
        g.drawLayer { t in
            t.translateBy(x: c.x, y: c.y)
            t.rotate(by: .degrees(degrees))
            let strip = CGRect(x: -length / 2, y: -width / 2, width: length, height: width)
            t.fill(Path(strip), with: .color(color.opacity(opacity)))
            t.clip(to: Path(strip))
            var stripes = Path()
            for x in stride(from: strip.minX + 4, to: strip.maxX + width, by: max(7, width * 0.5)) {
                stripes.move(to: CGPoint(x: x, y: strip.minY)); stripes.addLine(to: CGPoint(x: x - width * 0.4, y: strip.maxY))
            }
            t.stroke(stripes, with: .color(.white.opacity(0.35)), lineWidth: max(2, width * 0.13))
        }
    }

    /// A round push pin (or, in grey, a magnet), lit from the upper left.
    static func pin(_ g: inout GraphicsContext, at c: CGPoint, radius: CGFloat, color: Color) {
        g.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(0.4), radius: radius * 0.45, x: radius * 0.25, y: radius * 0.45))
            l.fill(Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)), with: .color(color))
        }
        let top = CGRect(x: c.x - radius * 0.62, y: c.y - radius * 0.66, width: radius * 1.2, height: radius * 1.2)
        g.fill(Path(ellipseIn: top), with: .radialGradient(Gradient(colors: [.white.opacity(0.55), .white.opacity(0.04)]),
                                                         center: CGPoint(x: top.midX - radius * 0.2, y: top.midY - radius * 0.2), startRadius: 0, endRadius: radius * 0.8))
    }

    /// A black bulldog clip over the top edge.
    private static func bulldogClip(_ g: inout GraphicsContext, at c: CGPoint) {
        g.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(0.35), radius: 4, y: 3))
            var body = Path()
            body.move(to: CGPoint(x: c.x - 40, y: c.y - 14)); body.addLine(to: CGPoint(x: c.x + 40, y: c.y - 14))
            body.addLine(to: CGPoint(x: c.x + 52, y: c.y + 16)); body.addLine(to: CGPoint(x: c.x - 52, y: c.y + 16)); body.closeSubpath()
            l.fill(body, with: .linearGradient(Gradient(colors: [Color(white: 0.3), Color(white: 0.13)]),
                                               startPoint: CGPoint(x: c.x, y: c.y - 14), endPoint: CGPoint(x: c.x, y: c.y + 16)))
            var lip = Path(); lip.move(to: CGPoint(x: c.x - 51, y: c.y + 13.5)); lip.addLine(to: CGPoint(x: c.x + 51, y: c.y + 13.5))
            l.stroke(lip, with: .color(.white.opacity(0.22)), lineWidth: 1.5)
        }
        // The wire arm folded down over the sheet.
        var arm = Path()
        arm.move(to: CGPoint(x: c.x - 24, y: c.y - 13))
        arm.addLine(to: CGPoint(x: c.x - 15, y: c.y - 29))
        arm.addQuadCurve(to: CGPoint(x: c.x + 15, y: c.y - 29), control: CGPoint(x: c.x, y: c.y - 35))
        arm.addLine(to: CGPoint(x: c.x + 24, y: c.y - 13))
        g.stroke(arm, with: .color(Color(white: 0.42)), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        g.stroke(arm, with: .color(Color(white: 0.86)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }

    /// The board's wooden frame, with a ledge and a stick of chalk on it.
    private static func woodFrame(_ g: inout GraphicsContext, _ r: CGRect) {
        let w: CGFloat = 15
        let outer = r.insetBy(dx: -w, dy: -w)
        g.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(0.35), radius: 16, y: 8))
            l.fill(Path(roundedRect: outer, cornerRadius: 5), with: .linearGradient(
                Gradient(colors: [Color(red: 0.66, green: 0.46, blue: 0.27), Color(red: 0.5, green: 0.33, blue: 0.18)]),
                startPoint: CGPoint(x: outer.minX, y: outer.minY), endPoint: CGPoint(x: outer.minX, y: outer.maxY)))
        }
        // Mitred corners.
        var joints = Path()
        for (a, b) in [(CGPoint(x: outer.minX, y: outer.minY), CGPoint(x: r.minX, y: r.minY)), (CGPoint(x: outer.maxX, y: outer.minY), CGPoint(x: r.maxX, y: r.minY)),
                       (CGPoint(x: outer.minX, y: outer.maxY), CGPoint(x: r.minX, y: r.maxY)), (CGPoint(x: outer.maxX, y: outer.maxY), CGPoint(x: r.maxX, y: r.maxY))] {
            joints.move(to: a); joints.addLine(to: b)
        }
        g.stroke(joints, with: .color(.black.opacity(0.28)), lineWidth: 1)
        let ledge = CGRect(x: r.minX + r.width * 0.3, y: r.maxY + w - 5, width: r.width * 0.4, height: 11)
        g.fill(Path(roundedRect: ledge, cornerRadius: 3), with: .color(Color(red: 0.43, green: 0.28, blue: 0.15)))
        g.fill(Path(roundedRect: CGRect(x: ledge.minX + 34, y: ledge.minY - 5, width: 46, height: 7), cornerRadius: 2.5), with: .color(Color(white: 0.95)))
        g.fill(Path(roundedRect: CGRect(x: ledge.minX + 92, y: ledge.minY - 5, width: 26, height: 7), cornerRadius: 2.5), with: .color(Color(red: 1, green: 0.85, blue: 0.5)))
    }
}

/// Small, repeatable randomness: the same paper and pencil grain every time it's drawn.
struct KumoroGrain {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    /// 0 up to 1.
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(state >> 33) / CGFloat(UInt32.max >> 1)
    }
}
