import AppKit
import Observation
import SwiftUI

/// Colors for the companion cursor and agent avatars.
enum Palette {
    static let cursor: [(name: String, color: Color)] = [
        ("Violet", Color(red: 0.55, green: 0.40, blue: 1.0)),
        ("Teal", Color(red: 0.13, green: 0.72, blue: 0.70)),
        ("Amber", Color(red: 0.98, green: 0.66, blue: 0.16)),
        ("Rose", Color(red: 0.96, green: 0.33, blue: 0.52)),
        ("Sky", Color(red: 0.25, green: 0.60, blue: 1.0)),
        ("Mint", Color(red: 0.25, green: 0.82, blue: 0.55)),
    ]
    static let avatars: [Color] = [
        Color(red: 0.36, green: 0.55, blue: 1.0), Color(red: 0.62, green: 0.36, blue: 0.98),
        Color(red: 0.13, green: 0.72, blue: 0.70), Color(red: 0.98, green: 0.66, blue: 0.16),
        Color(red: 0.96, green: 0.33, blue: 0.52), Color(red: 0.30, green: 0.75, blue: 0.40),
        Color(red: 0.95, green: 0.45, blue: 0.25), Color(red: 0.50, green: 0.55, blue: 0.65),
    ]
}

/// Original animated avatar: a tinted face that reacts to what the agent is doing.
struct AgentAvatar: View {
    let agent: Agent
    var size: CGFloat = 32
    var showsBadge = true
    var moodOverride: Mood? = nil

    enum Mood { case idle, working, waiting, happy, worried, dozing, talking }

    /// ~/Kumoro/Avatars/<Name>.png (or .jpg) lets you use your own picture for an agent or character.
    static func customImagePath(for agent: Agent) -> String? {
        let dir = AppState.shared.workspaceURL.appendingPathComponent("Avatars")
        for name in [agent.name, agent.character?.name].compactMap({ $0 }) {
            for ext in ["png", "jpg", "jpeg", "webp"] {
                let path = dir.appendingPathComponent("\(name).\(ext)").path
                if FileManager.default.fileExists(atPath: path) { return path }
            }
        }
        return nil
    }

    private var mood: Mood {
        if let m = moodOverride { return m }
        return .idle
    }

    var body: some View {
        let c = Palette.avatars[agent.tintIndex % Palette.avatars.count]
        Group {
            if let path = agent.avatarPath ?? AgentAvatar.customImagePath(for: agent), let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img).resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
            } else if let ch = agent.character {
                AnimeAvatar(character: ch, mood: mood, size: size)
            } else {
                AgentFace(color: c, mood: mood, size: size)
            }
        }
            .overlay(alignment: .bottomTrailing) {
                if showsBadge && size >= 28 {
                    Image(systemName: agent.symbol)
                        .font(.system(size: size * 0.2, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: size * 0.36, height: size * 0.36)
                        .background(Circle().fill(c.opacity(0.95)).overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1)))
                        .offset(x: size * 0.06, y: size * 0.06)
                }
            }
            .accessibilityHidden(true)
    }
}

struct AgentFace: View {
    var color: Color
    var mood: AgentAvatar.Mood
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion || size < 20)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, sz in
                let w = sz.width, h = sz.height
                // head
                g.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: w, height: h)),
                       with: .linearGradient(Gradient(colors: [color, color.opacity(0.7)]), startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
                // cheeks
                for x in [0.2, 0.8] {
                    g.fill(Path(ellipseIn: CGRect(x: w * x - w * 0.08, y: h * 0.58, width: w * 0.16, height: h * 0.09)), with: .color(.white.opacity(0.18)))
                }
                let eyeY = h * 0.42
                let eyeDX = w * 0.17
                let blink = reduceMotion ? false : (t.truncatingRemainder(dividingBy: 4.2) < 0.13)
                let look: CGFloat = mood == .working && !reduceMotion ? CGFloat(sin(t * 1.6)) * w * 0.035 : (mood == .waiting ? 0 : 0)
                let lookY: CGFloat = mood == .waiting ? -h * 0.03 : 0
                for side in [-1.0, 1.0] {
                    let cx = w / 2 + side * eyeDX
                    switch mood {
                    case .happy:
                        var p = Path()
                        p.move(to: CGPoint(x: cx - w * 0.07, y: eyeY + h * 0.02))
                        p.addQuadCurve(to: CGPoint(x: cx + w * 0.07, y: eyeY + h * 0.02), control: CGPoint(x: cx, y: eyeY - h * 0.08))
                        g.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: max(1.2, w * 0.045), lineCap: .round))
                    case .dozing:
                        var p = Path()
                        p.move(to: CGPoint(x: cx - w * 0.07, y: eyeY))
                        p.addQuadCurve(to: CGPoint(x: cx + w * 0.07, y: eyeY), control: CGPoint(x: cx, y: eyeY + h * 0.06))
                        g.stroke(p, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: max(1.2, w * 0.04), lineCap: .round))
                    default:
                        let eh = blink ? h * 0.02 : h * 0.15
                        g.fill(Path(ellipseIn: CGRect(x: cx - w * 0.075, y: eyeY - eh / 2, width: w * 0.15, height: eh)), with: .color(.white))
                        if !blink {
                            g.fill(Path(ellipseIn: CGRect(x: cx - w * 0.04 + look, y: eyeY - h * 0.035 + lookY, width: w * 0.08, height: h * 0.08)),
                                   with: .color(Color(white: 0.12)))
                        }
                    }
                }
                if mood == .waiting {   // raised brow
                    var b = Path()
                    b.move(to: CGPoint(x: w / 2 + eyeDX - w * 0.08, y: eyeY - h * 0.15))
                    b.addLine(to: CGPoint(x: w / 2 + eyeDX + w * 0.07, y: eyeY - h * 0.19))
                    g.stroke(b, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: max(1, w * 0.035), lineCap: .round))
                }
                // mouth
                var m = Path()
                let my = h * 0.66
                switch mood {
                case .happy:
                    m.move(to: CGPoint(x: w * 0.38, y: my - h * 0.02))
                    m.addQuadCurve(to: CGPoint(x: w * 0.62, y: my - h * 0.02), control: CGPoint(x: w / 2, y: my + h * 0.12))
                    g.fill(m, with: .color(Color(white: 0.12)))
                case .worried:
                    m.move(to: CGPoint(x: w * 0.41, y: my + h * 0.03))
                    m.addQuadCurve(to: CGPoint(x: w * 0.59, y: my + h * 0.03), control: CGPoint(x: w / 2, y: my - h * 0.05))
                    g.stroke(m, with: .color(Color(white: 0.12)), style: StrokeStyle(lineWidth: max(1, w * 0.04), lineCap: .round))
                case .waiting:
                    g.fill(Path(ellipseIn: CGRect(x: w * 0.46, y: my - h * 0.03, width: w * 0.08, height: h * 0.08)), with: .color(Color(white: 0.12)))
                case .dozing:
                    m.move(to: CGPoint(x: w * 0.45, y: my)); m.addLine(to: CGPoint(x: w * 0.55, y: my))
                    g.stroke(m, with: .color(Color(white: 0.12)), style: StrokeStyle(lineWidth: max(1, w * 0.035), lineCap: .round))
                    if w >= 28 {
                        g.draw(Text("z").font(.system(size: w * 0.22, weight: .bold)).foregroundColor(.white.opacity(0.85)),
                               at: CGPoint(x: w * 0.82, y: h * 0.18))
                    }
                case .talking:
                    let open = reduceMotion ? 0.05 : 0.02 + 0.08 * abs(sin(t * 10.5) * sin(t * 2.9 + 1))
                    g.fill(Path(ellipseIn: CGRect(x: w * 0.42, y: my - h * open / 2, width: w * 0.16, height: h * open + h * 0.02)), with: .color(Color(white: 0.12)))
                case .working:
                    let open = reduceMotion ? 0.04 : 0.025 + 0.02 * abs(sin(t * 3))
                    g.fill(Path(ellipseIn: CGRect(x: w * 0.44, y: my - h * open / 2, width: w * 0.12, height: h * open + h * 0.02)), with: .color(Color(white: 0.12)))
                case .idle:
                    m.move(to: CGPoint(x: w * 0.4, y: my - h * 0.01))
                    m.addQuadCurve(to: CGPoint(x: w * 0.6, y: my - h * 0.01), control: CGPoint(x: w / 2, y: my + h * 0.07))
                    g.stroke(m, with: .color(Color(white: 0.12)), style: StrokeStyle(lineWidth: max(1, w * 0.04), lineCap: .round))
                }
            }
            .frame(width: size, height: size)
            .offset(y: mood == .working && !reduceMotion ? CGFloat(sin(t * 2.2)) * size * 0.015 : 0)
        }
        .frame(width: size, height: size)
    }
}

/// Teardrop pointer glyph: a round body with its tip at the top-left, where the system cursor's hotspot is.
struct CometShape: Shape {
    func path(in rect: CGRect) -> Path {
        let r = rect.width * 0.34
        let c = CGPoint(x: rect.maxX - r, y: rect.maxY - r)
        let tip = CGPoint(x: rect.minX, y: rect.minY)
        let dx = tip.x - c.x, dy = tip.y - c.y
        let d = (dx * dx + dy * dy).squareRoot()
        let toTip = atan2(dy, dx)
        let phi = acos(r / d)  // angle between center→tip and center→tangent point
        var p = Path()
        p.move(to: tip)
        p.addLine(to: CGPoint(x: c.x + r * cos(toTip + phi), y: c.y + r * sin(toTip + phi)))
        p.addArc(center: c, radius: r, startAngle: .radians(toTip + phi), endAngle: .radians(toTip - phi), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// A dart pointer (tip at the top-left, where the system cursor's hotspot is) with a notched tail.
struct DartShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY + h * 0.96))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.40, y: rect.minY + h * 0.62))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.96, y: rect.minY + h * 0.52))
        p.closeSubpath()
        return p
    }
}

/// The companion itself, in the chosen style. `look` is where its eyes point (Wisp), −1…1 on each axis.
struct CursorGlyph: View {
    let style: CursorStyle
    let color: Color
    var look: CGVector = .zero
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch style {
        case .comet:
            CometShape().fill(color)
                .overlay(CometShape().stroke(.white.opacity(0.85), lineWidth: 1.2))
        case .dart:
            DartShape().fill(color)
                .overlay(DartShape().fill(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .topLeading, endPoint: .center)))
                .overlay(DartShape().stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round)))
        case .ring:   // a glowing outline, light on the page
            ZStack {
                DartShape().stroke(color.opacity(0.35), style: StrokeStyle(lineWidth: 6, lineJoin: .round)).blur(radius: 1.6)
                DartShape().stroke(color, style: StrokeStyle(lineWidth: 2.2, lineJoin: .round))
            }
        case .eye:   // Kumoro's own face, the same eye as the notch, looking where it's going
            GeometryReader { g in
                KumoroEye(size: min(g.size.width, g.size.height), direction: look == .zero ? nil : look, animated: animated)
                    .frame(width: g.size.width, height: g.size.height)
            }
        case .blossom:
            let still = !animated || reduceMotion
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: still)) { ctx in
                BlossomFace(color: color, time: still ? 0 : ctx.date.timeIntervalSinceReferenceDate)
            }
        case .wisp:
            let still = !animated || reduceMotion
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: still)) { ctx in
                WispFace(color: color, look: look, time: still ? 0 : ctx.date.timeIntervalSinceReferenceDate)
            }
        }
    }
}

/// A soft scalloped cloud, frosted in the chosen colour, with a plain dark pointer inside. The pointer keeps the
/// system cursor's direction (pointing up and left), so it reads as "the mouse", just friendlier.
struct BlossomShape: Shape {
    /// Round lobes with soft dips between them (|cos|), like a cloud.
    var petals = 7
    var depth: CGFloat = 0.14
    var turn: Double = -0.22
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let base = min(rect.width, rect.height) / 2
        var p = Path()
        let steps = 140
        for i in 0...steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            let r = base * (1 - depth + depth * CGFloat(abs(cos(Double(petals) / 2 * (a + turn)))))
            let pt = CGPoint(x: c.x + r * CGFloat(cos(a)), y: c.y + r * CGFloat(sin(a)))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// The classic Mac arrow: tip at the top-left, a straight left edge, a notch at the tail.
struct ArrowPointerShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + h * 0.86))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.30, y: rect.minY + h * 0.64))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.52, y: rect.minY + h))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.70, y: rect.minY + h * 0.92))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.49, y: rect.minY + h * 0.58))
        p.addLine(to: CGPoint(x: rect.minX + w, y: rect.minY + h * 0.58))
        p.closeSubpath()
        return p
    }
}

struct BlossomFace: View {
    let color: Color
    let time: Double
    /// Off when the real Mac pointer sits on top and is the arrow.
    var showsArrow = true

    var body: some View {
        let breathe = time == 0 ? 0.5 : (sin(time * 1.6) + 1) / 2
        let turn = -0.22 + (time == 0 ? 0 : time * 0.08)
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            // The cloud sits a little down and right of the glyph's corner, where the companion is anchored.
            let cloud = CGRect(x: s * 0.10, y: s * 0.10, width: s * 0.90, height: s * 0.90)
            ZStack(alignment: .topLeading) {
                // A soft glow, then a frosted cloud: pale at the rim, the colour deepening toward the middle.
                BlossomShape(turn: turn).fill(color.opacity(0.45))
                    .blur(radius: s * (0.07 + breathe * 0.05))
                    .frame(width: cloud.width, height: cloud.height).offset(x: cloud.minX, y: cloud.minY)
                BlossomShape(turn: turn)
                    .fill(RadialGradient(stops: [.init(color: color, location: 0),
                                                 .init(color: color.opacity(0.85), location: 0.4),
                                                 .init(color: Color(white: 0.93).opacity(0.85), location: 1)],
                                         center: UnitPoint(x: 0.53, y: 0.56), startRadius: 0, endRadius: cloud.width * 0.55))
                    .overlay(BlossomShape(turn: turn).stroke(.white.opacity(0.6), lineWidth: max(1.5, s * 0.07)).blur(radius: s * 0.02))
                    .overlay(BlossomShape(turn: turn).stroke(color.opacity(0.55), lineWidth: max(0.6, s * 0.018)))
                    .frame(width: cloud.width, height: cloud.height).offset(x: cloud.minX, y: cloud.minY)
                    .scaleEffect(0.97 + breathe * 0.04)
                if showsArrow {
                    ArrowPointerShape().fill(Color(white: 0.1))
                        .overlay(ArrowPointerShape().stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: max(0.8, s * 0.03), lineJoin: .round)))
                        .frame(width: s * 0.30, height: s * 0.42)
                        .offset(x: s * 0.42, y: s * 0.33)
                }
            }
            .frame(width: s, height: s, alignment: .topLeading)
        }
    }
}

/// Kumoro's own cursor: a comet with a soft breathing glow, a sheen, and two eyes that blink and look
/// where it's heading.
private struct WispFace: View {
    let color: Color
    let look: CGVector
    let time: Double

    var body: some View {
        let breathe = time == 0 ? 0.5 : (sin(time * 2.1) + 1) / 2
        let blink = time != 0 && time.truncatingRemainder(dividingBy: 4.3) < 0.13
        ZStack {
            CometShape().fill(color.opacity(0.45))
                .blur(radius: 3 + breathe * 3)
                .scaleEffect(1.04 + breathe * 0.1)
            CometShape().fill(color)
            CometShape().fill(LinearGradient(colors: [.white.opacity(0.5), .clear], startPoint: .topLeading, endPoint: .center))
            CometShape().stroke(.white.opacity(0.9), lineWidth: 1.1)
            Canvas { g, size in
                let r = size.width * 0.34
                let c = CGPoint(x: size.width - r, y: size.height - r)
                for side in [-1.0, 1.0] {
                    let ex = c.x + side * r * 0.36 + look.dx * r * 0.1
                    let ey = c.y - r * 0.08 + look.dy * r * 0.1
                    let ew = r * 0.32, eh = blink ? r * 0.07 : r * 0.46
                    g.fill(Path(ellipseIn: CGRect(x: ex - ew / 2, y: ey - eh / 2, width: ew, height: eh)), with: .color(.white))
                    if !blink {
                        let pr = r * 0.13
                        let px = ex + look.dx * ew * 0.22, py = ey + look.dy * eh * 0.2
                        g.fill(Path(ellipseIn: CGRect(x: px - pr, y: py - pr, width: pr * 2, height: pr * 2)), with: .color(Color(white: 0.1)))
                    }
                }
            }
        }
    }
}

/// A fading tail through recent positions: thin and faint at the old end, full at the head. Drawn only in the
/// points' bounding box so a moving cursor doesn't redraw the whole screen.
private struct CursorTrail: View {
    let points: [CGPoint]
    let color: Color
    let width: CGFloat

    var body: some View {
        let pad = width * 2
        let minX = (points.map(\.x).min() ?? 0) - pad, minY = (points.map(\.y).min() ?? 0) - pad
        let maxX = (points.map(\.x).max() ?? 0) + pad, maxY = (points.map(\.y).max() ?? 0) + pad
        Canvas { g, _ in
            guard points.count > 1 else { return }
            for i in 1..<points.count {
                let f = Double(i) / Double(points.count - 1)
                var p = Path()
                p.move(to: CGPoint(x: points[i - 1].x - minX, y: points[i - 1].y - minY))
                p.addLine(to: CGPoint(x: points[i].x - minX, y: points[i].y - minY))
                g.stroke(p, with: .color(color.opacity(0.04 + 0.5 * f)),
                         style: StrokeStyle(lineWidth: width * (0.2 + 0.8 * f), lineCap: .round))
            }
        }
        .frame(width: maxX - minX, height: maxY - minY)
        .shadow(color: color.opacity(0.5), radius: 4)
        .offset(x: minX, y: minY)
    }
}

/// Layered glow around what the assistant is clicking, with a ripple from the click point. Lasts about a second and a half.
private struct TargetGlow: View {
    let rect: CGRect
    let point: CGPoint
    let start: Date
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let age = ctx.date.timeIntervalSince(start)
            let fade = age < 1.1 ? 1 : max(0, 1 - (age - 1.1) / 0.4)
            let pulse = (sin(age * 7) + 1) / 2
            let radius = min(max(min(rect.width, rect.height) * 0.2, 5), 14)
            let ripple = 10 + min(age / 0.6, 1) * 46
            ZStack(alignment: .topLeading) {
                ZStack {
                    ForEach(0..<4, id: \.self) { i in
                        RoundedRectangle(cornerRadius: radius + CGFloat(i) * 3, style: .continuous)
                            .inset(by: -CGFloat(i) * 3 - 2)
                            .stroke(color.opacity([0.55, 0.3, 0.18, 0.1][i] * (0.7 + 0.3 * pulse)), lineWidth: CGFloat(4 - i))
                    }
                    RoundedRectangle(cornerRadius: radius, style: .continuous).inset(by: -2)
                        .stroke(color.opacity(0.85), lineWidth: 1.4)
                }
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                Circle()
                    .stroke(color.opacity(max(0, 1 - age / 0.6)), lineWidth: 2)
                    .frame(width: ripple, height: ripple)
                    .offset(x: point.x - ripple / 2, y: point.y - ripple / 2)
            }
            .opacity(fade)
        }
    }
}

/// A temporary labelled marker (local control API): a small companion glyph with a caption.
struct CursorMarker: Identifiable {
    let id = UUID()
    var point: NSPoint   // global AppKit coordinates
    var caption: String?
    var colorHex: String?

    var color: Color? {
        guard let h = colorHex?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// Where the companion is and what it's doing. `tip` is the glyph's point in global AppKit coordinates.
@MainActor @Observable
final class CursorMotion {
    enum Mode { case following, flying, pointing }

    /// A quadratic Bézier arc, evaluated per display frame by the view (so it runs at the screen's refresh rate).
    struct Flight {
        let from: NSPoint, control: NSPoint, to: NSPoint
        let start: Date
        let duration: TimeInterval

        /// Tip position, rotation (degrees, 0 = resting) and scale at `date`.
        func pose(at date: Date) -> (tip: NSPoint, rotation: Double, scale: CGFloat) {
            let lin = min(1, max(0, date.timeIntervalSince(start) / duration))
            let t = lin * lin * (3 - 2 * lin)   // smoothstep ease-in-out
            let u = 1 - t
            let x = u * u * from.x + 2 * u * t * control.x + t * t * to.x
            let y = u * u * from.y + 2 * u * t * control.y + t * t * to.y
            // Face the direction of travel. The glyph's tip points up-left (−135° with y down) at rest.
            let dx = 2 * u * (control.x - from.x) + 2 * t * (to.x - control.x)
            let dy = 2 * u * (control.y - from.y) + 2 * t * (to.y - control.y)
            let heading = atan2(-dy, dx) * 180 / .pi
            return (NSPoint(x: x, y: y), heading + 135, 1 + sin(lin * .pi) * 0.3)   // swells mid-flight
        }
    }

    var tip = NSPoint.zero
    var mode: Mode = .following
    var flight: Flight?
    var shown = false
    var pointText = ""
    var pointVisible = false
    var pointPop: CGFloat = 1
    /// Recent positions while following (the tail), newest last.
    var trail: [(p: NSPoint, t: Date)] = []
    /// What the assistant is clicking (global AppKit coordinates) and when.
    var target: (rect: CGRect, at: Date)?
    /// Extra labelled markers shown at once (local control API), until `markersUntil`.
    var markers: [CursorMarker] = []
    /// A caption to say when it lands instead of a stock phrase.
    var pointCaption: String?
}

/// One per screen: a full-screen, click-through canvas the glyph moves across.
/// The window never moves; SwiftUI springs the glyph, which is what makes it feel smooth.
struct CursorCompanionView: View {
    let screenFrame: CGRect
    let motion: CursorMotion
    let app = AppState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func toLocal(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y) }

    /// Speed and direction from the tail (points per second, y down), for leaning into moves and where the eyes look.
    private var velocity: CGVector {
        guard let a = motion.trail.first, let b = motion.trail.last, b.t.timeIntervalSince(a.t) > 0.02 else { return .zero }
        let dt = b.t.timeIntervalSince(a.t)
        return CGVector(dx: (b.p.x - a.p.x) / dt, dy: -(b.p.y - a.p.y) / dt)
    }

    var body: some View {
        let color = Palette.cursor[app.settings.cursorColor % Palette.cursor.count].color
        let size = 20 * min(max(app.settings.cursorScale, 0.7), 1.6) * (app.settings.cursorStyle == .blossom ? 1.5 : [.wisp, .eye].contains(app.settings.cursorStyle) ? 1.15 : 1)
        TimelineView(.animation(minimumInterval: nil, paused: motion.flight == nil)) { ctx in
            let pose = motion.flight?.pose(at: ctx.date) ?? (tip: motion.tip, rotation: 0, scale: 1)
            let local = toLocal(pose.tip)
            let onScreen = screenFrame.contains(pose.tip)
            // Following: lean a little into the move (up to 14°) and look that way.
            let v = motion.flight == nil ? velocity : .zero
            let speed = hypot(v.dx, v.dy)
            let lean = motion.mode == .following && !reduceMotion ? Double(max(-14, min(14, v.dx / 70))) : 0
            let look: CGVector = {
                if let f = motion.flight {   // heading along the arc
                    let a = f.pose(at: ctx.date.addingTimeInterval(0.03)).tip, b = pose.tip
                    let d = hypot(a.x - b.x, a.y - b.y)
                    return d > 0.5 ? CGVector(dx: (a.x - b.x) / d, dy: -(a.y - b.y) / d) : .zero
                }
                return speed > 40 ? CGVector(dx: v.dx / speed, dy: v.dy / speed) : .zero
            }()
            ZStack(alignment: .topLeading) {
                Color.clear
                if let t = motion.target, screenFrame.intersects(t.rect) {
                    let r = t.rect
                    let tl = self.toLocal(NSPoint(x: r.minX, y: r.maxY))
                    TargetGlow(rect: CGRect(origin: tl, size: r.size), point: CGPoint(x: tl.x + r.width / 2, y: tl.y + r.height / 2),
                               start: t.at, color: color)
                }
                ForEach(motion.markers.filter { screenFrame.contains($0.point) }) { m in
                    let c = m.color ?? color
                    let at = self.toLocal(m.point)
                    HStack(alignment: .top, spacing: 5) {
                        CursorGlyph(style: app.settings.cursorStyle, color: c, animated: false)
                            .frame(width: size * 0.9, height: size * 0.9)
                            .shadow(color: c.opacity(0.7), radius: 6)
                        if let cap = m.caption, !cap.isEmpty {
                            Text(cap).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(c))
                                .offset(y: 8)
                        }
                    }
                    .fixedSize()
                    .offset(x: at.x, y: at.y)
                    .transition(.scale(scale: 0.5, anchor: .topLeading).combined(with: .opacity))
                }
                if app.settings.cursorTrail, !reduceMotion, motion.shown, onScreen {
                    let tail = CGPoint(x: size * 0.62, y: size * 0.62)   // the tail streams from the round body, not the tip
                    let pts: [CGPoint] = motion.flight.map { f in
                        stride(from: 0.22, through: 0, by: -0.018).map { self.toLocal(f.pose(at: ctx.date.addingTimeInterval(-$0)).tip) }
                    } ?? motion.trail.filter { ctx.date.timeIntervalSince($0.t) > 0.03 }.map { self.toLocal($0.p) }
                    CursorTrail(points: pts.map { CGPoint(x: $0.x + tail.x, y: $0.y + tail.y) }, color: color, width: size * 0.42)
                }
                HStack(alignment: .top, spacing: 6) {
                    glyph(color: color, rotation: pose.rotation + lean, scale: pose.scale, size: size, look: look)
                    bubble(color: color)
                }
                .fixedSize()
                .offset(x: local.x, y: local.y)
                // Snappy, slightly bouncy trailing while following (Clicky's spring); the arc drives itself while flying.
                .animation(motion.mode == .following && !reduceMotion ? Animation.spring(response: 0.2, dampingFraction: 0.6) : nil, value: local)
            }
            .frame(width: screenFrame.width, height: screenFrame.height)
            .opacity(onScreen && motion.shown ? 1 : 0)
        }
        .allowsHitTesting(false)
    }

    /// Pointer, waveform and spinner all stay in the tree and cross-fade, so switching states never pops.
    private func glyph(color: Color, rotation: Double, scale: CGFloat, size: CGFloat, look: CGVector) -> some View {
        let state = app.voiceState
        let listening = state == .listening
        let busy = state == .transcribing || state == .thinking
        return ZStack {
            CursorGlyph(style: app.settings.cursorStyle, color: color, look: look, animated: motion.shown)
                .frame(width: size, height: size)
                .shadow(color: color.opacity(0.6 + (scale - 1)), radius: 5 + (scale - 1) * 20)
                .rotationEffect(.degrees(rotation), anchor: .topLeading)
                .animation(motion.flight == nil ? .spring(response: 0.3, dampingFraction: 0.6) : nil, value: rotation)
                .scaleEffect(scale, anchor: .topLeading)
                .opacity(listening || busy ? 0 : 1)
            CursorWaveform(color: color, active: listening && !reduceMotion)
                .opacity(listening ? 1 : 0)
            CursorSpinner(color: color, active: busy && !reduceMotion)
                .opacity(busy ? 1 : 0)
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.18), value: state)
    }

    @ViewBuilder private func bubble(color: Color) -> some View {
        if motion.mode == .pointing, !motion.pointText.isEmpty {
            Text(motion.pointText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color)
                    .shadow(color: color.opacity(0.5 + (1 - motion.pointPop)), radius: 6 + (1 - motion.pointPop) * 16))
                .scaleEffect(motion.pointPop, anchor: .leading)
                .opacity(motion.pointVisible ? 1 : 0)
                .offset(y: 10)
        } else if app.call == nil, app.speech.state == .speaking || app.speech.state == .paused, !app.speech.captionText.isEmpty {
            CaptionView(color: color)
                .offset(y: 10)
                .transition(.opacity)
        } else if let label = statusLabel {
            HStack(spacing: 5) {
                Image(systemName: statusSymbol)
                    .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                    .foregroundStyle(app.speech.isRecording ? .red : color)
                Text(label).lineLimit(2)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(0.4)))
            .offset(y: 10)
            .transition(.opacity)
        }
    }

    private var statusLabel: String? {
        switch app.voiceState {
        case .listening: return app.voiceMode == .dictation ? (app.handsFreeDictation ? "Dictating — press again to stop" : "Dictating…") : "Listening…"
        case .transcribing: return "Transcribing…"
        case .thinking: return "Thinking…"
        case .speaking: return nil
        case .error: return app.speech.lastError
        default: return app.cursorBubble
        }
    }

    private var statusSymbol: String {
        switch app.voiceState {
        case .listening: return "waveform"
        case .transcribing: return "text.bubble"
        case .thinking: return "ellipsis"
        case .error: return "exclamationmark.triangle"
        default: return "sparkle"
        }
    }
}

/// Five bars that breathe on their own and jump with your voice while the mic is open.
private struct CursorWaveform: View {
    let color: Color
    let active: Bool
    private let profile: [CGFloat] = [0.4, 0.7, 1.0, 0.7, 0.4]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40, paused: !active)) { ctx in
            let level = AppState.shared.speech.inputLevel   // read here so only the bars redraw with the mic
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    let voice = pow(min(level * 1.6, 1), 0.8) * 11 * profile[i]
                    let breathe = (sin(CGFloat(t) * 3.6 + CGFloat(i) * 0.35) + 1) / 2 * 1.5
                    RoundedRectangle(cornerRadius: 1.25, style: .continuous)
                        .fill(color)
                        .frame(width: 2.5, height: 3 + voice + breathe)
                }
            }
            .shadow(color: color.opacity(0.6), radius: 5)
        }
    }
}

private struct CursorSpinner: View {
    let color: Color
    let active: Bool

    var body: some View {
        TimelineView(.animation(paused: !active)) { ctx in
            let turn = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.8) / 0.8
            Circle()
                .trim(from: 0.15, to: 0.85)
                .stroke(AngularGradient(colors: [color.opacity(0), color], center: .center),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .frame(width: 14, height: 14)
                .rotationEffect(.degrees(turn * 360))
                .shadow(color: color.opacity(0.6), radius: 5)
        }
    }
}

/// Transparent click-through windows, one per screen, that the companion glides across.
/// Mouse-move monitoring needs no permission. Following runs on a timer only while the pointer moves.
@MainActor
final class CursorCompanionController {
    private let motion = CursorMotion()
    private var windows: [NSPanel] = []
    private var screenFrames: [CGRect] = []
    private var monitors: [Any] = []
    private var timer: Timer?
    private var stillTicks = 0
    private var visible = false
    private var script: Task<Void, Never>?
    private var hiddenTour: Task<Void, Never>?   // a tour's pacing while the companion isn't showing
    private var returnFrom: NSPoint?   // pointer position when the return flight began; moving away cancels it
    private static let followOffset = NSPoint(x: 10, y: -12)
    private static let phrases = ["right here!", "this one!", "over here!", "here it is!", "found it!"]

    private var followTarget: NSPoint {
        let m = NSEvent.mouseLocation
        return NSPoint(x: m.x + Self.followOffset.x, y: m.y + Self.followOffset.y)
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func apply() { sync(active: false) }

    /// Shown when enabled and undocked, and always while you're talking to it or it's working/answering
    /// (so holding ⌃⌥ brings the cursor up even when it's docked).
    func sync(active: Bool) {
        let s = AppState.shared.settings
        // Also stays up while it's pointing, showing markers or glowing (e.g. for the local control API) even when docked.
        let busy = script != nil || !motion.markers.isEmpty || motion.target != nil
        // A live Kumoro overlay owns the pointer decoration until it closes.
        let want = !KumoroSession.shared.isActive && (active || busy || (s.cursorEnabled && !s.cursorDocked))
        for w in windows { w.sharingType = s.showInScreenRecordings ? .readOnly : .none }
        if want, visible, NSScreen.screens.map(\.frame) != screenFrames { buildWindows() }   // displays changed
        guard want != visible else { return }
        visible = want
        if want { show() } else { hide() }
    }

    /// Arc over to a point on screen (global coordinates), say so, hold, then fly back to the pointer.
    func fly(to point: NSPoint, hold: TimeInterval = 3.5, caption: String? = nil) {
        guard visible else { return }
        cancelScript()
        motion.pointCaption = caption.map { String($0.prefix(80)) }
        let target = NSPoint(x: point.x + 2, y: point.y - 2)
        script = Task { [weak self] in
            guard let self else { return }
            UISound.whoosh.play()
            guard await self.arc(to: target) else { return }
            UISound.land.play()
            await self.showPointer(hold: hold)
            guard !Task.isCancelled else { return }
            self.returnFrom = NSEvent.mouseLocation
            guard await self.arc(to: self.followTarget) else { return }
            self.resumeFollowing()
        }
        startTimer()
    }

    /// Visits each point in order with quick hops, calling `arrived(i)` as it lands on each, then flies home.
    /// Without the companion showing, the same pacing still reveals things one by one.
    func tour(_ points: [NSPoint], pause: TimeInterval, arrived: @escaping @MainActor (Int) -> Void, finished: @escaping @MainActor () -> Void) {
        cancelScript()
        guard visible else {
            hiddenTour = Task {
                for i in points.indices {
                    guard !Task.isCancelled else { return }
                    arrived(i)
                    try? await Task.sleep(for: .seconds(pause))
                }
                finished()
            }
            return
        }
        script = Task { [weak self] in
            guard let self else { return }
            UISound.whoosh.play()
            for (i, p) in points.enumerated() {
                guard await self.arc(to: NSPoint(x: p.x + 2, y: p.y - 2), hop: pause) else { return }
                arrived(i)
                try? await Task.sleep(for: .seconds(pause * 0.5))
                guard !Task.isCancelled else { return }
            }
            finished()
            self.returnFrom = NSEvent.mouseLocation
            guard await self.arc(to: self.followTarget) else { return }
            self.resumeFollowing()
        }
        startTimer()
    }

    /// Glows around what the assistant is about to click (global AppKit rect), with a ripple from its middle.
    func highlight(_ rect: CGRect) {
        guard visible else { return }
        let at = Date()
        motion.target = (rect, at)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard let self, self.motion.target?.at == at else { return }
            self.motion.target = nil
        }
    }

    /// Shows labelled markers for a while (local control API).
    func showMarkers(_ markers: [CursorMarker], for seconds: TimeInterval) {
        guard visible else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { motion.markers = markers }
        let ids = markers.map(\.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, min(seconds, 60))) { [weak self] in
            guard let self, self.motion.markers.map(\.id) == ids else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.motion.markers = [] }
        }
    }

    /// Clears markers, glows and any pointing.
    func clearMarkers() {
        withAnimation(.easeOut(duration: 0.2)) { motion.markers = [] }
        motion.target = nil
        stopScript()
    }

    /// Stops a tour (or any scripted flight) and goes back to following the pointer.
    func stopScript() {
        hiddenTour?.cancel(); hiddenTour = nil
        guard script != nil else { return }
        if visible { resumeFollowing() } else { cancelScript() }
    }

    // MARK: Flight

    /// Flies along an arc; returns false if cancelled on the way. `hop` caps the flight time (tours).
    private func arc(to end: NSPoint, hop: TimeInterval? = nil) async -> Bool {
        let start = motion.tip
        let distance = hypot(end.x - start.x, end.y - start.y)
        if reduceMotion || distance < 2 {
            motion.mode = .flying
            motion.tip = end
            return !Task.isCancelled
        }
        let duration: TimeInterval
        if let hop { duration = min(max(distance / 1600, 0.1), hop) }   // tours: quick hops
        else { duration = min(max(distance / 800, 0.6), 1.4) }          // short hops are quick, long ones swoop
        let mid = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let control = NSPoint(x: mid.x, y: mid.y + min(distance * 0.2, 80))   // bow upward
        motion.mode = .flying
        motion.flight = .init(from: start, control: control, to: end, start: Date(), duration: duration)
        try? await Task.sleep(for: .seconds(duration))
        guard !Task.isCancelled else { return false }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {   // settle rotation and size on landing
            motion.tip = end
            motion.flight = nil
        }
        return true
    }

    /// Pops a short bubble next to the target, types it out, holds, and fades it.
    private func showPointer(hold: TimeInterval) async {
        motion.mode = .pointing
        motion.pointText = ""
        motion.pointPop = 0.5
        motion.pointVisible = true
        let phrase = motion.pointCaption.flatMap { $0.isEmpty ? nil : $0 } ?? Self.phrases.randomElement() ?? "right here!"
        for (i, ch) in phrase.enumerated() {
            motion.pointText.append(ch)
            if i == 0 { withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) { motion.pointPop = 1 } }
            try? await Task.sleep(for: .milliseconds(Int.random(in: 30...60)))
            guard !Task.isCancelled else { return }
        }
        try? await Task.sleep(for: .seconds(hold))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.3)) { motion.pointVisible = false }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func cancelScript() {
        script?.cancel(); script = nil
        hiddenTour?.cancel(); hiddenTour = nil
        returnFrom = nil
        motion.flight = nil
        motion.pointVisible = false
        motion.pointText = ""
    }

    private func resumeFollowing() {
        cancelScript()
        motion.trail = []
        motion.mode = .following
        motion.tip = followTarget   // spring home from wherever the glyph is drawn now
        stillTicks = 0
        startTimer()
    }

    // MARK: Windows

    private func buildWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { screen in
            let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)   // above guide marks (and open menus)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.sharingType = AppState.shared.settings.showInScreenRecordings ? .readOnly : .none
            p.contentView = NSHostingView(rootView: CursorCompanionView(screenFrame: screen.frame, motion: motion))
            p.setFrame(screen.frame, display: false)
            p.setAccessibilityElement(false)
            if visible { p.orderFrontRegardless() }
            return p
        }
        screenFrames = NSScreen.screens.map(\.frame)
    }

    private func show() {
        if windows.isEmpty || screenFrames != NSScreen.screens.map(\.frame) { buildWindows() }
        motion.mode = .following
        motion.tip = followTarget   // appear right at the pointer, no glide from far away
        windows.forEach { $0.orderFrontRegardless() }
        withAnimation(.easeOut(duration: 0.22)) { motion.shown = true }
        if monitors.isEmpty {
            let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
            if let g = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { _ in
                MainActor.assumeIsolated { self.startTimer() }
            }) { monitors.append(g) }
            if let l = NSEvent.addLocalMonitorForEvents(matching: events, handler: { e in
                MainActor.assumeIsolated { self.startTimer() }
                return e
            }) { monitors.append(l) }
        }
        startTimer()
    }

    private func hide() {
        cancelScript()
        motion.trail = []
        motion.target = nil
        motion.markers = []
        motion.mode = .following
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        timer?.invalidate(); timer = nil
        withAnimation(.easeIn(duration: 0.18)) { motion.shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.visible else { return }
            self.windows.forEach { $0.orderOut(nil) }
        }
    }

    private func startTimer() {
        stillTicks = 0
        guard timer == nil, visible else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            Task { @MainActor in self.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Feeds the pointer position to the view (which springs toward it); stops once the pointer has been still for half a second.
    private func tick() {
        switch motion.mode {
        case .following:
            let target = followTarget
            if AppState.shared.settings.cursorTrail {   // the tail: the last quarter second of positions
                let now = Date()
                motion.trail.append((target, now))
                motion.trail.removeAll { now.timeIntervalSince($0.t) > 0.25 }
            }
            if target != motion.tip {
                motion.tip = target
                stillTicks = 0
            } else {
                stillTicks += 1
                if stillTicks > 30 { timer?.invalidate(); timer = nil; motion.trail = [] }
            }
        case .flying, .pointing:
            // Heading home and you've moved on: stop the flight and just follow.
            if let from = returnFrom {
                let m = NSEvent.mouseLocation
                if hypot(m.x - from.x, m.y - from.y) > 100 { resumeFollowing() }
            }
        }
    }
}


/// The spoken sentence, lighting up word by word in sync with the voice.
struct CaptionView: View {
    let color: Color
    let speech = AppState.shared.speech

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let text = speech.captionText
            let n = speech.captionProgress(at: ctx.date)
            let idx = text.index(text.startIndex, offsetBy: min(n, text.count))
            (Text(text[..<idx]).foregroundColor(.white) + Text(text[idx...]).foregroundColor(.white.opacity(0.4)))
                .font(.callout.weight(.medium))
                .lineLimit(4)
                .frame(maxWidth: 250, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(color.opacity(0.5)))
        .accessibilityLabel(speech.captionText)
    }
}
