import AppKit
import SwiftUI

/// Blue-gradient cloud palette for each Kumoro phase (matches the static app icon and preview).
private struct KumoroOrbPalette {
    var c1: SIMD3<Double>
    var c2: SIMD3<Double>
    var c3: SIMD3<Double>
    var core: SIMD3<Double>
    var hl: SIMD3<Double>
    var halo: SIMD3<Double>

    private static func c(_ v: SIMD3<Double>, _ a: Double = 1) -> Color {
        Color(red: v.x / 255, green: v.y / 255, blue: v.z / 255, opacity: a)
    }

    var c1Color: Color { Self.c(c1) }
    var c2Color: Color { Self.c(c2) }
    var c3Color: Color { Self.c(c3) }
    var coreColor: Color { Self.c(core, 0.96) }
    var hlColor: Color { Self.c(hl, 0.88) }
    var haloColor: Color { Self.c(halo) }

    func c2Color(opacity: Double) -> Color { Self.c(c2, opacity) }
    func haloColor(opacity: Double) -> Color { Self.c(halo, opacity) }

    static func lerp(from a: KumoroOrbPalette, to b: KumoroOrbPalette, t: Double) -> KumoroOrbPalette {
        func mix(_ x: SIMD3<Double>, _ y: SIMD3<Double>) -> SIMD3<Double> { x + (y - x) * t }
        return KumoroOrbPalette(
            c1: mix(a.c1, b.c1),
            c2: mix(a.c2, b.c2),
            c3: mix(a.c3, b.c3),
            core: mix(a.core, b.core),
            hl: mix(a.hl, b.hl),
            halo: mix(a.halo, b.halo)
        )
    }

    /// Active-speech blue shift blended smoothly inside the cloud as voice air/energy rises.
    static let listeningActive = KumoroOrbPalette(
        c1: .init(182, 252, 255), c2: .init(28, 168, 255), c3: .init(20, 56, 238),
        core: .init(4, 38, 212), hl: .init(204, 248, 255), halo: .init(96, 228, 255)
    )

    static func forPhase(_ phase: KumoroPhase) -> KumoroOrbPalette {
        switch phase {
        case .ready, .listening:
            // Keep Kumoro's signature sky blue cloud unchanged; listening shifts internally with voice.
            KumoroOrbPalette(
                c1: .init(92, 245, 252), c2: .init(15, 135, 255), c3: .init(41, 82, 222),
                core: .init(8, 71, 227), hl: .init(70, 226, 255), halo: .init(56, 210, 255)
            )
        case .thinking:
            // Midnight blue
            KumoroOrbPalette(
                c1: .init(132, 178, 255), c2: .init(52, 94, 242), c3: .init(28, 42, 176),
                core: .init(22, 34, 152), hl: .init(156, 198, 255), halo: .init(84, 128, 255)
            )
        case .working:
            // Cobalt blue
            KumoroOrbPalette(
                c1: .init(96, 220, 255), c2: .init(0, 102, 255), c3: .init(0, 48, 198),
                core: .init(4, 52, 206), hl: .init(138, 230, 255), halo: .init(34, 148, 255)
            )
        case .pointing:
            // Cerulean blue
            KumoroOrbPalette(
                c1: .init(156, 245, 255), c2: .init(48, 178, 245), c3: .init(26, 118, 212),
                core: .init(16, 102, 202), hl: .init(184, 248, 255), halo: .init(88, 210, 255)
            )
        case .awaitingApproval:
            // Warm amber: the one state where Kumoro is blocked on you reads differently at a glance.
            KumoroOrbPalette(
                c1: .init(255, 226, 140), c2: .init(255, 170, 40), c3: .init(232, 112, 20),
                core: .init(214, 96, 12), hl: .init(255, 238, 180), halo: .init(255, 186, 72)
            )
        case .paused, .off:
            // Slate blue
            KumoroOrbPalette(
                c1: .init(156, 180, 212), c2: .init(86, 114, 156), c3: .init(54, 74, 114),
                core: .init(46, 64, 102), hl: .init(182, 204, 232), halo: .init(112, 140, 180)
            )
        }
    }
}

/// Soft overlapping cloud layers with Kumoro's dark rounded pointer facing ↙.
/// The arrow keeps one consistent character silhouette and acts out each phase reactively.
/// The active microphone supplies the envelope independently of the task phase.
struct KumoroOrb: View {
    var phase: KumoroPhase
    var level: CGFloat = 0
    var size: CGFloat = 46
    var connecting = false
    var arrowAway = false
    var meter: KumoroOrbMeter?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var originDate = Date.timeIntervalSinceReferenceDate
    @State private var phaseChangedAt: TimeInterval = 0
    @State private var fromPalette = KumoroOrbPalette.forPhase(.ready)
    @State private var phaseOffset: Double = 0

    private func rate(_ phase: KumoroPhase) -> Double {
        switch phase {
        case .thinking: 1.85
        case .working: 1.65
        case .listening: 1.0
        case .pointing, .awaitingApproval: 0.95
        case .paused, .off: 0.14
        default: 0.55
        }
    }

    var body: some View {
        let isStill = reduced || phase == .off || phase == .paused
        let input = meter?.strength ?? min(1, max(0, Double(level)))
        let signal = connecting || phase == .off || phase == .paused || meter?.stage == .transcribing ? 0 : input
        let voice = reduced ? 0 : signal
        TimelineView(.animation(minimumInterval: phase == .ready ? 1 / 24 : 1 / 36, paused: isStill)) { ctx in
            let now = ctx.date.timeIntervalSinceReferenceDate
            let wallT = isStill ? 0 : max(0, now - originDate)
            let t = isStill ? 0.65 : 0.65 + phaseOffset + wallT * rate(phase)
            let elapsed = max(0, now - phaseChangedAt)
            let blend = isStill ? 1.0 : min(1.0, elapsed / 0.17)
            let easedBlend = 1.0 - pow(1.0 - blend, 3)
            let targetPalette = KumoroOrbPalette.forPhase(phase)
            let basePalette = isStill ? targetPalette : KumoroOrbPalette.lerp(from: fromPalette, to: targetPalette, t: easedBlend)
            let poke = isStill ? 0.0 : max(0.0, 0.4 * (1.0 - elapsed / 0.18))
            let palette = phase == .awaitingApproval ? basePalette
                : KumoroOrbPalette.lerp(from: basePalette, to: .listeningActive, t: signal)
            let breathe = reduced
                ? 1.0
                : (phase == .paused || phase == .off
                    ? 0.94
                    : 1.0 + sin(t * 2) * 0.025 + voice * 0.19) + sin(poke * .pi) * 0.045

            ZStack {
                // Cloud orb layer (blurred softly as one group — exact Kumoro cloud retained)
                ZStack {
                    Circle()
                        .fill(RadialGradient(
                            colors: [palette.haloColor(opacity: phase == .paused || phase == .off ? 0.22 : 0.36 + voice * 0.24),
                                     palette.c2Color(opacity: phase == .paused || phase == .off ? 0.08 : 0.15 + voice * 0.14),
                                     .clear],
                            center: .center, startRadius: size * 0.1, endRadius: size * (0.62 + voice * 0.12)
                        ))
                        .frame(width: size * 1.24, height: size * 1.24)
                    ForEach(0..<4, id: \.self) { i in
                        let idx = Double(i)
                        let gust = sin(wallT * 5.6 + idx * 1.57) * voice
                        let angle = idx * .pi / 2 + t * 0.5 + sin(wallT * 3.4 + idx * 1.4) * voice * 0.26
                        let lobeShift = (phase != .awaitingApproval && !reduced)
                            ? min(1.0, voice * (0.65 + 0.55 * (0.5 + 0.5 * sin(wallT * 3.8 + idx * 1.57))))
                            : 0.0
                        let lobePalette = lobeShift > 0
                            ? KumoroOrbPalette.lerp(from: basePalette, to: .listeningActive, t: lobeShift)
                            : palette
                        let pushX = 0.15 + voice * 0.065
                        let pushY = 0.13 + voice * 0.065
                        Capsule()
                            .fill(LinearGradient(
                                colors: [lobePalette.c1Color, lobePalette.c2Color, lobePalette.c3Color],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ))
                            .frame(
                                width: size * (0.68 + gust * 0.055),
                                height: size * (0.85 + sin(angle + t) * 0.10 + abs(gust) * 0.12)
                            )
                            .rotationEffect(.radians(angle + 0.4 * sin(t)))
                            .offset(
                                x: cos(angle) * size * pushX + sin(wallT * 4.6 + idx * 2.1) * size * 0.04 * voice,
                                y: sin(angle) * size * pushY + cos(wallT * 4.1 + idx * 1.7) * size * 0.04 * voice
                            )
                            .opacity(0.56 + voice * 0.10)
                    }
                    Circle()
                        .fill(RadialGradient(
                            colors: [palette.coreColor, palette.c2Color(opacity: 0.62 + voice * 0.14), .clear],
                            center: .center, startRadius: 0, endRadius: size * (0.46 + voice * 0.12)
                        ))
                        .offset(
                            x: size * 0.11 * sin(t) + size * 0.065 * sin(wallT * 4.2) * voice,
                            y: size * 0.13 + size * 0.055 * cos(wallT * 3.5) * voice
                        )
                    Ellipse()
                        .fill(palette.hlColor)
                        .frame(width: size * (0.56 + voice * 0.10), height: size * (0.43 + voice * 0.06))
                        .offset(
                            x: size * 0.17 * cos(t) + size * 0.06 * cos(wallT * 3.2) * voice,
                            y: -size * (0.19 + voice * 0.045)
                        )
                        .blur(radius: size * (0.085 - voice * 0.012))
                    Ellipse()
                        .fill(.white.opacity(0.72 + voice * 0.18))
                        .frame(width: size * (0.38 + voice * 0.06), height: size * 0.16)
                        .rotationEffect(.degrees(-32))
                        .offset(x: -size * 0.19, y: -size * 0.26)
                        .blur(radius: size * 0.055)
                }
                .frame(width: size, height: size)
                .compositingGroup()
                .blur(radius: size * 0.022)
                .brightness(signal * 0.14)
                .scaleEffect(breathe)

                // Sharp reactive arrow character overlay (never blurred with the cloud)
                Canvas { gc, canvasSize in
                    drawCharacterArrow(
                        in: &gc,
                        canvasSize: canvasSize,
                        size: size,
                        wallT: wallT,
                        phase: phase,
                        voice: voice,
                        poke: poke,
                        animated: !reduced
                    )
                }
                .frame(width: size * 1.44, height: size * 1.44)
                .allowsHitTesting(false)
            }
        }
        .frame(width: size * 1.25, height: size * 1.25)
        .saturation(connecting ? 0 : 1)
        .animation(reduced ? nil : .easeOut(duration: connecting ? 0.08 : 0.24), value: connecting)
        .onChange(of: phase) { old, new in
            let now = Date.timeIntervalSinceReferenceDate
            // Carry the current position and blended colour through rapid retargets.
            phaseOffset += max(0, now - originDate) * (rate(old) - rate(new))
            let fraction = min(1, max(0, now - phaseChangedAt) / 0.17)
            fromPalette = KumoroOrbPalette.lerp(from: fromPalette, to: .forPhase(old),
                t: reduced || old == .paused || old == .off ? 1 : 1 - pow(1 - fraction, 3))
            phaseChangedAt = now
        }
        .accessibilityLabel(connecting ? "Kumoro, Connecting" : "Kumoro, \(phase.pill)")
    }

    private func positiveMod(_ x: Double) -> Double {
        let r = x.truncatingRemainder(dividingBy: 1)
        return r < 0 ? r + 1 : r
    }

    private func drawCharacterArrow(
        in gc: inout GraphicsContext,
        canvasSize: CGSize,
        size: CGFloat,
        wallT: Double,
        phase: KumoroPhase,
        voice: Double,
        poke: Double,
        animated: Bool
    ) {
        let cx = canvasSize.width / 2
        let cy = canvasSize.height / 2
        // The cloud's body sits a little low (its deep core is drawn below centre): centre the pointer on it.
        gc.translateBy(x: cx, y: cy + size * 0.045)
        gc.rotate(by: .degrees(135)) // ↙ diagonally downward-left

        let s = size * 0.265
        // Out working, the arrow leaves its shadow behind, marking where it comes back to.
        if arrowAway {
            gc.addFilter(.blur(radius: size * 0.028))
            gc.fill(Path(KumoroPointer.path(scale: s)), with: .color(Color(red: 2 / 255, green: 10 / 255, blue: 52 / 255, opacity: 0.3)))
            return
        }
        var ox: CGFloat = 0
        var oy: CGFloat = 0
        var rot: Double = 0
        var sx: CGFloat = 1
        var sy: CGFloat = 1
        var alpha: Double = 1

        if animated {
            switch phase {
            case .ready:
                ox = CGFloat(sin(wallT * 1.9)) * size * 0.028
                oy = CGFloat(cos(wallT * 1.4)) * size * 0.012
                rot = sin(wallT * 1.2) * 0.055
            case .listening:
                ox = -size * 0.042 - CGFloat(voice) * size * 0.022
                oy = CGFloat(sin(wallT * 2.6)) * size * 0.01
                rot = -0.14 - voice * 0.06
                let puff = CGFloat(1.0 + voice * 0.085)
                sx = puff
                sy = puff
            case .thinking:
                ox = CGFloat(sin(wallT * 2.4)) * size * 0.032
                oy = CGFloat(sin(wallT * 4.8)) * size * 0.026
                rot = sin(wallT * 2.1) * 0.22 - 0.10
                let stretch = CGFloat(1.0 + sin(wallT * 2.8) * 0.035)
                sx = stretch
                sy = 1.0 / sqrt(stretch)
            case .working:
                let zip = sin(wallT * 6.8)
                ox = size * 0.055 + CGFloat(zip) * size * 0.045
                oy = CGFloat(cos(wallT * 5.4)) * size * 0.016
                rot = sin(wallT * 5.4) * 0.06
                sx = CGFloat(1.08 + zip * 0.055)
                sy = CGFloat(0.94 - zip * 0.03)
            case .pointing:
                let cycle = positiveMod(wallT * 0.85)
                var nudge = 0.0
                if cycle < 0.20 {
                    nudge = sin((cycle / 0.20) * .pi)
                } else if cycle > 0.26 && cycle < 0.46 {
                    nudge = sin(((cycle - 0.26) / 0.20) * .pi) * 0.9
                }
                ox = CGFloat(nudge) * size * 0.105
                sx = CGFloat(1.0 + nudge * 0.055)
                sy = CGFloat(1.0 - nudge * 0.035)
                rot = sin(wallT * 1.6) * 0.04
            case .awaitingApproval:
                let bob = sin(wallT * 2.4)
                ox = CGFloat(max(0, bob)) * size * 0.05
                oy = CGFloat(sin(wallT * 1.2)) * size * 0.01
                rot = sin(wallT * 2.4) * 0.08 - 0.04
                let scale = CGFloat(1.0 + max(0, bob) * 0.04)
                sx = scale
                sy = scale
            case .paused, .off:
                ox = -size * 0.02
                rot = 0.20
                sx = 0.92
                sy = 0.92
                alpha = 0.80
            }

            if poke > 0 {
                let hop = sin(poke * .pi)
                ox += CGFloat(hop) * size * 0.08
                rot += sin(poke * .pi * 3) * 0.22 * poke
                sx *= CGFloat(1.0 + hop * 0.14)
                sy *= CGFloat(1.0 - hop * 0.08)
            }
        } else if phase == .paused || phase == .off {
            ox = -size * 0.02
            rot = 0.20
            sx = 0.92
            sy = 0.92
            alpha = 0.80
        }

        // Reactive state signifiers around the same arrow
        if animated && phase == .listening {
            for i in 0..<2 {
                let p = positiveMod(wallT * 1.15 + Double(i) * 0.5)
                let r = s * CGFloat(0.95 + p * 0.85)
                var arc = Path()
                arc.addArc(
                    center: CGPoint(x: -s * 0.15, y: 0),
                    radius: r,
                    startAngle: .radians(.pi * 0.72),
                    endAngle: .radians(.pi * 1.28),
                    clockwise: false
                )
                gc.stroke(
                    arc,
                    with: .color(.white.opacity((1 - p) * (0.35 + voice * 0.4))),
                    style: StrokeStyle(lineWidth: max(1.1, size * 0.022), lineCap: .round)
                )
            }
        } else if animated && phase == .pointing {
            let cycle = positiveMod(wallT * 0.85)
            let ringP = cycle > 0.14 ? min(1.0, (cycle - 0.14) / 0.55) : 0.0
            if ringP > 0 && ringP < 1 {
                let r = s * CGFloat(0.12 + ringP * 0.48)
                let rect = CGRect(x: s * 1.14 - r, y: -r, width: r * 2, height: r * 2)
                gc.stroke(
                    Path(ellipseIn: rect),
                    with: .color(.white.opacity((1 - ringP) * 0.82)),
                    style: StrokeStyle(lineWidth: max(1.2, size * 0.024))
                )
            }
        } else if animated && phase == .awaitingApproval {
            let p = positiveMod(wallT * 0.75)
            let r = s * CGFloat(0.18 + p * 0.45)
            let rect = CGRect(x: s * 1.10 - r, y: -r, width: r * 2, height: r * 2)
            gc.stroke(
                Path(ellipseIn: rect),
                with: .color(.white.opacity((1 - p) * 0.72)),
                style: StrokeStyle(lineWidth: max(1.1, size * 0.022))
            )
        } else if animated && phase == .thinking {
            for i in 0..<3 {
                let phaseOff = Double(i) * 0.75
                let bob = CGFloat(sin(wallT * 4.5 - phaseOff)) * s * 0.12
                let a = 0.52 + 0.44 * (sin(wallT * 4.5 - phaseOff) * 0.5 + 0.5)
                let r = max(1.0, s * CGFloat(0.115 - Double(i) * 0.015))
                let dx = -s * CGFloat(0.95 + Double(i) * 0.30)
                let dy = bob - s * 0.18 + s * CGFloat(Double(i) * 0.08)
                gc.fill(Path(ellipseIn: CGRect(x: dx - r, y: dy - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(a)))
            }
        } else if animated && phase == .working {
            let streaks: [(CGFloat, CGFloat, Double, Double)] = [
                (-s * 0.44, 0.55, 3.1, 0.0),
                (s * 0.02, 0.72, 3.7, 0.35),
                (s * 0.44, 0.50, 2.9, 0.7),
            ]
            for (ly, len, sp, off) in streaks {
                let p = positiveMod(wallT * sp + off)
                let x1 = -s * CGFloat(0.55 + p * 0.95)
                var line = Path()
                line.move(to: CGPoint(x: x1, y: ly))
                line.addLine(to: CGPoint(x: x1 - s * len, y: ly))
                gc.stroke(
                    line,
                    with: .color(.white.opacity((1 - p) * 0.85)),
                    style: StrokeStyle(lineWidth: max(1.0, size * 0.028), lineCap: .round)
                )
            }
        }

        // Apply body-language pose to the arrow itself
        gc.translateBy(x: ox, y: oy)
        gc.rotate(by: .radians(rot))
        gc.scaleBy(x: sx, y: sy)
        gc.opacity = alpha

        var shadowed = gc
        shadowed.addFilter(.shadow(color: Color(red: 4 / 255, green: 20 / 255, blue: 68 / 255, opacity: 0.36), radius: size * 0.06, x: 0, y: size * 0.015))
        // Composite the arrow in one layer so the drop shadow falls only under the silhouette, not inside strokes/wings
        shadowed.drawLayer { arrowLayer in
            KumoroPointer.draw(in: &arrowLayer, scale: s)
        }
    }
}

/// The small label under the orb: its state and Stop.
struct KumoroPill: View {
    @Bindable var session: KumoroSession
    @Environment(\.colorSchemeContrast) private var colorContrast
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var status: String {
        if session.pausedForUser { return "Your turn" }
        if session.phase == .awaitingApproval { return session.phase.pill }
        if session.connectingVoice { return "Connecting…" }
        if session.isSpeaking { return "Speaking" }
        if session.phase == .listening, let meter = session.orbMeter { return meter.stage.rawValue }
        if session.phase == .working, !session.doing.isEmpty { return session.doing }
        return session.phase.pill
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(status)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(session.phase == .awaitingApproval ? Color.orange : .primary)
                .lineLimit(1).truncationMode(.tail).contentTransition(.opacity)
                .frame(maxWidth: 210).fixedSize(horizontal: status.count < 32, vertical: true)
            if session.phase == .paused {
                Button { Task { await session.resume() } } label: {
                    Image(systemName: "play.circle.fill").font(.system(size: 16))
                }.help("Resume").accessibilityLabel("Resume session")
            }
            KumoroStopButton(session: session)
        }
        .buttonStyle(.plain)
        .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(colorContrast == .increased ? Color.primary.opacity(0.65) : .white.opacity(0.25), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.16), radius: 7, y: 2)
        .animation(reduced ? nil : .spring(duration: 0.26, bounce: 0.18), value: status)   // grows and shrinks with its words
    }
}

/// Always there: silences a reply, stops the task, or (with nothing running) ends the session.
struct KumoroStopButton: View {
    @Bindable var session: KumoroSession

    private var action: String {
        if session.isSpeaking { return "Silence reply" }
        return session.goal != nil || session.approval != nil ? "Stop task" : "End session"
    }

    var body: some View {
        Button {
            if session.isSpeaking { session.interruptSpeech() }
            else if session.goal != nil || session.approval != nil { session.stopTask() }
            else { Task { await session.end(reason: nil) } }
        } label: {
            Circle().fill(Color.primary).frame(width: 16, height: 16)
                .overlay(RoundedRectangle(cornerRadius: 1.4).fill(Color(nsColor: .windowBackgroundColor)).frame(width: 6.5, height: 6.5))
                .padding(4).contentShape(Rectangle()).padding(-4)
        }
        .buttonStyle(.plain)
        .help(action).accessibilityLabel(action)
    }
}

/// Lets the app open the orb's typing box (the shortcut or Dock icon while a session runs).
@MainActor @Observable final class KumoroControlState {
    static let shared = KumoroControlState()
    var openTyping = 0
    /// Puts the open bar away again, unless something is being typed.
    var closeTyping = 0
}

/// The one floating control: an orb with its state in a small label below. Click the orb and it stretches into a
/// text bar. A card appears only when something needs you, or for a reply that can't be a bubble.
struct KumoroControlView: View {
    @Bindable var session: KumoroSession
    var onSize: (CGSize) -> Void = { _ in }
    var onCloudCenter: (CGPoint) -> Void = { _ in }
    @State private var typing = ""
    @State private var showField: Bool
    @State private var correctionToken: UInt64?
    @State private var labelAway = false
    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorContrast

    /// `typing`: starts with the box open (previews).
    init(session: KumoroSession, typing: Bool = false, onSize: @escaping (CGSize) -> Void = { _ in },
         onCloudCenter: @escaping (CGPoint) -> Void = { _ in }) {
        self.session = session
        self.onSize = onSize
        self.onCloudCenter = onCloudCenter
        _showField = State(initialValue: typing)
    }

    /// Nothing running and the mic off: "Ready" says nothing, so the label fades and only the orb stays. Hover brings
    /// it back. With the mic on it always shows.
    private var idle: Bool { session.phase == .ready && session.goal == nil && !session.connectingVoice && !session.isSpeaking }

    private var hasText: Bool { !typing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            // One layout that changes direction, so the orb itself slides into the bar.
            let shape = showField ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: -3))
            shape {
                Button { showField ? closeField() : openField() } label: {
                    KumoroOrb(phase: session.connectingVoice ? .ready : session.phase, size: showField ? 30 : Self.orbSize,
                               connecting: session.connectingVoice, arrowAway: KumoroCursorFeedback.shared.away,
                               meter: session.orbMeter)
                        .onGeometryChange(for: CGPoint.self) { proxy in
                            let frame = proxy.frame(in: .global)
                            return CGPoint(x: frame.midX, y: frame.midY)
                        } action: { onCloudCenter($0) }
                        .frame(height: showField ? 38 : 51).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showField ? "Close" : "Click to type")
                .accessibilityLabel(showField ? "Close the text bar" : "Type to Kumoro")
                if showField { composer.transition(.opacity) } else { KumoroPill(session: session).opacity(labelAway && !hovering ? 0 : 1).transition(.opacity) }
            }
            .padding(.leading, showField ? 8 : 0).padding(.trailing, showField ? 10 : 0).padding(.vertical, showField ? 4 : 0)
            .frame(width: showField ? 440 : nil)
            .background {
                if showField {
                    RoundedRectangle(cornerRadius: 23, style: .continuous).fill(.regularMaterial)
                        .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorContrast == .increased ? 0.65 : 0.13), lineWidth: 1))
                        .shadow(color: .black.opacity(0.16), radius: 7, y: 2)
                        .transition(.opacity)
                }
            }
            .onHover { hovering = $0 }
            .contextMenu { menuItems }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: labelAway && !hovering)
            .task(id: idle) {
                labelAway = false
                guard idle else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                labelAway = true
            }
            if !session.caption.isEmpty {
                KumoroSubtitle(text: session.caption, tag: session.captionTag, background: bg, foreground: fg)
                    .id(session.caption)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 3)), removal: .opacity))
            }
            if session.waitingForLearner || session.lessonLive != nil {
                teachingControls
                if let live = session.lessonLive, session.ink.paper == nil { KumoroSpaceHint(held: session.spaceHeld, paused: live.paused) }
            }
            if hasCard { card.frame(width: 440).transition(.opacity.combined(with: .offset(y: -4))) }
            if !session.starters.isEmpty, session.goal == nil, session.conversation.isEmpty, !showField, session.phase != .paused {
                VStack(spacing: 7) {
                    Text("Try saying").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 4).background(.regularMaterial, in: Capsule())
                    ForEach(session.starters, id: \.self) { ask in
                        Button { session.submit(ask) } label: {
                            Text("“\(ask)”").font(.system(size: 14, weight: .medium)).padding(.horizontal, 15).padding(.vertical, 9)
                                .background(.regularMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12))).contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .transition(.opacity.combined(with: .offset(y: -6)))
            }
            if showsBubbles {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.bubbles) { bubble in
                        KumoroReplyBubble(bubble: bubble, session: session)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                    }
                    if session.offersClaude { Button("Use Claude") { session.switchToClaude() }.buttonStyle(.borderedProminent) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.bubbleWidth / 2 + 10)   // hung from the orb
            }
        }
        .frame(width: showsBubbles ? Self.bubbleWidth : hasCard || !session.caption.isEmpty || session.waitingForLearner || session.lessonLive != nil ? 440 : showField ? 456 : 280)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: session.caption)
        .fixedSize(horizontal: false, vertical: true)
        // Reports every size change straight to the panel (a root-level preference wasn't delivered once the
        // hosting view stopped sizing the window itself, so the panel stayed 156×90 and clipped the card).
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
        .onChange(of: session.isComposerOwned) { _, owned in
            if !owned { correctionToken = nil }
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .paused || phase == .off { typing = ""; focused = false; showField = false }
        }
        .onChange(of: KumoroControlState.shared.openTyping) { _, _ in if !showField { openField() } }
        .onChange(of: KumoroControlState.shared.closeTyping) { _, _ in if !hasText { closeField() } }
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: showField)
        .animation(reduceMotion ? nil : .spring(duration: 0.21, bounce: 0), value: hasCard)
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.1), value: session.bubbles)
        .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.1), value: session.starters)
        .animation(reduceMotion ? nil : .spring(duration: 0.21, bounce: 0), value: session.approval)
    }

    /// The same choices on a right-click of the orb and behind "…" in the open bar.
    @ViewBuilder private var menuItems: some View {
        Button(session.connectingVoice ? "Cancel connection" : session.voiceOn ? "Mute microphone" : "Use voice (beta)") { session.toggleMicrophone() }
        Button(session.speakReplies ? "Stop speaking replies" : "Speak replies") { session.speakReplies.toggle() }
        Button(session.phase == .paused ? "Resume" : "Pause") {
            if session.phase == .paused { Task { await session.resume() } } else { session.pause() }
        }
        Button("Activity") { KumoroApp.shared.showWindow(.activity) }
        Button("Settings") { KumoroApp.shared.showWindow(.settings) }
        Divider()
        Button("End session") { Task { await session.end(reason: nil) } }
    }

    private var teachingControls: some View {
        let lesson = session.lessonLive
        let paused = lesson?.paused ?? session.tutorialPaused
        return HStack(spacing: 8) {
            if let lesson {
                Button("Back") { session.submit("back") }.disabled(lesson.position < 1)
                Button("Slower") { session.submit("slower") }
                Button("Faster") { session.submit("faster") }
            }
            Button("Repeat") { session.submit("repeat") }
            Button(paused ? "Resume" : "Pause") { session.submit(paused ? "resume" : "pause") }
            Button { session.toggleLessonAudio() } label: {
                Image(systemName: session.speaksLesson ? "speaker.wave.2.fill" : "speaker.slash")
            }
            .help(session.speaksLesson ? "Mute this lesson" : "Read this lesson aloud")
            .accessibilityLabel(session.speaksLesson ? "Mute this lesson" : "Read this lesson aloud")
            if !paused {
                Button(lesson == nil ? "Check step" : "Next") { session.submit("next") }
                    .buttonStyle(.borderedProminent)
            }
            Button("End") { session.leaveTeaching() }.help("Leave (Esc)")
        }
        .controlSize(.small)
        .padding(8)
        .background(.regularMaterial, in: Capsule())
    }

    private static let bubbleWidth: CGFloat = 760
    /// The flying pointer leaves from this cloud, so it starts at its size.
    static let orbSize: CGFloat = 43
    private var showsBubbles: Bool { !session.bubbles.isEmpty }

    private var hasCard: Bool {
        session.approval != nil || showsReply
            || session.hasScreenshot || !session.taskQueue.isEmpty || session.needsReceiptCheck
            || showsTakeover || session.phase == .paused
            || showsExtras
    }

    /// Drawn marks and saved edits you can act on, once you open the bar.
    private var showsExtras: Bool {
        showField && session.goal == nil && (session.routineOffer != nil || !session.routines.routines.isEmpty || !session.marks.isEmpty)
    }
    private var showsReply: Bool { session.reply != nil && !session.replyAsCaptions && !session.replyInBubble }
    /// "Your turn" on the orb says it already while the task only waits.
    private var showsTakeover: Bool { session.takeoverNotice != nil && !session.pausedForUser }

    private var bg: Color { Color(hex: session.overlayBackground) ?? Color(white: 0.08) }
    private var fg: Color { Color(hex: session.overlayText) ?? .white }

    @ViewBuilder private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            if session.phase != .paused && session.goal == nil && (showsExtras || session.hasScreenshot) {
                KumoroResultActions(session: session)
            }
            if session.needsReceiptCheck {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Label(session.presentation.title, systemImage: "clock")
                }
                if session.goal == nil {
                    HStack {
                        Button("Check result") { session.checkTransferResult() }
                        Button("Finish manually") { session.dismissReceiptCheck() }
                    }
                }
            }
            if !session.taskQueue.isEmpty {
                HStack {
                    Menu("Queued (\(session.taskQueue.count))") {
                        ForEach(Array(session.taskQueue.enumerated()), id: \.element.id) { index, task in
                            Menu(task.sensitive ? "Private request" : String(task.text.prefix(55))) {
                                Button("Move up") { session.moveQueuedTask(from: index, to: index - 1) }.disabled(index == 0)
                                Button("Move down") { session.moveQueuedTask(from: index, to: index + 2) }
                                    .disabled(index + 1 == session.taskQueue.count)
                                Button("Remove") { session.removeQueuedTask(id: task.id) }
                            }
                        }
                        Button("Clear queue") { session.clearQueue() }
                    }.fixedSize()
                    if session.goal == nil && !session.needsReceiptCheck {
                        Button(session.queuePaused ? "Resume queue" : "Run next") { session.continueQueue() }
                    } else if session.queuePaused {
                        Text("Queue paused").font(.caption)
                    } else {
                        Button("Pause queue") { session.pauseQueue() }
                    }
                }
            }
            if session.phase == .paused {
                Label(session.lastError ?? "Paused. Kumoro isn't watching or acting.", systemImage: "pause.circle.fill")
                    .font(.callout.weight(.medium))
            }
            if showsTakeover, let note = session.takeoverNotice {
                Label(note, systemImage: "hand.raised.fill").font(.callout.weight(.medium))
            }
            if let a = session.approval {
                VStack(alignment: .leading, spacing: 8) {
                    Label(a.reason, systemImage: "exclamationmark.shield.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.32))
                    if !a.actionSummary.isEmpty || !a.destination.isEmpty || !a.effect.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            if !a.actionSummary.isEmpty { Text("Action: \(a.actionSummary)").lineLimit(2) }
                            if !a.destination.isEmpty { Text("Destination: \(a.destination)").lineLimit(1) }
                            if !a.effect.isEmpty { Text("Effect: \(a.effect)").lineLimit(2) }
                        }.font(.caption2).opacity(0.84)
                    }
                    if !a.label.isEmpty {
                        ViewThatFits(in: .vertical) {
                            Text(a.label).fixedSize(horizontal: false, vertical: true)
                            ScrollView { Text(a.label).frame(maxWidth: .infinity, alignment: .leading) }
                        }.frame(maxHeight: 130).font(.caption).opacity(0.88)
                    }
                    HStack {
                        Button("Cancel") { session.decline() }.keyboardShortcut(.cancelAction)
                        Spacer()
                        if showField || focused {
                            Button("Approve once") { session.approve() }
                                .buttonStyle(.borderedProminent).tint(Color(red: 0.2, green: 0.55, blue: 1))
                        } else {
                            Button("Approve once") { session.approve() }.keyboardShortcut(.defaultAction)
                                .buttonStyle(.borderedProminent).tint(Color(red: 0.2, green: 0.55, blue: 1))
                        }
                    }
                    Text("Say “go ahead” or “cancel”. This request expires after 30 seconds.").font(.caption2).opacity(0.6)
                }
            }
            if showsReply, let r = session.reply {
                HStack(alignment: .top) {
                    ViewThatFits(in: .vertical) {
                        Text(r).font(.system(size: 14.5)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        ScrollView { Text(r).font(.system(size: 14.5)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    }.frame(maxHeight: 240)
                    Spacer(minLength: 4)
                    Button { session.clearReply() } label: { Image(systemName: "xmark").font(.caption2) }.buttonStyle(.plain).opacity(0.6)
                }
                if session.offersClaude { Button("Use Claude") { session.switchToClaude() } }
            }
            if showsReply, session.approval == nil, !session.activity.isEmpty {
                ActivityList(lines: KumoroSession.activitySummary(session.activity), total: session.activity.count)
            }
        }
        .foregroundStyle(fg)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(bg))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(fg.opacity(colorContrast == .increased ? 0.55 : 0.15), lineWidth: colorContrast == .increased ? 1.5 : 1))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
    }

    /// Grows to a few lines as you write; Return sends, ⌥Return starts a new line.
    private var composer: some View {
        HStack(spacing: 6) {
            TextField(session.isComposerOwned ? session.composerPromptHint : (session.goal == nil ? "Talk or type…" : "Steer or ask…"),
                      text: $typing, axis: .vertical)
                .lineLimit(1...6)
                .font(.system(size: 14.5))
                .padding(.vertical, 6)
                .textFieldStyle(.plain).focused($focused)
                .onChange(of: typing) { old, newValue in
                    let was = !old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    // The first letter is the correction: until then the running task only waits.
                    if hasText, correctionToken == nil, session.goal != nil, session.lessonLive == nil {
                        correctionToken = session.beginCorrection()
                        confirmFocus()
                    }
                    if session.isComposerOwned { session.updateComposerDraft(newValue) }
                    // Typing switches the mic off; sending or clearing the box switches it back on.
                    if hasText && !was { session.typingStarted() }
                    if was && !hasText { session.typingEnded() }
                }
                .onChange(of: focused) { _, isFocused in
                    confirmFocus()
                    // The task waits only while you're in the empty box; click away and it carries on.
                    if !hasText { session.composerOpen(isFocused) }
                }
                .onSubmit { send() }
                .onAppear { focused = true }
            Button { session.toggleMicrophone() } label: {
                Image(systemName: session.connectingVoice ? "ellipsis" : session.voiceOn ? "mic.fill" : "mic.slash")
                    .foregroundStyle(session.voiceLive ? Color.accentColor : .secondary)
                    .frame(width: 26, height: 28).contentShape(Rectangle())
            }
            .help(session.connectingVoice ? "Cancel connection" : session.voiceOn ? "Mute the mic" : "Talk instead")
            .accessibilityLabel(session.connectingVoice ? "Cancel connection" : session.voiceOn ? "Mute Kumoro microphone" : "Reconnect Kumoro microphone")
            Menu { menuItems } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 24, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .help("Speaker, pause, settings").accessibilityLabel("More")
            if hasText {
                Button { send() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)).foregroundStyle(Color.accentColor)
                }.help("Send").accessibilityLabel("Send")
            } else {
                KumoroStopButton(session: session)
            }
        }
        .buttonStyle(.plain)
    }

    private func openField() {
        typing = session.composerDraft
        showField = true
        session.composerOpen(true)
        session.showLastReply()
        KumoroControlController.current?.takeKeyboard()
        focused = true
    }

    private func closeField() {
        guard showField else { return }
        showField = false
        focused = false
        if let tok = correctionToken {
            session.updateComposerDraft(typing)
            session.cancelCorrection(token: tok)
            correctionToken = nil
        } else if hasText {
            session.updateComposerDraft(typing)
        }
        session.composerOpen(false)
        KumoroControlController.releaseKeyboard()
    }

    private func confirmFocus() {
        guard let tok = correctionToken else { return }
        _ = session.confirmComposerFocus(token: tok, panelKey: KumoroControlController.current?.editorReady == true,
                                         editorFocused: focused,
                                         firstResponderClass: KumoroControlController.current?.firstResponderClassName ?? "")
    }

    private func send() {
        let t = typing
        guard hasText else { return }
        if let tok = correctionToken {
            if let control = KumoroControlController.current {
                _ = session.confirmComposerFocus(token: tok, panelKey: control.panelIsKey,
                                                 editorFocused: focused && control.editorReady,
                                                 firstResponderClass: control.firstResponderClassName)
            }
            guard session.submitCorrection(token: tok, text: t) else { return }
            correctionToken = nil
        } else {
            session.updateComposerDraft("")
            session.submit(t)
        }
        typing = ""
        focused = false
        showField = false
        session.composerOpen(false)
        KumoroControlController.releaseKeyboard()
    }
}

/// One line of what Kumoro is saying, like a film subtitle: large, calm, centred, never a wall of text.
struct KumoroSubtitle: View {
    var text: String
    var tag: String?
    var background: Color
    var foreground: Color

    var body: some View {
        VStack(spacing: 5) {
            if let tag {
                Text(tag.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .rounded)).tracking(1.2)
                    .foregroundStyle(Color(red: 0.45, green: 0.78, blue: 1))
            }
            Text(text)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(foreground)
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(background.opacity(0.72)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 16, y: 6)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }
}

struct KumoroSizeKey: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

extension Color {
    init?(hex: String) {
        guard KumoroSession.validHex(hex), let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// A panel that can take typing without activating Kumoro (the app being driven stays in front).
final class KumoroPanel: NSPanel {
    var gameOwnsKeyboard = false
    override var canBecomeKey: Bool { !gameOwnsKeyboard }
    override var canBecomeMain: Bool { false }
}

/// Shows the control at the top center of the screen being shared, above every app and full-screen space.
/// The panel is only as big as what it shows, and lets clicks through while Kumoro itself clicks under it.
@MainActor
final class KumoroControlController {
    static weak var current: KumoroControlController?
    private var panel: KumoroPanel?
    private var screen: NSScreen?
    private var size = CGSize(width: 192, height: 62)
    private var cloudCenter: CGPoint?
    private var pointerMonitor: Any?

    /// SwiftUI reports the centre relative to the hosting view. Read the panel's current
    /// origin at flight time so the arrow follows the control between displays.
    var cloudPoint: CGPoint? {
        guard let panel, panel.isVisible, let cloudCenter, let main = NSScreen.screens.first else { return nil }
        return CGPoint(x: panel.frame.minX + cloudCenter.x, y: main.frame.height - panel.frame.maxY + cloudCenter.y)
    }

    init() { Self.current = self }

    /// Multiple monitors: the control sits on the monitor Kumoro is watching, so you can see where it's looking.
    /// `area` is what it just read (the window it works in, or the captured region), in global Quartz points.
    func follow(area: CGRect) {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 1 else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success,
              let id = Self.display(for: area, among: ids.map { ($0, CGDisplayBounds($0)) }) else { return }
        follow(id)
    }

    /// The monitor holding most of `area`, nil when it's on none of them.
    nonisolated static func display(for area: CGRect, among displays: [(id: CGDirectDisplayID, bounds: CGRect)]) -> CGDirectDisplayID? {
        guard !area.isEmpty else { return nil }
        let best = displays.map { ($0.id, $0.bounds.intersection(area)) }
            .filter { !$0.1.isNull && !$0.1.isEmpty }
            .max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
        return best?.0
    }

    func follow(_ id: CGDirectDisplayID) {
        guard panel?.isVisible == true, let next = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id
        }) else { return }
        move(to: next)
    }

    /// With nothing running, the orb goes to the screen your pointer is on. During a task it stays where the work is, and
    /// beside a drawing for as long as that is up.
    private func followPointer() {
        guard panel?.isVisible == true, KumoroSession.shared.goal == nil, KumoroSession.shared.ink.paper == nil, let screen,
              !NSMouseInRect(NSEvent.mouseLocation, screen.frame, false), let next = ScreenDriver.screenUnderMouse() else { return }
        move(to: next)
    }

    private func move(to next: NSScreen) {
        guard screen != next else { return }
        screen = next
        Log.app.notice("kumoro control: moved to \(next.localizedName, privacy: .public)")
        place()
    }

    func show(on screen: NSScreen?) {
        self.screen = screen ?? NSScreen.main ?? NSScreen.screens.first
        if panel == nil {
            let p = KumoroPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 110),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar
            KumoroCaptureVisibility.manage(p)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = true
            p.setAccessibilityLabel("Kumoro control")
            let host = NSHostingView(rootView: KumoroControlView(session: KumoroSession.shared, onSize: { [weak self] s in
                self?.resize(s)
            }, onCloudCenter: { [weak self] point in self?.cloudCenter = point }))
            host.sizingOptions = []
            p.contentView = host
            panel = p
        }
        place()
        panel?.orderFrontRegardless()
        if pointerMonitor == nil {
            pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.followPointer() }
            }
        }
    }

    private func resize(_ s: CGSize) {
        guard s.height > 10 else { return }
        size = CGSize(width: ceil(s.width), height: ceil(s.height) + 14)
        place()
    }

    private func place() {
        guard let panel, let screen else { return }
        let vf = screen.visibleFrame
        panel.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    /// True while Kumoro's own pointer works under the panel, so its clicks reach the app.
    private(set) static var composerOwned = false
    private(set) static var composerToken: UInt64 = 0

    var panelIsKey: Bool { panel?.isKeyWindow == true }
    var editorReady: Bool {
        guard panelIsKey, let editor = panel?.firstResponder as? NSTextView else { return false }
        return editor.isEditable && !editor.hasMarkedText()
    }
    /// Clicking the orb means you want to type: take the keyboard (the app you're in stays in front).
    func takeKeyboard() {
        guard let panel, panel.isVisible, !panel.gameOwnsKeyboard else { return }
        panel.ignoresMouseEvents = false
        panel.makeKey()
    }

    static func openTyping() { KumoroControlState.shared.openTyping += 1 }

    var firstResponderClassName: String {
        guard let responder = panel?.firstResponder else { return "none" }
        return String(describing: type(of: responder))
    }

    static func setComposerOwnership(_ owned: Bool, token: UInt64) {
        composerOwned = owned
        composerToken = token
        if owned {
            current?.panel?.ignoresMouseEvents = false
        }
    }

    static func passThrough(_ on: Bool) {
        if on && composerOwned { return }
        current?.panel?.ignoresMouseEvents = on
        if on { releaseKeyboard() }
    }

    /// The control's text field keeps the keyboard even while another app is in front (it's a non-activating
    /// panel), so keys Kumoro sends to that app (⌘V on a whiteboard, typing) would land in it. Let go first.
    static func releaseKeyboard() {
        guard !composerOwned else { return }
        guard let panel = current?.panel, panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        panel.resignKey()
    }

    /// A nonactivating panel can own the keyboard even when Chrome is frontmost.
    /// Keep SwiftUI from reacquiring it on a caption update during a round.
    private var gameLease: UUID?
    static func yieldToGame() -> () -> Void {
        guard let owner = current, let panel = owner.panel else { return {} }
        let lease = UUID()
        owner.gameLease = lease
        let hadFocus = panel.isKeyWindow
        panel.gameOwnsKeyboard = true
        releaseKeyboard()
        if hadFocus && panel.isVisible {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        return { [weak owner, weak panel] in
            guard owner?.gameLease == lease else { return }
            panel?.gameOwnsKeyboard = false
            owner?.gameLease = nil
        }
    }

    /// The panel's frame in global Quartz coordinates.
    static var quartzFrame: CGRect? {
        guard let f = current?.panel?.frame, current?.panel?.isVisible == true else { return nil }
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height)
    }

    func hide() {
        panel?.orderOut(nil)
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
    }
}

/// "What I did (N)", collapsed by default: a short, checkable trace of the steps that changed something,
/// instead of a verbose log (verbose traces hide errors and inflate trust).
struct ActivityList: View {
    let lines: [String]
    let total: Int
    @State private var open: Bool

    init(lines: [String], total: Int, open: Bool = false) {
        self.lines = lines
        self.total = total
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button { withAnimation(.easeOut(duration: 0.18)) { open.toggle() } } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text("What I did (\(total))").font(.caption)
                }.opacity(0.7)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Hide the steps Kumoro took" : "Show the \(total) steps Kumoro took")
            if open {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Circle().frame(width: 3, height: 3).opacity(0.5)
                        Text(line).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.opacity(0.8)
                }
                .transition(.opacity)
            }
        }
    }
}

/// Kumoro's mark: a rounded cursor arrow with its tip at +x, two soft back corners and a shallow notch.
/// The app icon, the orb and the menu-bar glyph all draw this, turned 135° so it faces down-left.
enum KumoroPointer {
    static func draw(in arrowLayer: inout GraphicsContext, scale s: CGFloat, contrast: Double = 0) {
        // Kumoro's pointer: a dark, rounded cursor arrow (local +x is its tip; the pose turns it ↙).
        // Deep blue rather than black, lit from the cloud's side, with a faint rim so it sits in the cloud.
        let pointer = Path(KumoroPointer.path(scale: s))
        arrowLayer.fill(pointer, with: .linearGradient(
            Gradient(colors: [Color(red: 10 / 255, green: 22 / 255, blue: 64 / 255),
                              Color(red: 26 / 255, green: 52 / 255, blue: 138 / 255)]),
            startPoint: CGPoint(x: s * 0.9, y: 0), endPoint: CGPoint(x: -s * 0.7, y: 0)))
        arrowLayer.fill(pointer, with: .linearGradient(
            Gradient(colors: [Color(red: 120 / 255, green: 170 / 255, blue: 255 / 255, opacity: 0.45), .clear]),
            startPoint: CGPoint(x: -s * 0.5, y: -s * 0.8), endPoint: CGPoint(x: s * 0.1, y: s * 0.3)))
        arrowLayer.stroke(pointer, with: .color(.white.opacity(0.22 + 0.72 * contrast)), lineWidth: max(0.6, s * 0.045) + 0.85 * contrast)
    }

    static func path(scale s: CGFloat) -> CGPath {
        let tip = CGPoint(x: s * 0.95, y: 0)
        let upper = CGPoint(x: -s * 0.72, y: -s * 0.74)
        let notch = CGPoint(x: -s * 0.36, y: 0)
        let lower = CGPoint(x: -s * 0.72, y: s * 0.74)
        let corner = s * 0.16
        let p = CGMutablePath()
        p.move(to: CGPoint(x: (tip.x + lower.x) / 2, y: (tip.y + lower.y) / 2))
        p.addArc(tangent1End: tip, tangent2End: upper, radius: corner * 0.8)
        p.addArc(tangent1End: upper, tangent2End: notch, radius: corner)
        p.addArc(tangent1End: notch, tangent2End: lower, radius: corner * 1.4)
        p.addArc(tangent1End: lower, tangent2End: tip, radius: corner)
        p.closeSubpath()
        return p
    }
}
