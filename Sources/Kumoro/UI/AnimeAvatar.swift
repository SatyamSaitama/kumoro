import SwiftUI

/// Code-drawn, fan-style anime avatars (original drawings — no copied artwork). Each character has a signature look,
/// and the face reacts to the agent's mood (blink, working, happy, worried, dozing).
struct AnimeAvatar: View {
    let character: AnimeCharacter
    var mood: AgentAvatar.Mood = .idle
    var size: CGFloat = 40
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion || size < 22)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, sz in
                AnimeDrawing(look: character.look, mood: mood, time: reduceMotion ? 0 : t).draw(in: &g, size: sz)
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: max(1, size * 0.025)))
            .offset(y: reduceMotion ? 0 : mood == .working ? CGFloat(sin(t * 2.2)) * size * 0.015
                                        : mood == .talking ? CGFloat(sin(t * 4.3)) * size * 0.01 : 0)
            .rotationEffect(.degrees(mood == .talking && !reduceMotion ? sin(t * 1.7) * 1.5 : 0))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("\(character.name) avatar")
    }
}

struct AnimeLook {
    enum Hair { case spiky, pineapple, silverTilt, messy, long, longBangs, curly, pompadour, short, lightning, ponytail }
    enum Eyes { case normal, sleepy, wideBags, smile, big }
    enum Extra { case headband, kakashiBand, whiskers, mask, strawHat, scarUnderEye, sunglassesUp, foreheadScar, hanafuda,
                 goldEarrings, longNose, haoriCheck(Color, Color), haoriTriangles, haoriSplit, shirt(Color), eyebrowsThick }
    var bg: Color
    var skin: Color
    var hair: Color
    var hair2: Color? = nil
    var eye: Color
    var hairStyle: Hair
    var eyes: Eyes = .normal
    var extras: [Extra] = []
}

extension AnimeCharacter {
    var look: AnimeLook {
        let skin = Color(red: 1.0, green: 0.86, blue: 0.74)
        let tan = Color(red: 0.93, green: 0.74, blue: 0.58)
        let pale = Color(red: 1.0, green: 0.92, blue: 0.86)
        switch self {
        case .naruto:
            return AnimeLook(bg: Color(red: 0.98, green: 0.55, blue: 0.16), skin: tan, hair: Color(red: 1, green: 0.84, blue: 0.2), eye: .blue,
                             hairStyle: .spiky, extras: [.headband, .whiskers, .shirt(Color(red: 0.95, green: 0.45, blue: 0.1))])
        case .shikamaru:
            return AnimeLook(bg: Color(red: 0.36, green: 0.44, blue: 0.3), skin: skin, hair: Color(white: 0.1), eye: Color(white: 0.2),
                             hairStyle: .pineapple, eyes: .sleepy, extras: [.headband, .shirt(Color(red: 0.35, green: 0.42, blue: 0.3))])
        case .kakashi:
            return AnimeLook(bg: Color(red: 0.2, green: 0.3, blue: 0.45), skin: skin, hair: Color(white: 0.88), eye: Color(white: 0.2),
                             hairStyle: .silverTilt, eyes: .sleepy, extras: [.mask, .kakashiBand, .shirt(Color(red: 0.25, green: 0.35, blue: 0.3))])
        case .sai:
            return AnimeLook(bg: Color(red: 0.55, green: 0.56, blue: 0.62), skin: pale, hair: Color(white: 0.08), eye: Color(white: 0.1),
                             hairStyle: .short, eyes: .smile, extras: [.shirt(Color(white: 0.12))])
        case .luffy:
            return AnimeLook(bg: Color(red: 0.86, green: 0.2, blue: 0.2), skin: tan, hair: Color(white: 0.08), eye: Color(white: 0.1),
                             hairStyle: .messy, extras: [.scarUnderEye, .strawHat, .shirt(Color(red: 0.8, green: 0.1, blue: 0.12))])
        case .zoro:
            return AnimeLook(bg: Color(red: 0.2, green: 0.45, blue: 0.3), skin: tan, hair: Color(red: 0.3, green: 0.75, blue: 0.35), eye: Color(white: 0.15),
                             hairStyle: .short, eyes: .sleepy, extras: [.goldEarrings, .eyebrowsThick, .shirt(Color(white: 0.95))])
        case .nami:
            return AnimeLook(bg: Color(red: 0.3, green: 0.6, blue: 0.9), skin: skin, hair: Color(red: 1, green: 0.5, blue: 0.15), eye: Color(red: 0.55, green: 0.3, blue: 0.15),
                             hairStyle: .long, eyes: .big, extras: [.shirt(Color(red: 0.2, green: 0.5, blue: 0.85))])
        case .robin:
            return AnimeLook(bg: Color(red: 0.42, green: 0.3, blue: 0.55), skin: skin, hair: Color(white: 0.07), eye: Color(red: 0.2, green: 0.4, blue: 0.8),
                             hairStyle: .longBangs, extras: [.shirt(Color(red: 0.35, green: 0.2, blue: 0.45))])
        case .franky:
            return AnimeLook(bg: Color(red: 0.2, green: 0.6, blue: 0.85), skin: tan, hair: Color(red: 0.25, green: 0.6, blue: 1), eye: Color(white: 0.15),
                             hairStyle: .pompadour, extras: [.sunglassesUp, .shirt(Color(red: 0.95, green: 0.4, blue: 0.5))])
        case .usopp:
            return AnimeLook(bg: Color(red: 0.8, green: 0.6, blue: 0.2), skin: Color(red: 0.72, green: 0.5, blue: 0.34), hair: Color(white: 0.08), eye: Color(white: 0.1),
                             hairStyle: .curly, extras: [.longNose, .shirt(Color(red: 0.55, green: 0.4, blue: 0.2))])
        case .l:
            return AnimeLook(bg: Color(red: 0.22, green: 0.22, blue: 0.26), skin: pale, hair: Color(white: 0.06), eye: Color(white: 0.05),
                             hairStyle: .messy, eyes: .wideBags, extras: [.shirt(Color(white: 0.96))])
        case .near:
            return AnimeLook(bg: Color(red: 0.62, green: 0.68, blue: 0.78), skin: pale, hair: Color(white: 0.96), eye: Color(white: 0.2),
                             hairStyle: .curly, eyes: .big, extras: [.shirt(Color(white: 0.98))])
        case .tanjiro:
            return AnimeLook(bg: Color(red: 0.2, green: 0.5, blue: 0.4), skin: skin, hair: Color(red: 0.45, green: 0.12, blue: 0.1), eye: Color(red: 0.6, green: 0.15, blue: 0.12),
                             hairStyle: .short, extras: [.foreheadScar, .hanafuda, .haoriCheck(Color(red: 0.15, green: 0.55, blue: 0.4), Color(white: 0.08))])
        case .zenitsu:
            return AnimeLook(bg: Color(red: 0.95, green: 0.75, blue: 0.2), skin: skin, hair: Color(red: 1, green: 0.85, blue: 0.25), hair2: Color(red: 0.95, green: 0.45, blue: 0.1), eye: Color(red: 0.6, green: 0.4, blue: 0.1),
                             hairStyle: .lightning, eyes: .big, extras: [.haoriTriangles])
        case .giyu:
            return AnimeLook(bg: Color(red: 0.2, green: 0.35, blue: 0.6), skin: skin, hair: Color(white: 0.07), eye: Color(red: 0.2, green: 0.3, blue: 0.7),
                             hairStyle: .ponytail, eyes: .sleepy, extras: [.haoriSplit])
        }
    }
}

struct AnimeDrawing {
    let look: AnimeLook
    let mood: AgentAvatar.Mood
    let time: Double

    func draw(in g: inout GraphicsContext, size: CGSize) {
        let w = size.width, h = size.height
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
        func r(_ x: CGFloat, _ y: CGFloat, _ rw: CGFloat, _ rh: CGFloat) -> CGRect { CGRect(x: x * w, y: y * h, width: rw * w, height: rh * h) }
        let ink = Color(white: 0.08)
        let line = max(1, w * 0.025)

        // Background
        g.fill(Path(ellipseIn: r(0, 0, 1, 1)), with: .linearGradient(Gradient(colors: [look.bg, look.bg.opacity(0.7)]), startPoint: .zero, endPoint: p(1, 1)))

        // Hair behind the head (long styles)
        switch look.hairStyle {
        case .long, .longBangs:
            g.fill(Path(roundedRect: r(0.2, 0.2, 0.6, 0.85), cornerRadius: w * 0.25), with: .color(look.hair))
        case .ponytail:
            g.fill(Path(roundedRect: r(0.26, 0.22, 0.48, 0.7), cornerRadius: w * 0.2), with: .color(look.hair))
        default: break
        }

        // Clothes
        var clothes = Path()
        clothes.move(to: p(0.12, 1.02))
        clothes.addQuadCurve(to: p(0.88, 1.02), control: p(0.5, 0.72))
        clothes.closeSubpath()
        let shirt: Color = look.extras.compactMap { if case .shirt(let c) = $0 { return c } else { return nil } }.first ?? Color(white: 0.2)
        g.fill(clothes, with: .color(shirt))
        for e in look.extras {
            switch e {
            case .haoriCheck(let a, let b):
                var gc = g
                gc.clip(to: clothes)
                gc.fill(clothes, with: .color(b))
                let s = w * 0.08
                for i in 0..<14 { for j in 0..<5 where (i + j) % 2 == 0 {
                    gc.fill(Path(CGRect(x: CGFloat(i) * s, y: h * 0.78 + CGFloat(j) * s, width: s, height: s)), with: .color(a))
                } }
            case .haoriTriangles:
                g.fill(clothes, with: .color(Color(red: 1, green: 0.8, blue: 0.2)))
                for i in 0..<6 {
                    var tri = Path()
                    let x = 0.14 + CGFloat(i) * 0.13
                    tri.move(to: p(x, 1.0)); tri.addLine(to: p(x + 0.065, 0.88)); tri.addLine(to: p(x + 0.13, 1.0))
                    g.fill(tri, with: .color(.white.opacity(0.9)))
                }
            case .haoriSplit:
                g.fill(Path(r(0.1, 0.78, 0.4, 0.3)), with: .color(Color(red: 0.55, green: 0.12, blue: 0.15)))
                g.fill(Path(r(0.5, 0.78, 0.4, 0.3)), with: .color(Color(red: 0.75, green: 0.75, blue: 0.2)))
            default: break
            }
        }

        // Neck + face
        g.fill(Path(r(0.43, 0.7, 0.14, 0.12)), with: .color(look.skin.opacity(0.95)))
        let face = r(0.26, 0.26, 0.48, 0.52)
        var facePath = Path()
        facePath.move(to: p(0.26, 0.42))
        facePath.addQuadCurve(to: p(0.5, 0.79), control: p(0.27, 0.72))
        facePath.addQuadCurve(to: p(0.74, 0.42), control: p(0.73, 0.72))
        facePath.addQuadCurve(to: p(0.26, 0.42), control: p(0.5, 0.18))
        g.fill(facePath, with: .color(look.skin))
        _ = face

        // Eyes
        let blink = time.truncatingRemainder(dividingBy: 4.3) < 0.12
        let eyeY: CGFloat = 0.54
        for (i, x) in [0.39, 0.61].enumerated() {
            let cx = CGFloat(x)
            let closed = blink || mood == .dozing
            if mood == .happy || look.eyes == .smile {
                var a = Path(); a.move(to: p(cx - 0.055, eyeY + 0.01)); a.addQuadCurve(to: p(cx + 0.055, eyeY + 0.01), control: p(cx, eyeY - 0.05))
                g.stroke(a, with: .color(ink), style: StrokeStyle(lineWidth: line, lineCap: .round))
            } else if closed {
                var a = Path(); a.move(to: p(cx - 0.05, eyeY)); a.addQuadCurve(to: p(cx + 0.05, eyeY), control: p(cx, eyeY + 0.03))
                g.stroke(a, with: .color(ink), style: StrokeStyle(lineWidth: line, lineCap: .round))
            } else {
                let big = look.eyes == .big || look.eyes == .wideBags
                let eh: CGFloat = look.eyes == .sleepy ? 0.05 : (big ? 0.1 : 0.08)
                let ew: CGFloat = big ? 0.12 : 0.1
                g.fill(Path(ellipseIn: r(cx - ew / 2, eyeY - eh / 2, ew, eh)), with: .color(.white))
                let look2: CGFloat = mood == .working ? CGFloat(sin(time * 1.6)) * 0.015 : 0
                let iris = r(cx - 0.035 + look2, eyeY - min(eh, 0.07) / 2, 0.07, min(eh, 0.07))
                g.fill(Path(ellipseIn: iris), with: .color(look.eye))
                g.fill(Path(ellipseIn: r(cx - 0.012 + look2, eyeY - 0.022, 0.022, 0.022)), with: .color(.white.opacity(0.9)))
                // upper lid line
                var lid = Path(); lid.move(to: p(cx - ew / 2 - 0.01, eyeY - eh / 2 + 0.005)); lid.addQuadCurve(to: p(cx + ew / 2 + 0.01, eyeY - eh / 2 + 0.005), control: p(cx, eyeY - eh / 2 - 0.02))
                g.stroke(lid, with: .color(ink), style: StrokeStyle(lineWidth: line * 1.1, lineCap: .round))
                if look.eyes == .sleepy {
                    g.fill(Path(r(cx - ew / 2 - 0.01, eyeY - eh / 2 - 0.01, ew + 0.02, eh * 0.45)), with: .color(look.skin))
                    var l2 = Path(); l2.move(to: p(cx - ew / 2, eyeY - eh * 0.05)); l2.addLine(to: p(cx + ew / 2, eyeY - eh * 0.05))
                    g.stroke(l2, with: .color(ink), style: StrokeStyle(lineWidth: line, lineCap: .round))
                }
                if look.eyes == .wideBags {
                    var bag = Path(); bag.move(to: p(cx - 0.05, eyeY + 0.065)); bag.addQuadCurve(to: p(cx + 0.05, eyeY + 0.065), control: p(cx, eyeY + 0.09))
                    g.stroke(bag, with: .color(Color(white: 0.3).opacity(0.7)), style: StrokeStyle(lineWidth: line, lineCap: .round))
                }
            }
            // brows
            let worried = mood == .worried || mood == .waiting
            var brow = Path()
            let by = eyeY - 0.085
            brow.move(to: p(cx - 0.05, by + (worried ? (i == 0 ? 0.02 : -0.01) : 0)))
            brow.addLine(to: p(cx + 0.05, by + (worried ? (i == 0 ? -0.01 : 0.02) : 0)))
            let thick = look.extras.contains { if case .eyebrowsThick = $0 { return true }; return false }
            g.stroke(brow, with: .color(look.hair == Color(white: 0.96) || look.hair == Color(white: 0.88) ? Color(white: 0.6) : ink.opacity(0.8)),
                     style: StrokeStyle(lineWidth: line * (thick ? 1.8 : 1), lineCap: .round))
        }

        // Nose + mouth
        var nose = Path(); nose.move(to: p(0.5, 0.6)); nose.addLine(to: p(0.49, 0.635))
        g.stroke(nose, with: .color(ink.opacity(0.35)), style: StrokeStyle(lineWidth: line * 0.8, lineCap: .round))
        var mouth = Path()
        switch mood {
        case .happy:
            mouth.move(to: p(0.43, 0.68)); mouth.addQuadCurve(to: p(0.57, 0.68), control: p(0.5, 0.75))
            g.fill(mouth, with: .color(Color(red: 0.55, green: 0.1, blue: 0.1)))
        case .worried:
            mouth.move(to: p(0.45, 0.71)); mouth.addQuadCurve(to: p(0.55, 0.71), control: p(0.5, 0.68))
            g.stroke(mouth, with: .color(ink), style: StrokeStyle(lineWidth: line, lineCap: .round))
        case .talking:
            // Syllable-ish rhythm: two sines beating against each other.
            let o = 0.01 + 0.045 * abs(sin(time * 10.5) * sin(time * 2.9 + 1))
            g.fill(Path(ellipseIn: r(0.455, 0.69 - o / 2, 0.09, o + 0.012)), with: .color(Color(red: 0.45, green: 0.1, blue: 0.1)))
        case .working:
            let o = 0.015 + 0.012 * abs(sin(time * 3))
            g.fill(Path(ellipseIn: r(0.47, 0.69 - o / 2, 0.06, o + 0.012)), with: .color(Color(red: 0.45, green: 0.1, blue: 0.1)))
        default:
            mouth.move(to: p(0.45, 0.69)); mouth.addQuadCurve(to: p(0.55, 0.69), control: p(0.5, 0.72))
            g.stroke(mouth, with: .color(ink), style: StrokeStyle(lineWidth: line, lineCap: .round))
        }

        // Face extras
        for e in look.extras {
            switch e {
            case .whiskers:
                for (sx, dir) in [(0.3, -1.0), (0.7, 1.0)] {
                    for k in 0..<3 {
                        var wsk = Path()
                        let y = 0.62 + CGFloat(k) * 0.025
                        wsk.move(to: p(CGFloat(sx), y)); wsk.addLine(to: p(CGFloat(sx) + CGFloat(dir) * 0.07, y + 0.005))
                        g.stroke(wsk, with: .color(ink.opacity(0.6)), style: StrokeStyle(lineWidth: line * 0.7, lineCap: .round))
                    }
                }
            case .mask:
                var m = Path()
                m.move(to: p(0.27, 0.6)); m.addLine(to: p(0.73, 0.6)); m.addQuadCurve(to: p(0.5, 0.8), control: p(0.72, 0.78)); m.addQuadCurve(to: p(0.27, 0.6), control: p(0.28, 0.78))
                g.fill(m, with: .color(Color(red: 0.12, green: 0.14, blue: 0.24)))
            case .scarUnderEye:
                var s = Path(); s.move(to: p(0.35, 0.6)); s.addLine(to: p(0.42, 0.6))
                g.stroke(s, with: .color(Color(red: 0.6, green: 0.2, blue: 0.2)), style: StrokeStyle(lineWidth: line * 0.8, lineCap: .round))
                for x in [0.37, 0.4] { var st = Path(); st.move(to: p(x, 0.585)); st.addLine(to: p(x, 0.615)); g.stroke(st, with: .color(Color(red: 0.6, green: 0.2, blue: 0.2)), lineWidth: line * 0.6) }
            case .foreheadScar:
                g.fill(Path(ellipseIn: r(0.33, 0.37, 0.08, 0.06)), with: .color(Color(red: 0.75, green: 0.25, blue: 0.2).opacity(0.85)))
            case .hanafuda:
                for x in [0.2, 0.74] {
                    g.fill(Path(r(x, 0.6, 0.06, 0.1)), with: .color(.white))
                    g.fill(Path(ellipseIn: r(x + 0.012, 0.63, 0.036, 0.036)), with: .color(.red))
                }
            case .goldEarrings:
                for k in 0..<3 { g.stroke(Path(ellipseIn: r(0.21, 0.54 + CGFloat(k) * 0.045, 0.04, 0.04)), with: .color(.yellow), lineWidth: line * 0.8) }
            case .longNose:
                var n = Path(); n.move(to: p(0.5, 0.58)); n.addLine(to: p(0.72, 0.62)); n.addLine(to: p(0.5, 0.645))
                g.fill(n, with: .color(look.skin)); g.stroke(n, with: .color(ink.opacity(0.5)), lineWidth: line * 0.7)
            default: break
            }
        }

        // Front hair
        drawHair(&g, w: w, h: h, p: p, r: r)

        // Headwear
        for e in look.extras {
            switch e {
            case .headband:
                g.fill(Path(r(0.24, 0.33, 0.52, 0.07)), with: .color(Color(red: 0.15, green: 0.2, blue: 0.45)))
                g.fill(Path(roundedRect: r(0.4, 0.325, 0.2, 0.08), cornerRadius: w * 0.012), with: .color(Color(white: 0.78)))
                var leaf = Path(); leaf.addEllipse(in: r(0.475, 0.345, 0.05, 0.04))
                g.stroke(leaf, with: .color(Color(white: 0.4)), lineWidth: line * 0.7)
            case .kakashiBand:
                var b = Path()
                b.move(to: p(0.22, 0.4)); b.addLine(to: p(0.78, 0.34)); b.addLine(to: p(0.78, 0.4)); b.addLine(to: p(0.46, 0.46))
                b.addLine(to: p(0.46, 0.6)); b.addLine(to: p(0.3, 0.6)); b.addLine(to: p(0.22, 0.47)); b.closeSubpath()
                g.fill(b, with: .color(Color(red: 0.12, green: 0.14, blue: 0.24)))
                g.fill(Path(roundedRect: r(0.5, 0.335, 0.18, 0.065), cornerRadius: w * 0.01), with: .color(Color(white: 0.78)))
            case .strawHat:
                g.fill(Path(ellipseIn: r(0.02, 0.24, 0.96, 0.16)), with: .color(Color(red: 0.95, green: 0.8, blue: 0.4)))
                g.fill(Path(roundedRect: r(0.27, 0.06, 0.46, 0.26), cornerRadius: w * 0.14), with: .color(Color(red: 0.97, green: 0.84, blue: 0.45)))
                g.fill(Path(r(0.27, 0.22, 0.46, 0.06)), with: .color(Color(red: 0.85, green: 0.12, blue: 0.12)))
            case .sunglassesUp:
                for x in [0.33, 0.52] { g.fill(Path(roundedRect: r(x, 0.3, 0.15, 0.07), cornerRadius: w * 0.02), with: .color(Color(white: 0.1))) }
                var br = Path(); br.move(to: p(0.48, 0.33)); br.addLine(to: p(0.52, 0.33)); g.stroke(br, with: .color(Color(white: 0.1)), lineWidth: line)
            default: break
            }
        }

        if mood == .dozing, w >= 28 {
            g.draw(Text("z").font(.system(size: w * 0.2, weight: .heavy)).foregroundColor(.white), at: p(0.82, 0.2))
        }
    }

    private func drawHair(_ g: inout GraphicsContext, w: CGFloat, h: CGFloat, p: (CGFloat, CGFloat) -> CGPoint, r: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect) {
        var hair = Path()
        switch look.hairStyle {
        case .spiky, .lightning:
            hair.move(to: p(0.2, 0.5))
            let tips: [(CGFloat, CGFloat)] = [(0.14, 0.3), (0.25, 0.25), (0.2, 0.1), (0.36, 0.17), (0.38, 0.02), (0.5, 0.13), (0.6, 0.0), (0.65, 0.16),
                                              (0.82, 0.08), (0.77, 0.24), (0.9, 0.28), (0.8, 0.5)]
            for t in tips { hair.addLine(to: p(t.0, t.1)) }
            hair.addLine(to: p(0.72, 0.38)); hair.addLine(to: p(0.66, 0.46)); hair.addLine(to: p(0.6, 0.36)); hair.addLine(to: p(0.52, 0.45))
            hair.addLine(to: p(0.46, 0.36)); hair.addLine(to: p(0.38, 0.45)); hair.addLine(to: p(0.33, 0.36)); hair.addLine(to: p(0.26, 0.46))
            hair.closeSubpath()
        case .pineapple:
            hair.move(to: p(0.25, 0.46)); hair.addQuadCurve(to: p(0.75, 0.46), control: p(0.5, 0.12))
            hair.addLine(to: p(0.72, 0.36)); hair.addLine(to: p(0.28, 0.36)); hair.closeSubpath()
            var top = Path()
            top.move(to: p(0.42, 0.24))
            for t: (CGFloat, CGFloat) in [(0.3, 0.06), (0.45, 0.14), (0.5, 0.0), (0.56, 0.14), (0.72, 0.05), (0.6, 0.24)] { top.addLine(to: p(t.0, t.1)) }
            top.closeSubpath()
            g.fill(top, with: .color(look.hair))
        case .silverTilt:
            hair.move(to: p(0.22, 0.5))
            for t: (CGFloat, CGFloat) in [(0.2, 0.3), (0.34, 0.2), (0.4, 0.02), (0.55, 0.14), (0.72, 0.0), (0.72, 0.16), (0.92, 0.1), (0.8, 0.28), (0.88, 0.38), (0.76, 0.42)] {
                hair.addLine(to: p(t.0, t.1))
            }
            hair.addLine(to: p(0.5, 0.36)); hair.addLine(to: p(0.3, 0.4)); hair.closeSubpath()
        case .messy:
            hair.move(to: p(0.22, 0.55))
            for t: (CGFloat, CGFloat) in [(0.17, 0.35), (0.24, 0.2), (0.35, 0.12), (0.5, 0.08), (0.66, 0.12), (0.78, 0.22), (0.84, 0.36), (0.78, 0.55),
                                          (0.72, 0.4), (0.64, 0.46), (0.58, 0.36), (0.5, 0.45), (0.44, 0.36), (0.36, 0.46), (0.3, 0.38)] {
                hair.addLine(to: p(t.0, t.1))
            }
            hair.closeSubpath()
        case .long:
            hair.move(to: p(0.24, 0.6)); hair.addQuadCurve(to: p(0.76, 0.6), control: p(0.5, 0.0))
            hair.addLine(to: p(0.7, 0.4)); hair.addQuadCurve(to: p(0.36, 0.44), control: p(0.52, 0.28)); hair.closeSubpath()
        case .longBangs:
            hair.move(to: p(0.23, 0.6)); hair.addQuadCurve(to: p(0.77, 0.6), control: p(0.5, 0.02))
            hair.addLine(to: p(0.74, 0.43)); hair.addLine(to: p(0.26, 0.43)); hair.closeSubpath()
        case .curly:
            for (x, y, s) in [(0.22, 0.4, 0.16), (0.3, 0.24, 0.18), (0.44, 0.16, 0.18), (0.58, 0.16, 0.18), (0.7, 0.24, 0.18), (0.76, 0.4, 0.16), (0.36, 0.34, 0.14), (0.52, 0.3, 0.14), (0.64, 0.34, 0.14)] as [(CGFloat, CGFloat, CGFloat)] {
                hair.addEllipse(in: r(x - s / 2, y - s / 2, s, s))
            }
        case .pompadour:
            hair.move(to: p(0.25, 0.45)); hair.addQuadCurve(to: p(0.3, 0.2), control: p(0.2, 0.28))
            hair.addQuadCurve(to: p(0.92, 0.12), control: p(0.6, 0.0))
            hair.addQuadCurve(to: p(0.74, 0.34), control: p(0.9, 0.3))
            hair.addLine(to: p(0.75, 0.45)); hair.addQuadCurve(to: p(0.25, 0.45), control: p(0.5, 0.32)); hair.closeSubpath()
        case .short:
            hair.move(to: p(0.24, 0.5)); hair.addQuadCurve(to: p(0.76, 0.5), control: p(0.5, 0.05))
            for t: (CGFloat, CGFloat) in [(0.7, 0.38), (0.62, 0.44), (0.56, 0.36), (0.48, 0.43), (0.42, 0.35), (0.34, 0.42), (0.3, 0.36)] { hair.addLine(to: p(t.0, t.1)) }
            hair.closeSubpath()
        case .ponytail:
            hair.move(to: p(0.24, 0.52)); hair.addQuadCurve(to: p(0.76, 0.52), control: p(0.5, 0.05))
            for t: (CGFloat, CGFloat) in [(0.66, 0.4), (0.58, 0.45), (0.52, 0.35), (0.44, 0.44), (0.36, 0.37), (0.3, 0.45)] { hair.addLine(to: p(t.0, t.1)) }
            hair.closeSubpath()
        }
        if let h2 = look.hair2 {
            g.fill(hair, with: .linearGradient(Gradient(colors: [look.hair, h2]), startPoint: p(0.5, 0.0), endPoint: p(0.5, 0.5)))
        } else {
            g.fill(hair, with: .color(look.hair))
        }
        g.stroke(hair, with: .color(.black.opacity(0.25)), lineWidth: max(0.8, w * 0.012))
    }
}
