import AppKit
import SwiftUI

// MARK: - Moods

/// How Kumoro's eye looks right now. One face everywhere (notch, panel, cursor, welcome), driven by what the app is doing.
enum EyeMood: String, CaseIterable {
    case idle, attentive, listening, thinking, speaking, working, needsYou, error, drowsy, asleep

    /// What the eye needs to know to pick a mood. Plain values, so the choice is testable without the app.
    struct Inputs {
        var voice: VoiceState = .idle
        var generating = false
        var working = false          // acting on screen / Operator / meeting notes: the red "busy" state
        var needsYou = false         // an agent is waiting for an answer or an OK
        var secondsSinceError: Double = .infinity
        var secondsIdle: Double = 0  // since anything happened in the app
        var hovering = false         // the pointer is near this eye (the notch)
    }

    static let winceSeconds = 0.6
    static let drowsyAfter: Double = 10 * 60
    static let asleepAfter: Double = 13 * 60

    /// Most urgent first: a wince interrupts anything, then being busy for you, then voice, then quieter states.
    static func pick(_ i: Inputs) -> EyeMood {
        if i.secondsSinceError < winceSeconds || i.voice == .error { return .error }
        if i.working { return .working }
        if i.voice == .listening { return .listening }
        if i.voice == .speaking || i.voice == .paused { return .speaking }
        if i.voice == .thinking || i.voice == .transcribing || i.generating { return .thinking }
        if i.needsYou { return .needsYou }
        if i.hovering { return .attentive }
        if i.secondsIdle >= asleepAfter { return .asleep }
        if i.secondsIdle >= drowsyAfter { return .drowsy }
        return .idle
    }

    /// How open the lids are (1 = wide, 0 = shut) before blinks.
    var openness: CGFloat {
        switch self {
        case .attentive, .listening: 1
        case .idle, .needsYou: 0.9
        case .thinking: 0.82
        case .working: 0.68
        case .speaking: 0.62
        case .drowsy: 0.42
        case .asleep, .error: 0
        }
    }

    /// Pupil size relative to normal.
    var pupil: CGFloat {
        switch self {
        case .listening: 1.3
        case .attentive: 1.08
        case .working: 0.72
        case .thinking: 0.9
        default: 1
        }
    }

    /// Whether the eye follows the pointer (otherwise it looks somewhere of its own).
    var followsPointer: Bool { [.idle, .attentive, .listening, .speaking, .working, .drowsy].contains(self) }
}

// MARK: - Gaze and blinks (pure, tested)

enum EyeMath {
    /// Where the pupil sits, as an offset from the eye's center, looking at `target`. Always inside the iris's travel
    /// (`maxOffset`): far targets push it to the edge, near ones keep it closer to the middle, like a real eye.
    static func pupilOffset(eye: CGPoint, target: CGPoint, maxOffset: CGFloat, reach: CGFloat = 220) -> CGVector {
        let dx = target.x - eye.x, dy = target.y - eye.y
        let dist = (dx * dx + dy * dy).squareRoot()
        guard dist > 0.001, maxOffset > 0 else { return .zero }
        let m = maxOffset * (1 - exp(-dist / reach))
        return CGVector(dx: dx / dist * m, dy: dy / dist * m)
    }

    /// Clamps any offset to a circle of radius `maxOffset`.
    static func clamp(_ v: CGVector, to maxOffset: CGFloat) -> CGVector {
        let len = (v.dx * v.dx + v.dy * v.dy).squareRoot()
        guard len > maxOffset, len > 0 else { return v }
        return CGVector(dx: v.dx / len * maxOffset, dy: v.dy / len * maxOffset)
    }

    /// Lid closure during a blink that started `t` seconds ago: shut fast, open a little slower. 0 = open, 1 = shut.
    static func blinkClosure(_ t: Double, duration: Double = 0.16) -> CGFloat {
        guard t >= 0, t < duration else { return 0 }
        let k = t / duration
        return CGFloat(k < 0.4 ? k / 0.4 : 1 - (k - 0.4) / 0.6)
    }

    /// The gap to the next blink: 3–7 s, from a 0…1 random number.
    static func blinkGap(_ r: Double) -> Double { 3 + 4 * min(max(r, 0), 1) }
}

/// Per-eye motion state: the pupil eases toward its target like a spring, and blinks are scheduled here.
@MainActor
final class EyeMotion {
    var offset = CGVector.zero
    var velocity = CGVector.zero
    var dilation: CGFloat = 1
    var open: CGFloat = 1
    var lastTime: Double = 0
    var blinks: [Double] = []            // start times of blinks in progress or queued
    var nextBlink: Double = 0
    var lastMood: EyeMood?
    var lastExternalBlink = Date.distantPast
    var moodSince: Double = 0
    weak var view: NSView?

    /// The eye's center on screen (AppKit coordinates), or nil before it's on screen.
    var screenCenter: CGPoint? {
        guard let v = view, let w = v.window else { return nil }
        let r = w.convertToScreen(v.convert(v.bounds, to: nil))
        return CGPoint(x: r.midX, y: r.midY)
    }

    func blink(at t: Double, double: Bool = false) {
        blinks.append(t)
        if double { blinks.append(t + 0.24) }
    }

    /// Advances to time `t` and returns this frame's pose.
    func step(t: Double, mood: EyeMood, target: CGVector, maxOffset: CGFloat, level: CGFloat) -> (offset: CGVector, open: CGFloat, dilation: CGFloat) {
        let dt = lastTime == 0 ? 1.0 / 30 : min(0.1, max(0, t - lastTime))
        lastTime = t
        if lastMood != mood {
            // Always blink when something starts or finishes (not when dozing off).
            if lastMood != nil, ![.drowsy, .asleep, .error].contains(mood) { blink(at: t) }
            lastMood = mood
            moodSince = t
        }
        if nextBlink == 0 { nextBlink = t + EyeMath.blinkGap(.random(in: 0...1)) }
        if t >= nextBlink, mood != .asleep, mood != .error {
            blink(at: t, double: Double.random(in: 0...1) < 0.18)
            nextBlink = t + EyeMath.blinkGap(.random(in: 0...1)) * (mood == .drowsy ? 0.6 : 1)
        }
        let asked = AppState.shared.eyeBlinkAt
        if asked > lastExternalBlink {   // Esc stopped something: close for a beat to say "got it"
            lastExternalBlink = asked
            if Date().timeIntervalSince(asked) < 1 { blinks.append(t); blinks.append(t + 0.05) }
        }
        blinks.removeAll { t - $0 > 0.3 }

        // Spring toward the target: quick when attentive, lazy when thinking or sleepy.
        let stiffness: CGFloat = mood == .attentive ? 260 : mood == .thinking || mood == .drowsy ? 40 : 140
        let damping = 2 * stiffness.squareRoot() * 0.9
        let goal = EyeMath.clamp(target, to: maxOffset)
        velocity.dx += ((goal.dx - offset.dx) * stiffness - velocity.dx * damping) * dt
        velocity.dy += ((goal.dy - offset.dy) * stiffness - velocity.dy * damping) * dt
        offset.dx += velocity.dx * dt
        offset.dy += velocity.dy * dt
        offset = EyeMath.clamp(offset, to: maxOffset)

        var wantDilation = mood.pupil
        if mood == .listening { wantDilation += min(level, 1) * 0.35 }
        dilation += (wantDilation - dilation) * min(1, dt * 10)

        var wantOpen = mood.openness
        if mood == .error { wantOpen = t - moodSince < 0.35 ? 0 : 0.9 }   // squeeze shut, then back
        if mood == .speaking { wantOpen += 0.06 * CGFloat(sin(t * 9)) }
        open += (wantOpen - open) * min(1, dt * (mood == .error ? 30 : 8))
        let closing = blinks.map { EyeMath.blinkClosure(t - $0) }.max() ?? 0
        return (offset, max(0, open * (1 - closing)), dilation)
    }
}

// MARK: - The eye

/// Kumoro's face: an eye with a sclera, a blue→purple iris (red while it's working for you), a pupil and a catchlight.
/// It follows the pointer, blinks every few seconds, and changes with the app's mood. With Reduce Motion it's a still,
/// open eye. Drawn in a Canvas, so it's cheap at 16 pt and crisp at 512 pt.
struct KumoroEye: View {
    var size: CGFloat = 16
    /// nil = follow the app's state.
    var mood: EyeMood? = nil
    /// The pointer is near (the notch hover): look straight at it, a little wider.
    var hovering = false
    /// Where to look instead of the pointer, in screen coordinates.
    var lookAt: CGPoint? = nil
    /// Or a direction to look in (−1…1 on each axis, y down), e.g. where the cursor companion is heading.
    var direction: CGVector? = nil
    /// A sound level (0…1) to dilate with instead of the talk mic's (the onboarding mic test).
    var level: CGFloat? = nil
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = EyeMotion()

    var body: some View {
        // Still with Reduce Motion, on low battery / Low Power Mode, or when asked (previews).
        let still = reduceMotion || !animated || AppState.shared.eyesResting
        // Calm moods need fewer frames (a gaze drift and a blink read fine at 15 fps); asleep needs none.
        let now = mood ?? AppState.shared.eyeMood(hovering: hovering)
        let calm = [.idle, .drowsy].contains(now) && !hovering
        TimelineView(.animation(minimumInterval: calm ? 1.0 / 15 : 1.0 / 30, paused: still || now == .asleep)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let m = mood ?? AppState.shared.eyeMood(hovering: hovering)
            let pose = still ? (CGVector.zero, m == .asleep ? 0 : max(m.openness, 0.9), CGFloat(1))
                : motion.step(t: t, mood: m, target: target(for: m, t: t), maxOffset: size * 0.17,
                              level: level ?? AppState.shared.speech.inputLevel)
            // Rounded, so a still eye produces an identical view and SwiftUI skips drawing it.
            EyeFace(pose: EyePose(offset: pose.0, open: pose.1, dilation: pose.2, mood: m, t: still ? 0 : t), size: size).equatable()
        }
        .frame(width: size, height: size)
        .background(EyeAnchorView(motion: motion))
        .help(AppState.shared.assistantWorking ? "Working — Esc or “stop” to end it" : "")
        .accessibilityHidden(true)
    }

    /// Where the pupil wants to be for this mood, as an offset in points.
    private func target(for m: EyeMood, t: Double) -> CGVector {
        let reach = size * 0.17
        switch m {
        case .thinking:   // up and to the side, drifting
            return CGVector(dx: reach * (-0.7 + 0.2 * CGFloat(sin(t * 0.7))), dy: -reach * (0.75 + 0.15 * CGFloat(sin(t * 1.1))))
        case .needsYou:   // glance at the trailing ear, where the waiting agent is
            return CGVector(dx: reach, dy: 0)
        case .asleep, .error:
            return .zero
        default:
            if let d = direction { return CGVector(dx: d.dx * reach, dy: d.dy * reach) }
            if AppState.shared.glancingAtResult { return CGVector(dx: reach, dy: reach * 0.2) }   // "oh, something arrived"
            guard let eye = motion.screenCenter else { return .zero }
            let p = lookAt ?? NSEvent.mouseLocation
            let v = EyeMath.pupilOffset(eye: eye, target: p, maxOffset: reach, reach: max(120, size * 6))
            return CGVector(dx: v.dx, dy: -v.dy)   // screen y grows upward; the view's grows downward
        }
    }
}

/// A still eye in a given mood (previews, the icon, the menu bar).
struct EyeStill: View {
    var mood: EyeMood = .idle
    var size: CGFloat = 16
    var look = CGVector.zero   // −1…1 on each axis

    var body: some View {
        let reach = size * 0.17
        EyeFace(pose: EyePose(offset: CGVector(dx: look.dx * reach, dy: look.dy * reach), open: mood == .error ? 0.12 : mood.openness,
                              dilation: mood.pupil, mood: mood), size: size)
            .accessibilityHidden(true)
    }
}

/// Finds the eye's NSView so it knows where it is on screen.
private struct EyeAnchorView: NSViewRepresentable {
    let motion: EyeMotion
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        motion.view = v
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { motion.view = v }
}

enum EyeDrawing {
    static let iris = [Color(red: 0.36, green: 0.55, blue: 1.0), Color(red: 0.62, green: 0.36, blue: 0.98)]
    static let irisBusy = [Color(red: 1.0, green: 0.42, blue: 0.36), Color(red: 0.86, green: 0.12, blue: 0.22)]
    static let sclera = Color(red: 0.97, green: 0.96, blue: 1.0)
    static let lid = [Color(red: 0.16, green: 0.15, blue: 0.28), Color(red: 0.09, green: 0.10, blue: 0.17)]

    /// The opening: an almond whose height follows `open`, or for a smile a thin arch (^ ^). nil when shut.
    static func aperture(in rect: CGRect, open: CGFloat, smile: Bool) -> Path? {
        let d = min(rect.width, rect.height), c = CGPoint(x: rect.midX, y: rect.midY)
        let w = d * 0.84, h = max(0, d * 0.8 * min(open, 1))
        guard h > d * 0.04 else { return nil }
        let top = c.y - h / 2
        let base = smile ? c.y + h * 0.25 : c.y
        var p = Path()
        p.move(to: CGPoint(x: c.x - w / 2, y: base))
        p.addQuadCurve(to: CGPoint(x: c.x + w / 2, y: base), control: CGPoint(x: c.x, y: smile ? base - h * 1.7 : top - h / 2))
        p.addQuadCurve(to: CGPoint(x: c.x - w / 2, y: base), control: CGPoint(x: c.x, y: smile ? base - h * 1.05 : c.y + h))
        p.closeSubpath()
        return p
    }
}

/// One frame of the eye, rounded so tiny changes don't cause a redraw.
struct EyePose: Equatable {
    var offset: CGVector
    var open: CGFloat
    var dilation: CGFloat
    var busy: Bool
    var needsYou: Bool
    var smile: Bool

    /// Shinobi eyes (Settings › Cursor): a pattern in the iris for some moods, and how far it has turned.
    enum Pattern: Equatable { case none, tomoe, ripple }
    var pattern: Pattern = .none
    var spin: Double = 0

    @MainActor init(offset: CGVector, open: CGFloat, dilation: CGFloat, mood: EyeMood, t: Double = 0) {
        func r(_ v: CGFloat, _ step: CGFloat) -> CGFloat { (v / step).rounded() * step }
        if AppState.shared.settings.shinobiEyes {
            pattern = mood == .working ? .tomoe : mood == .thinking ? .ripple : .none
            // Tomoe turn steadily (6° steps keep redraws cheap); ripples pulse outward.
            func step(_ v: Double, _ by: Double) -> Double { (v / by).rounded() * by }
            spin = pattern == .tomoe ? step((t * 90).truncatingRemainder(dividingBy: 360), 6)
                : pattern == .ripple ? step((t * 0.8).truncatingRemainder(dividingBy: 1), 0.05) : 0
        }
        self.offset = CGVector(dx: r(offset.dx, 0.25), dy: r(offset.dy, 0.25))
        self.open = r(min(max(open, 0), 1.1), 0.02)
        self.dilation = r(dilation, 0.02)
        busy = mood == .working
        needsYou = mood == .needsYou
        smile = mood == .speaking
    }
}

/// The eye drawn with plain shapes (no Canvas): a dark lid orb, an almond opening with the sclera, a blue→purple iris
/// (red while working), the pupil and a catchlight, and a rim (orange when someone's waiting for you).
struct EyeFace: View, Equatable {
    var pose: EyePose
    var size: CGFloat

    var body: some View {
        let d = size
        let rect = CGRect(x: 0, y: 0, width: d, height: d)
        ZStack {
            Circle().fill(LinearGradient(colors: EyeDrawing.lid, startPoint: .topLeading, endPoint: .bottomTrailing))
            if let aperture = EyeDrawing.aperture(in: rect, open: pose.open, smile: pose.smile) {
                ZStack {
                    Rectangle().fill(EyeDrawing.sclera)
                    iris
                        .offset(x: pose.offset.dx, y: pose.offset.dy)
                    // A soft shadow under the upper lid gives it depth.
                    LinearGradient(colors: [.black.opacity(0.12), .clear], startPoint: .top, endPoint: .center)
                }
                .frame(width: d, height: d)
                .clipShape(PathShape(path: aperture))
            } else {
                // Shut: a lash line, curved down like a sleeping eye.
                lashLine
            }
            rim
        }
        .frame(width: d, height: d)
    }

    // Each part on its own: older Swift compilers give up on the whole eye as one expression.
    private var irisColors: [Color] { pose.busy ? EyeDrawing.irisBusy : EyeDrawing.iris }

    private var iris: some View {
        let d: CGFloat = size, ir: CGFloat = d * 0.29, pr: CGFloat = ir * 0.45 * pose.dilation, cr: CGFloat = ir * 0.42
        let glint = CGSize(width: ir * 0.3 + cr / 2, height: cr / 2 - ir * 0.78)
        return ZStack {
            Circle().fill(LinearGradient(colors: irisColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: ir * 2, height: ir * 2)
            if pose.pattern == .ripple {
                // Pale lilac iris with rings spreading from a small pupil.
                Circle().fill(Color(red: 0.78, green: 0.72, blue: 0.95)).frame(width: ir * 2, height: ir * 2)
                ForEach(0..<3, id: \.self) { i in
                    let f: CGFloat = (CGFloat(i) + CGFloat(pose.spin)) / 3
                    let faded: Double = 1 - Double(f) * 0.6, across: CGFloat = ir * 2 * (0.35 + f * 0.62)
                    Circle().stroke(Color(red: 0.3, green: 0.2, blue: 0.5).opacity(faded), lineWidth: max(0.6, d * 0.02))
                        .frame(width: across, height: across)
                }
                Circle().fill(Color(white: 0.06)).frame(width: pr, height: pr)
            } else {
                Circle().fill(Color(white: 0.06)).frame(width: pr * 2, height: pr * 2)
            }
            if pose.pattern == .tomoe {
                // A dark ring with three tomoe riding it (plain dots when too small to see commas).
                Circle().stroke(Color(white: 0.08).opacity(0.7), lineWidth: max(0.5, d * 0.015))
                    .frame(width: ir * 1.3, height: ir * 1.3)
                ForEach(0..<3, id: \.self) { i in
                    Group {
                        if d >= 20 { TomoeShape().fill(Color(white: 0.06)) } else { Circle().fill(Color(white: 0.06)) }
                    }
                    .frame(width: ir * (d >= 20 ? 0.42 : 0.28), height: ir * (d >= 20 ? 0.42 : 0.28))
                    .offset(y: -ir * 0.65)
                    .rotationEffect(.degrees(pose.spin + Double(i) * 120))
                }
            }
            Circle().fill(Color.white.opacity(0.92)).frame(width: cr, height: cr)
                .offset(x: glint.width, y: glint.height)
        }
    }

    private var lashLine: some View {
        let d: CGFloat = size
        return PathShape(path: Path { p in
            let w = d * 0.84
            p.move(to: CGPoint(x: d / 2 - w * 0.42, y: d / 2))
            p.addQuadCurve(to: CGPoint(x: d / 2 + w * 0.42, y: d / 2), control: CGPoint(x: d / 2, y: d / 2 + d * 0.14))
        })
        .stroke(EyeDrawing.sclera.opacity(0.9), style: StrokeStyle(lineWidth: max(1, d * 0.06), lineCap: .round))
    }

    @ViewBuilder private var rim: some View {
        let d: CGFloat = size
        if pose.needsYou {
            Circle().inset(by: d * 0.03).stroke(Color.orange, lineWidth: max(1, d * 0.07))
        } else {
            Circle().inset(by: d * 0.03)
                .stroke(LinearGradient(colors: irisColors, startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: max(0.75, d * 0.05))
        }
    }
}

/// A tomoe: a round head with a tail curling away (clockwise).
struct TomoeShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let head = CGRect(x: r.minX + r.width * 0.2, y: r.minY + r.height * 0.35, width: r.width * 0.6, height: r.height * 0.6)
        p.addEllipse(in: head)
        p.move(to: CGPoint(x: head.maxX, y: head.midY))
        p.addQuadCurve(to: CGPoint(x: r.minX + r.width * 0.15, y: r.minY), control: CGPoint(x: r.maxX + r.width * 0.1, y: r.minY + r.height * 0.05))
        p.addQuadCurve(to: CGPoint(x: head.midX, y: head.minY), control: CGPoint(x: r.midX, y: r.minY + r.height * 0.2))
        p.closeSubpath()
        return p
    }
}

/// A fixed path as a Shape.
struct PathShape: Shape {
    var path: Path
    func path(in rect: CGRect) -> Path { path }
}

// MARK: - Menu bar

extension EyeDrawing {
    /// The eye as an 18 pt menu bar image. Template (follows light/dark menu bars) unless tinted red for "working".
    /// `open` 0 draws the blink.
    static func menuBarImage(open: CGFloat = 1, smile: Bool = false, dilation: CGFloat = 1, tint: NSColor? = nil) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { r in
            let color = tint ?? .black
            color.setStroke(); color.setFill()
            let c = NSPoint(x: r.midX, y: r.midY)
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 1.2, dy: 1.2))
            ring.lineWidth = 1.4
            ring.stroke()
            let w = 12.0, h = 6.6 * Double(min(max(open, 0), 1))
            if smile {   // happy eye: a single arch, ∩
                let arch = NSBezierPath()
                arch.move(to: NSPoint(x: c.x - w / 2 + 1.5, y: c.y + 1.8))
                arch.curve(to: NSPoint(x: c.x + w / 2 - 1.5, y: c.y + 1.8), controlPoint1: NSPoint(x: c.x - 2.2, y: c.y - 3.6), controlPoint2: NSPoint(x: c.x + 2.2, y: c.y - 3.6))
                arch.lineWidth = 1.6
                arch.lineCapStyle = .round
                arch.stroke()
                return true
            }
            if h < 1.2 {
                let lash = NSBezierPath()
                lash.move(to: NSPoint(x: c.x - w / 2 + 1, y: c.y))
                lash.curve(to: NSPoint(x: c.x + w / 2 - 1, y: c.y), controlPoint1: NSPoint(x: c.x - 2, y: c.y + 2.2), controlPoint2: NSPoint(x: c.x + 2, y: c.y + 2.2))
                lash.lineWidth = 1.4
                lash.lineCapStyle = .round
                lash.stroke()
                return true
            }
            let base = c.y
            let almond = NSBezierPath()
            almond.move(to: NSPoint(x: c.x - w / 2, y: base))
            almond.curve(to: NSPoint(x: c.x + w / 2, y: base), controlPoint1: NSPoint(x: c.x - w / 5, y: base - h * 0.75),
                         controlPoint2: NSPoint(x: c.x + w / 5, y: base - h * 0.75))
            almond.curve(to: NSPoint(x: c.x - w / 2, y: base), controlPoint1: NSPoint(x: c.x + w / 5, y: base + h * 0.75),
                         controlPoint2: NSPoint(x: c.x - w / 5, y: base + h * 0.75))
            almond.close()
            almond.lineWidth = 1.2
            almond.stroke()
            NSGraphicsContext.saveGraphicsState()
            almond.addClip()
            let pr = 2.4 * Double(dilation)
            NSBezierPath(ovalIn: NSRect(x: c.x - pr, y: c.y - pr, width: pr * 2, height: pr * 2)).fill()
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        img.isTemplate = tint == nil
        return img
    }
}

// MARK: - App state → mood

extension AppState {
    /// The eye's mood from what the app is doing right now.
    func eyeMood(hovering: Bool = false, now: Date = Date()) -> EyeMood {
        if now < celebrateUntil, voiceState == .idle, !assistantWorking { return .speaking }   // happy squint
        return EyeMood.pick(EyeMood.Inputs(
            voice: voiceState,
            generating: isGenerating || talkBusy,
            working: assistantWorking,
            needsYou: pendingConfirm != nil || pendingClarification != nil,
            secondsSinceError: lastErrorAt.map { now.timeIntervalSince($0) } ?? .infinity,
            secondsIdle: now.timeIntervalSince(lastEventAt),
            hovering: hovering))
    }
}
