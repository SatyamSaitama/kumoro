import AppKit
import SwiftUI

/// Click-through drawings above every app: circles, arrows, highlights and captions Kumoro uses to show rather than
/// do ("circle where to click"), and a soft edge glow while it is in control. One panel per display.
@MainActor
final class KumoroOverlayController {
    private var panels: [CGDirectDisplayID: NSPanel] = [:]

    func show() {
        KumoroCursorFeedback.shared.visible = {
            let session = KumoroSession.shared
            return session.phase == .working && !session.pausedForUser && !ScreenPrivacy.paused
        }
        Pointer.kumoroFeedback = { type, point in KumoroCursorFeedback.shared.receive(type, at: point) }
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            if panels[id] == nil {
                let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isOpaque = false
                p.backgroundColor = .clear
                p.hasShadow = false
                p.ignoresMouseEvents = true
                p.level = .screenSaver
                KumoroCaptureVisibility.manage(p)
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                p.contentView = NSHostingView(rootView: KumoroOverlayView(session: KumoroSession.shared, screenFrame: screen.frame))
                panels[id] = p
            }
            panels[id]?.setFrame(screen.frame, display: true)
            panels[id]?.orderFrontRegardless()
        }
    }

    func hide() {
        Pointer.kumoroFeedback = nil
        KumoroCursorFeedback.shared.visible = { false }
        KumoroCursorFeedback.shared.clear()
        for p in panels.values { p.orderOut(nil) }
        panels = [:]
    }
}

struct KumoroOverlayView: View {
    @Bindable var session: KumoroSession
    let screenFrame: CGRect
    @AppStorage("kumoro.bottomVoiceGlow") private var bottomVoiceGlow = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accent: Color { Color(red: 0.3, green: 0.72, blue: 1) }
    private var bg: Color { Color(hex: session.overlayBackground) ?? Color(white: 0.08) }
    private var fg: Color { Color(hex: session.overlayText) ?? .white }

    /// This screen in global Quartz points: the ink's viewBox, so strokes land 1:1 on this display.
    private var viewBox: CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
        return CGRect(x: screenFrame.minX, y: primaryHeight - screenFrame.maxY, width: screenFrame.width, height: screenFrame.height)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                switch KumoroEdgeGlow.style(phase: session.phase,
                                             level: bottomVoiceGlow && !reduceMotion ? Double(session.micLevel) : 0,
                                             mainDisplay: bottomVoiceGlow && session.voiceLive && NSScreen.screens.first?.frame == screenFrame) {
                case .frame(let colors)?:
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(LinearGradient(colors: colors.map { Color(red: $0.r, green: $0.g, blue: $0.b).opacity($0.a) },
                                                     startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
                        .blur(radius: 1.5)
                        .ignoresSafeArea()
                        .transition(.opacity)
                case .listening(let height, let opacity)?:
                    // Siri-like: a soft light along the bottom edge that rises and falls with your voice.
                    LinearGradient(colors: [accent.opacity(0), accent.opacity(opacity * 0.55), Color.cyan.opacity(opacity)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: height)
                        .blur(radius: 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: height)
                        .transition(.opacity)
                case nil:
                    EmptyView()
                }
                // Kumoro's ink: free sketches under the marks, both drawn stroke by stroke.
                if let paper = session.ink.paper, paper.intersects(viewBox) {
                    KumoroPaperView(style: session.paperNow)
                        .frame(width: paper.width, height: paper.height)
                        .offset(x: paper.minX - viewBox.minX, y: paper.minY - viewBox.minY)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
                if let paper = session.ink.paper, paper.intersects(viewBox) {
                    Group {
                        if let live = session.lessonLive { KumoroSpaceHint(held: session.spaceHeld, paused: live.paused) }
                        else if session.goal == nil { KumoroEscHint() }
                    }.fixedSize()
                        .position(x: paper.midX - viewBox.minX, y: paper.maxY + 30 - viewBox.minY)
                }
                if !session.ink.sketch.isEmpty, session.inkNow == .chalk, session.sheetPaper == nil {
                    KumoroChalk(shapes: session.ink.sketch, light: session.ink.sketchOnLight, viewBox: viewBox, start: session.ink.sketchAt, size: geo.size)
                } else if !session.ink.sketch.isEmpty {
                    DrawingLayer(shapes: KumoroReadable.fit(session.ink.sketch, ink: session.inkNow, paper: session.sheetPaper), viewBox: viewBox,
                                 start: session.ink.sketchAt, size: geo.size, style: session.inkNow, paper: session.sheetPaper)
                        .id("\(session.ink.sketchAt.timeIntervalSinceReferenceDate) \(session.inkNow.rawValue) \(session.sheetPaper?.rawValue ?? "")")
                }
                if !session.ink.marks.isEmpty {
                    DrawingLayer(shapes: KumoroReadable.fit(session.ink.marks, ink: session.inkNow, paper: session.sheetPaper), viewBox: viewBox,
                                 start: session.ink.marksAt, size: geo.size, style: session.inkNow, paper: session.sheetPaper)
                        .id("\(session.ink.marksAt.timeIntervalSinceReferenceDate) \(session.inkNow.rawValue) \(session.sheetPaper?.rawValue ?? "")")
                }
                if !session.ink.onDark.isEmpty { KumoroChalk(shapes: session.ink.onDark, light: false, viewBox: viewBox, start: session.ink.marksAt, size: geo.size) }
                if !session.ink.onLight.isEmpty { KumoroChalk(shapes: session.ink.onLight, light: true, viewBox: viewBox, start: session.ink.marksAt, size: geo.size) }
                if let layout = session.labels {
                    KumoroBadges(layout: layout, viewBox: viewBox)
                }
                KumoroFlyingPointer(bounds: viewBox)
                    .transaction { $0.animation = nil }
                if session.phase == .working && !session.pausedForUser {
                    KumoroAgentCursor(screenFrame: screenFrame,
                                       primaryHeight: NSScreen.screens.first?.frame.height ?? screenFrame.height,
                                       blossom: KumoroAgentCursor.shows(phase: session.phase, pausedForUser: session.pausedForUser,
                                                                         style: AppState.shared.settings.cursorStyle))
                        .transition(.identity)
                }
                // Replies in bubbles beside what they're about, joined to it by an ink arrow.
                ForEach(session.notes.filter { $0.frame.intersects(viewBox) || ($0.target?.intersects(viewBox) ?? false) }) { note in
                    Group {
                        if note.written { KumoroWriting(note: note).offset(x: note.frame.minX - viewBox.minX, y: note.frame.minY - viewBox.minY) }
                        else { KumoroInkNote(note: note, viewBox: viewBox, accent: KumoroInkBuilder.accent) }
                    }
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: session.marks)
            .animation(reduceMotion ? nil : .spring(duration: 0.20, bounce: 0), value: session.notes)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: session.phase)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onChange(of: session.phase) { _, phase in
            switch phase {
            case .paused, .off: KumoroCursorFeedback.shared.clear()
            case .ready, .listening, .awaitingApproval: KumoroCursorFeedback.shared.comeHome()
            default: break
            }
        }
        .onChange(of: session.pausedForUser) { _, paused in
            if paused { KumoroCursorFeedback.shared.clear() }
        }
        .onChange(of: session.goal == nil) { _, finished in
            if finished { KumoroCursorFeedback.shared.comeHome() }
        }
    }

    private func caption(_ t: String, large: Bool = false) -> some View {
        Text(t)
            .font(.system(size: large ? 20 : 15, weight: .semibold))
            .foregroundStyle(fg)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12).fill(bg.opacity(0.92)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.2)))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .frame(maxWidth: large ? 640 : 320)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The screen-edge light: state you can read from the corner of your eye, without looking at the panel.
enum KumoroEdgeGlow: Equatable {
    struct RGBA: Equatable { var r, g, b, a: Double }
    /// A frame around the whole display (Kumoro is acting, or waiting on your OK).
    case frame([RGBA])
    /// A glow along the bottom edge whose height follows the voice level (main display only).
    case listening(height: Double, opacity: Double)

    static let working = [RGBA(r: 0.3, g: 0.72, b: 1, a: 0.9), RGBA(r: 0.62, g: 0.35, b: 0.95, a: 0.6), RGBA(r: 0.3, g: 0.72, b: 1, a: 0.9)]
    /// Matches the amber "Needs you" orb.
    static let needsYou = [RGBA(r: 1, g: 0.75, b: 0.3, a: 0.95), RGBA(r: 0.95, g: 0.45, b: 0.1, a: 0.7), RGBA(r: 1, g: 0.75, b: 0.3, a: 0.95)]

    static func style(phase: KumoroPhase, level: Double, mainDisplay: Bool) -> KumoroEdgeGlow? {
        switch phase {
        case .working: return .frame(working)
        case .awaitingApproval: return .frame(needsYou)
        case .listening where mainDisplay:
            let v = min(1, max(0, level))
            return .listening(height: 18 + 70 * v, opacity: 0.35 + 0.5 * v)
        default: return nil
        }
    }
}

struct KumoroArrow: Shape {
    var to: CGPoint
    var from: CGPoint
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let control = CGPoint(x: (from.x + to.x) / 2 - 30, y: to.y - 10)
        p.move(to: from)
        p.addQuadCurve(to: to, control: control)
        let angle = atan2(to.y - control.y, to.x - control.x)
        for side in [-1.0, 1.0] {
            let a = angle + .pi + side * .pi / 7
            p.move(to: to)
            p.addLine(to: CGPoint(x: to.x + 16 * cos(a), y: to.y + 16 * sin(a)))
        }
        return p
    }
}

private struct KumoroBadges: View {
    let layout: KumoroLabels
    let viewBox: CGRect

    var body: some View {
        ForEach(layout.entries.indices, id: \.self) { index in
            let rect = layout.entries[index].rect
            let p = layout.viewport.global(CGPoint(x: rect.midX, y: rect.midY))
            let selected = layout.preview == index + 1
            let width = rect.width * layout.viewport.frame.width / layout.viewport.pictureSize.width
            let height = rect.height * layout.viewport.frame.height / layout.viewport.pictureSize.height
            if layout.grid || selected {
                Rectangle().stroke(selected ? Color.orange : Color.cyan, lineWidth: selected ? 3 : 1)
                    .frame(width: width, height: height)
                    .position(x: p.x - viewBox.minX, y: p.y - viewBox.minY)
            }
            Text(String(index + 1)).font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.black).padding(.horizontal, 5).padding(.vertical, 2)
                .background(selected ? Color.orange : Color.cyan, in: Capsule())
                .overlay(Capsule().stroke(.white)).shadow(radius: 2)
                .position(x: p.x - viewBox.minX, y: p.y - viewBox.minY - (selected ? 15 : 0))
        }
    }
}

/// A purely visual journey in global Quartz points. A press waits for it to land, briefly.
struct KumoroFlight {
    let start: CGPoint
    var end: CGPoint
    let began: TimeInterval
    let returning: Bool
    var launchFraction: Double = 0
    var speed: Double = 1
    /// Longer trips take a little longer, so it reads as one glide and not a jump.
    var duration: Double { (0.24 + min(0.22, hypot(end.x - start.x, end.y - start.y) / 5200)) / max(0.25, speed) }

    func progress(_ now: Double) -> Double { min(1, max(0, (now - began) / duration)) }

    func fraction(_ progress: Double) -> Double {
        returning ? 1 - progress : launchFraction + (1 - launchFraction) * progress
    }

    /// Leave the cloud in its original pose, turn through left, and settle pointing up-left.
    struct Pose {
        let degrees: Double
        let scale: CGFloat
        let contrast: Double
        let offset: CGPoint
        private static let tip = KumoroPointer.path(scale: 1).boundingBoxOfPath.maxX

        init(fraction: Double) {
            let u = min(1, max(0, (fraction - 0.18) / 0.62))
            let turn = u * u * (3 - 2 * u)
            degrees = 135 + 100 * turn
            contrast = turn
            let home = KumoroControlView.orbSize * 0.265
            scale = home + (14.5 - home) * turn
            // Move the pivot from the cloud's centre to the rounded tip as the arrow turns.
            let radius = Self.tip * scale * turn
            let angle = degrees * .pi / 180
            offset = CGPoint(x: -cos(angle) * radius, y: -sin(angle) * radius + KumoroControlView.orbSize * 0.045 * (1 - turn))
        }
    }

    func position(_ now: Double) -> CGPoint {
        let u = progress(now)
        // Leaves softly, sweeps along an arc, slips a hair past the spot and settles on it.
        let v: Double = pow(u, 1.35) - 1
        let out: Double = 1 + 1.7 * v * v * v + 0.7 * v * v
        let t = CGFloat(returning ? u * u * (3 - 2 * u) : out)
        let dx: CGFloat = end.x - start.x, dy: CGFloat = end.y - start.y
        let distance: CGFloat = max(1, hypot(dx, dy))
        let bend: CGFloat = 4 * t * (1 - t) * min(0.2, 120 / distance)
        return CGPoint(x: start.x + dx * t - dy * bend, y: start.y + dy * t + dx * bend)
    }

    /// Leans into the turn while it flies between two spots, upright again as it lands.
    func lean(_ now: Double) -> Double {
        let u = progress(now)
        let side = Double(max(-1, min(1, (end.x - start.x) / 420)))
        return side * 20 * sin(Double.pi * u)
    }
}

/// Kumoro's cursor at one moment of a flight, with its tail. `bounds` is the visible area in the flight's own points.
struct KumoroCursorArt: View {
    let flight: KumoroFlight
    let now: Double
    let settled: Bool
    let bounds: CGRect

    var body: some View {
        // Waiting at a spot, it floats a little: it has a life of its own, apart from your mouse.
        let at = settled ? flight.end : flight.position(now)
        let p = settled ? CGPoint(x: at.x + 2.2 * sin(now * 1.7), y: at.y + 2.8 * sin(now * 2.3)) : at
        let pose = KumoroFlight.Pose(fraction: flight.fraction(settled ? 1 : flight.progress(now)))
        let center = CGPoint(x: p.x + pose.offset.x, y: p.y + pose.offset.y)
        ZStack(alignment: .topLeading) {
            if !settled {
                // A short comet tail along the path it just flew.
                ForEach(1..<8, id: \.self) { k in
                    let q = flight.position(now - Double(k) * 0.016)
                    if hypot(q.x - p.x, q.y - p.y) > 6, bounds.contains(q) {
                        Circle().fill(KumoroInkBuilder.accent.opacity(0.42 * (1 - Double(k) / 8)))
                            .frame(width: 9 - CGFloat(k), height: 9 - CGFloat(k))
                            .position(x: q.x - bounds.minX, y: q.y - bounds.minY)
                    }
                }
            }
            if bounds.insetBy(dx: -24, dy: -24).contains(center) {
                Canvas { gc, size in
                    gc.translateBy(x: size.width / 2, y: size.height / 2)
                    gc.rotate(by: .degrees(pose.degrees + (settled || flight.returning ? 0 : flight.lean(now) * pose.contrast)))
                    KumoroPointer.draw(in: &gc, scale: pose.scale, contrast: pose.contrast)
                }
                .frame(width: 40, height: 40)
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                .position(x: center.x - bounds.minX, y: center.y - bounds.minY)
            }
        }
    }
}

struct KumoroFlyingPointer: View {
    let bounds: CGRect
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("kumoro.pointerHighlights") private var enabled = true

    var body: some View {
        let feedback = KumoroCursorFeedback.shared
        if enabled, !reduced, let flight = feedback.flight {
            TimelineView(.animation(minimumInterval: feedback.settled ? 1.0 / 24 : nil)) { ctx in
                let now = ctx.date.timeIntervalSinceReferenceDate
                KumoroCursorArt(flight: flight, now: now, settled: feedback.settled, bounds: bounds)
            }
            .accessibilityHidden(true)
        }
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: enabled && !reduced) { _, animate in
                if !animate { feedback.clear() }
            }
    }
}

/// Short-lived visual state shared by the click-through panels. No polling of the user's mouse.
@MainActor @Observable final class KumoroCursorFeedback {
    static let shared = KumoroCursorFeedback()
    enum Kind { case down, release }
    struct Sample {
        let point: CGPoint
        let kind: Kind
        let time: TimeInterval
    }
    private(set) var flight: KumoroFlight?
    private(set) var settled = false
    private(set) var away = false
    @ObservationIgnored private var landing: Task<Void, Never>?

    /// Whether Kumoro's cursor may be on screen now. Off until the overlay is up, so tests and hidden runs never wait for it.
    @ObservationIgnored var visible: () -> Bool = { false }

    /// Kumoro's own cursor glides to `point`, and the press waits for it, `wait` seconds at most. Your mouse has no part in it.
    func arrive(at point: CGPoint, speed: Double, wait: Double = 1) async {
        guard visible(), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              UserDefaults.standard.object(forKey: "kumoro.pointerHighlights") as? Bool != false,
              let home = KumoroControlController.current?.cloudPoint else { return }
        if let flight, !flight.returning, !returnQueued, hypot(flight.end.x - point.x, flight.end.y - point.y) < 2 { return }
        fly(to: point, from: home, now: Date.timeIntervalSinceReferenceDate, speed: speed)
        try? await Task.sleep(for: .seconds(min(wait, flight?.duration ?? 0)))
    }

    /// The little ring of a press that went through Accessibility, where no mouse event happens.
    func tap(at point: CGPoint) {
        guard visible() else { return }
        note(.release, at: point)
    }

    func fly(to point: CGPoint, from cloud: CGPoint, now: Double, speed: Double = 1) {
        returnQueued = false
        let origin = flight?.position(now) ?? cloud
        landing?.cancel()
        away = true
        settled = false
        let out = KumoroFlight(start: origin, end: point, began: now, returning: false,
                                launchFraction: flight.map { $0.fraction($0.progress(now)) } ?? 0, speed: speed)
        flight = out
        landing = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(out.duration)) } catch { return }
            self?.settled = true
        }
    }

    func comeHome() {
        guard let flight, !flight.returning else { return }
        guard let home = KumoroControlController.current?.cloudPoint, !ScreenPrivacy.paused else { clear(); return }
        let now = Date.timeIntervalSinceReferenceDate
        let remaining = max(0, flight.began + flight.duration + 0.055 - now)
        guard !returnQueued else { return }
        returnQueued = true
        landing?.cancel()
        landing = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard let self else { return }
            self.settled = false
            let back = KumoroFlight(start: flight.end, end: KumoroControlController.current?.cloudPoint ?? home,
                                     began: Date.timeIntervalSinceReferenceDate, returning: true)
            self.flight = back
            do { try await Task.sleep(for: .seconds(back.duration)) } catch { return }
            self.clear()
        }
    }

    @ObservationIgnored private var returnQueued = false
    private(set) var sample: Sample?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    func receive(_ type: CGEventType, at point: CGPoint) {
        let kind: Kind
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: kind = .down
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: kind = .release
        default: return   // where the mouse goes is not where this cursor goes
        }
        guard visible() else { return }
        // Dragging and drawing are the one time both have to be in the same place.
        if [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(type), settled { flight?.end = point }
        note(kind, at: point)
        // The mouse is resting here now: step beside it, so the two never sit on top of each other.
        if kind == .release, let flight, !flight.returning, !returnQueued {
            fly(to: CGPoint(x: point.x + 30, y: point.y + 26), from: point, now: Date.timeIntervalSinceReferenceDate)
        }
    }

    private func note(_ kind: Kind, at point: CGPoint) {
        sample = Sample(point: point, kind: kind, time: Date.timeIntervalSinceReferenceDate)
        guard expiry == nil else { return }
        expiry = Task { [weak self] in
            while let last = self?.sample {
                let remaining = last.time + (last.kind == .down ? 3.1 : 0.22) - Date.timeIntervalSinceReferenceDate
                guard remaining > 0 else { break }
                do { try await Task.sleep(for: .seconds(min(remaining, 0.22))) } catch { return }
            }
            self?.sample = nil
            self?.expiry = nil
        }
    }

    func clear() {
        landing?.cancel()
        landing = nil
        flight = nil
        away = false
        settled = false
        returnQueued = false
        expiry?.cancel()
        expiry = nil
        sample = nil
    }
}

struct KumoroAgentCursor: View {
    let screenFrame: CGRect
    let primaryHeight: CGFloat
    let blossom: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("kumoro.pointerHighlights") private var highlights = true

    static func shows(phase: KumoroPhase, pausedForUser: Bool, style: CursorStyle) -> Bool {
        style == .blossom && phase == .working && !pausedForUser
    }

    static func localPoint(_ p: CGPoint, screen: CGRect, primaryHeight: CGFloat) -> CGPoint? {
        let bounds = CGRect(x: screen.minX, y: primaryHeight - screen.maxY,
                            width: screen.width, height: screen.height)
        guard bounds.contains(p) else { return nil }
        return CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY)
    }

    var body: some View {
        let settings = AppState.shared.settings
        let color = Palette.cursor[((settings.cursorColor % Palette.cursor.count) + Palette.cursor.count) % Palette.cursor.count].color
        if highlights, let event = KumoroCursorFeedback.shared.sample,
           let point = Self.localPoint(event.point, screen: screenFrame, primaryHeight: primaryHeight) {
            TimelineView(.animation(paused: reduced || event.kind != .release)) { ctx in
                let fraction = min(1, max(0, (ctx.date.timeIntervalSinceReferenceDate - event.time) / 0.18))
                ZStack {
                    if blossom {
                        BlossomFace(color: color, time: 0, showsArrow: false)
                            .frame(width: 36, height: 36).opacity(0.78).offset(x: 4, y: 6)
                    } else {
                        Circle().fill(color.opacity(0.16))
                            .overlay(Circle().strokeBorder(color.opacity(0.88), lineWidth: 1.6))
                            .frame(width: 28, height: 28)
                    }
                    if event.kind == .release && !reduced {
                        Circle().stroke(color, lineWidth: 2)
                            .frame(width: 14 + 24 * fraction, height: 14 + 24 * fraction)
                            .opacity(1 - fraction)
                    }
                }
                .scaleEffect(!reduced && event.kind == .down ? 0.85 : 1)
                .opacity(!reduced && event.kind == .release ? 1 - fraction : 1)
                .position(point)
            }
            .transaction { $0.animation = nil }
            .accessibilityHidden(true)
        }
    }
}

/// The words of a bubble: plain system type, bullets and bold, on a solid shape that contrasts with the screen.
struct KumoroBubbleText: View {
    static let size: CGFloat = 18
    let text: String
    /// Over something light: black with white words. Over something dark: white with black words.
    let onLight: Bool
    /// Types itself out as it appears, the bubble growing with the words. Off for still pictures.
    var types = false
    @State private var count = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct Line: Equatable {
        var bullet: Bool
        var words: AttributedString
        var code = false
    }
    /// A long answer scrolls inside its bubble instead of covering the screen.
    static let tallest: CGFloat = 340

    static func lines(_ text: String) -> [Line] {
        var code = false
        return text.split(separator: "\n").compactMap { line in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.toggle(); return nil }
            if code { return Line(bullet: false, words: AttributedString(String(line)), code: true) }
            let t = line.trimmingCharacters(in: .whitespaces)
            let bullet = t.hasPrefix("- ") || t.hasPrefix("• ") || t.hasPrefix("* ")
            let words = bullet ? String(t.dropFirst(2)) : t.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            return Line(bullet: bullet, words: (try? AttributedString(markdown: words, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                        ?? AttributedString(words))
        }
    }

    /// A long paragraph, whichever AI wrote it, as its first sentence and a point for each of the others.
    static func tidy(_ text: String) -> String {
        guard !text.contains("```") else { return text }
        return text.components(separatedBy: "\n").map { line in
            guard line.count > 180, !line.hasPrefix("- "), !line.hasPrefix("• "), !line.hasPrefix("* ") else { return line }
            var sentences: [String] = []
            line.enumerateSubstrings(in: line.startIndex..., options: .bySentences) { part, _, _, _ in
                if let part = part?.trimmingCharacters(in: .whitespaces), !part.isEmpty { sentences.append(part) }
            }
            return sentences.count < 3 ? line : ([sentences[0]] + sentences.dropFirst().map { "- " + $0 }).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// The part of a long answer to show first, and how many lines wait behind it. Nothing is folded for one line's sake.
    static func folded(_ text: String) -> (first: String, more: Int) {
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !text.contains("```"), lines.count > 5, text.count > 220 else { return (text, 0) }
        return (lines.prefix(4).joined(separator: "\n"), lines.count - 4)
    }

    /// The first `count` letters, across lines. A line that hasn't started isn't there yet.
    static func typed(_ lines: [Line], _ count: Int) -> [Line] {
        var left = count
        return lines.compactMap { line in
            guard left > 0 else { return nil }
            let n = line.words.characters.count
            defer { left -= n }
            guard n > left else { return line }
            return Line(bullet: line.bullet, words: AttributedString(line.words[..<line.words.index(line.words.startIndex, offsetByCharacters: left)]), code: line.code)
        }
    }

    var body: some View {
        let all = Self.lines(text)
        let words = VStack(alignment: .leading, spacing: 5) {
            ForEach(Array((types && !reduceMotion ? Self.typed(all, max(1, count)) : all).enumerated()), id: \.offset) { _, line in
                if line.bullet {
                    HStack(alignment: .firstTextBaseline, spacing: 7) { Text("•"); Text(line.words) }
                } else {
                    Text(line.words).font(line.code ? .system(size: 14, design: .monospaced) : .system(size: Self.size, weight: .medium))
                }
            }
        }
        ViewThatFits(in: .vertical) {
            words.fixedSize(horizontal: false, vertical: true)
            ScrollView { words.frame(maxWidth: .infinity, alignment: .leading) }
        }
        .frame(maxHeight: Self.tallest)
        .task(id: text) {
            guard types, !reduceMotion else { return }
            // About 60 letters a second, and never more than two seconds for a long answer.
            let total = all.reduce(0) { $0 + $1.words.characters.count }
            while count < total {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                count += max(1, total / 120)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
        .font(.system(size: Self.size, weight: .medium))
        .lineSpacing(4)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(onLight ? .white : .black)
        .padding(.horizontal, 15).padding(.vertical, KumoroNoteLayout.padding)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(onLight ? Color.black : .white)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)   // on the shape only, or the words get one too
        }
    }
}

/// Chalk over your apps. A soft edge of the other tone keeps it readable on whatever is behind it.
struct KumoroChalk: View {
    let shapes: [DrawShape]
    let light: Bool
    let viewBox: CGRect
    let start: Date
    let size: CGSize

    var body: some View {
        DrawingLayer(shapes: shapes, viewBox: viewBox, start: start, size: size, style: .chalk, paper: light ? .plain : .chalkboard)
            .shadow(color: light ? .white : .black.opacity(0.85), radius: light ? 2 : 1.5)
            .shadow(color: light ? .white.opacity(0.9) : .black.opacity(0.5), radius: 5)
            .id(start)
    }
}

/// A list written straight on the app, in clean type: what's behind it fades out softly, with no box round it.
struct KumoroWriting: View {
    let note: KumoroNote

    var body: some View {
        let dark = note.tone == .darkInk
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(note.text.components(separatedBy: "\n").enumerated()), id: \.offset) { i, line in
                Text(line)
                    .font(.system(size: KumoroNoteLayout.writtenSize, weight: i == 0 ? .semibold : .regular))
                    .frame(maxWidth: .infinity, minHeight: KumoroNoteLayout.writtenLine, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(dark ? Color(white: 0.13) : .white)
        .frame(width: note.frame.width, alignment: .leading)
        .background { Rectangle().fill(dark ? Color.white.opacity(0.93) : Color(white: 0.11).opacity(0.9)).padding(-34).blur(radius: 22) }
        .accessibilityElement(children: .combine)
    }
}

/// A reply under Kumoro: long ones broken into points, with the rest behind "Show more". Click it to put it away.
struct KumoroReplyBubble: View {
    let bubble: KumoroBubble
    let session: KumoroSession
    @State private var open = false

    var body: some View {
        let text = KumoroBubbleText.tidy(bubble.text), fold = KumoroBubbleText.folded(text)
        VStack(alignment: .leading, spacing: 6) {
            Button { session.dismissBubble(bubble.id) } label: { KumoroBubbleText(text: open ? text : fold.first, onLight: bubble.onLight, types: true) }
                .buttonStyle(.plain).help("Click to dismiss")
            if fold.more > 0 {
                Button {
                    session.keepBubble(bubble.id)
                    open.toggle()
                } label: {
                    Label(open ? "Show less" : "Show \(fold.more) more", systemImage: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// One note beside what it's about: a bubble with a stroke of ink to its target. Click it to put it away.
struct KumoroInkNote: View {
    let note: KumoroNote
    let viewBox: CGRect
    let accent: Color
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var local: CGRect { note.frame.offsetBy(dx: -viewBox.minX, dy: -viewBox.minY) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let t = note.target {
                let target = t.offsetBy(dx: -viewBox.minX, dy: -viewBox.minY)
                let from = KumoroNoteLayout.lineStart(local, toward: target)
                let edge = CGPoint(x: min(max(from.x, target.minX - 6), target.maxX + 6), y: min(max(from.y, target.minY - 6), target.maxY + 6))
                KumoroInkNote.arrow(from: from, to: edge).trim(from: 0, to: shown ? 1 : 0)
                    .stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            KumoroBubbleText(text: note.text, onLight: note.tone == .darkInk, types: true)
                .frame(width: note.frame.width, alignment: .leading)
                .offset(x: local.minX, y: local.minY)
        }
        .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { shown = true } }
    }

    /// A loose curve from the note to its target with an open arrowhead.
    static func arrow(from: CGPoint, to: CGPoint) -> Path {
        var p = Path()
        let mid = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        let dx = to.x - from.x, dy = to.y - from.y
        let len = max(1, hypot(dx, dy))
        let control = CGPoint(x: mid.x - dy / len * min(40, len * 0.25), y: mid.y + dx / len * min(40, len * 0.25))
        p.move(to: from)
        p.addQuadCurve(to: to, control: control)
        let angle = atan2(to.y - control.y, to.x - control.x)
        for side in [-1.0, 1.0] {
            let a = angle + .pi + side * .pi / 6
            p.move(to: to)
            p.addLine(to: CGPoint(x: to.x + 13 * cos(a), y: to.y + 13 * sin(a)))
        }
        return p
    }
}
