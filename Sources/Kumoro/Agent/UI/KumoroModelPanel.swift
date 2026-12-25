import AppKit
import Observation
import SceneKit
import SwiftUI

/// The 3D model of the lesson being taught: what it is, where it stands, and the step it's showing. The lesson moves it
/// on with `show`; the panel only draws it and lets you turn it.
@MainActor @Observable
final class KumoroModelShow: Identifiable {
    let model: KumoroModelScene
    /// Global Quartz points, like the lesson's paper.
    let frame: CGRect
    private(set) var cue = KumoroModelCue()
    /// Counts the steps shown, so showing the same one again still puts the view back.
    private(set) var turn = 0

    init(_ model: KumoroModelScene, on sheet: CGRect, viewBox vb: CGRect = KumoroArtist.lessonViewBox) {
        self.model = model
        let r = model.region ?? vb
        let sx = sheet.width / max(1, vb.width), sy = sheet.height / max(1, vb.height)
        frame = CGRect(x: sheet.minX + (r.minX - vb.minX) * sx, y: sheet.minY + (r.minY - vb.minY) * sy, width: r.width * sx, height: r.height * sy)
    }

    /// Shows a step and says how many seconds it needs to be seen: the move, and its motion once round.
    @discardableResult
    func show(_ next: KumoroModelCue) -> Double {
        cue = next
        turn += 1
        guard !model.motion.isEmpty, next.phase?.length != 0 else { return 1.2 }
        return 0.8 + min(5, model.cycle * (next.phase?.length ?? 1))
    }

    /// For the learner's questions: what's on the sheet, so the answer can turn it.
    var questionNote: String {
        "\nA 3D model is on the sheet; its parts: \(model.parts.map(\.id).joined(separator: ", ")). To answer with it, add one line " +
            #"VIEW: {"show":["part"],"look":[yaw,pitch],"on":"part","zoom":1.8} after SAY instead of an <svg>."#
    }
}

/// Draws the model and takes drags, scrolls and pinches. The display link only runs while something moves, so a model
/// left on screen costs nothing.
@MainActor
final class KumoroModelCanvas: NSView {
    private let stage: KumoroModelStage
    private let picture = SCNView(frame: .zero)
    private let ink: InkView
    private let callouts: KumoroModelCallouts
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private var now = KumoroModelPose()
    private var goal = KumoroModelPose()
    private var clock: KumoroModelClock
    private var cue = KumoroModelCue()
    private var turn = -1
    /// The angle the lesson last asked for, for steps that don't name one and for Reset view.
    private var asked = KumoroModelView3D.home
    private var turned = false
    private var laidOut = CGSize.zero
    private(set) var reduceMotion = false
    /// Told once you've turned or zoomed the model yourself.
    var onHandled: () -> Void = {}

    /// The labels, over the picture.
    final class InkView: NSView {
        var lines: [KumoroModelInk.Line] = []
        override var isFlipped: Bool { true }
        override func draw(_ dirty: NSRect) { KumoroModelInk.draw(lines) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    init(_ model: KumoroModelScene) {
        stage = KumoroModelStage(model)
        ink = InkView(frame: .zero)
        callouts = KumoroModelCallouts(stage.rig)
        clock = KumoroModelClock(cycle: model.cycle)
        super.init(frame: .zero)
        wantsLayer = true
        picture.scene = stage.scene
        picture.pointOfView = stage.camera
        picture.backgroundColor = .clear
        picture.antialiasingMode = .multisampling4X
        picture.rendersContinuously = false
        picture.isPlaying = false
        picture.allowsCameraControl = false
        for v in [picture, ink] {
            v.autoresizingMask = [.width, .height]
            v.frame = bounds
            addSubview(v)
        }
        ink.wantsLayer = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    /// Kumoro stays in the background while it teaches, so the first drag has to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Everything on the model is handled here, not by SceneKit's own view.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    // MARK: what was circled

    /// The model on the lesson's sheet now.
    private static weak var current: KumoroModelCanvas?
    /// The labelled parts inside `area` (global points, top-left origin), what fills most of it first.
    static func parts(in area: CGRect) -> [String] {
        guard let canvas = current, let window = canvas.window, let main = NSScreen.screens.first else { return [] }
        let box = window.convertFromScreen(NSRect(x: area.minX, y: main.frame.height - area.maxY, width: area.width, height: area.height))
        return canvas.parts(inWindow: box)
    }

    func parts(inWindow box: CGRect) -> [String] {
        var seen: [String: Int] = [:]
        // The middle of the circle says more than its edge.
        for x in 1...7 { for y in 1...7 {
            let p = picture.convert(CGPoint(x: box.minX + box.width * CGFloat(x) / 8, y: box.minY + box.height * CGFloat(y) / 8), from: nil)
            guard let hit = picture.hitTest(p, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue]).first, let name = stage.part(of: hit.node) else { continue }
            seen[name, default: 0] += (3...5).contains(x) && (3...5).contains(y) ? 3 : 1
        } }
        return seen.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(2).map(\.key)
    }

    // MARK: what to show

    func show(_ next: KumoroModelCue, turn: Int, playing: Bool, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        if turn != self.turn {
            let first = self.turn < 0
            self.turn = turn
            cue = next
            if let look = next.look { asked = look }
            // A step that names no angle leaves the model the way you turned it.
            aim(keep: next.look == nil && turned)
            clock.play(next.phase)
            if first { now = goal }
        }
        if clock.playing != playing {
            clock.playing = playing
            if !playing, reduceMotion { clock.settle() }
        }
        wake()
    }

    private func aim(keep: Bool) {
        guard bounds.height > 1 else { return }
        var next = stage.rig.pose(cue, look: asked, aspect: Double(bounds.width / bounds.height))
        if keep { next.view.look = goal.view.look } else { turned = false }
        next.view.look.x = KumoroModelPose.nearest(next.view.look.x, from: now.view.look.x)
        goal = next
    }

    func resetView() {
        aim(keep: false)
        wake()
    }

    /// Turns and zooms by hand, also from VoiceOver.
    func handle(yaw: Double = 0, pitch: Double = 0, zoom: Double = 1, eased: Bool = false) {
        turned = true
        goal.view.look.x += yaw
        goal.view.look.y = min(85, max(-85, goal.view.look.y + pitch))
        goal.view.zoom = min(KumoroModelView3D.zooms.upperBound, max(KumoroModelView3D.zooms.lowerBound, goal.view.zoom * zoom))
        if !eased { now.view.look = goal.view.look; now.view.zoom = goal.view.zoom }
        onHandled()
        wake()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { resetView() }
        NSCursor.closedHand.set()
    }
    override func mouseUp(with event: NSEvent) { NSCursor.openHand.set() }
    override func mouseDragged(with event: NSEvent) { handle(yaw: -event.deltaX * 0.45, pitch: event.deltaY * 0.45) }
    override func scrollWheel(with event: NSEvent) {
        let d = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.006 : event.scrollingDeltaY * 0.06
        if d != 0 { handle(zoom: exp(Double(d))) }
    }
    override func magnify(with event: NSEvent) { handle(zoom: 1 + Double(event.magnification)) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    // MARK: time

    override func layout() {
        super.layout()
        guard bounds.size != laidOut, bounds.height > 1 else { return }
        let first = laidOut == .zero
        laidOut = bounds.size
        if turn >= 0 { aim(keep: turned); if first { now = goal } }
        wake()
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { sleep() }   // the link holds on to its target
    }
    override func viewDidMoveToWindow() {
        if window?.level == NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1) { Self.current = self }
        super.viewDidMoveToWindow()
        if window != nil { wake() }
    }

    private func wake() {
        guard window != nil, link == nil else { return }
        last = nil
        let l = displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }
    private func sleep() { link?.invalidate(); link = nil }

    @objc private func tick(_ l: CADisplayLink) {
        // After a hitch, carry on from here instead of jumping.
        let seconds = min(0.1, last.map { l.timestamp - $0 } ?? 1.0 / 60)
        last = l.timestamp
        if !step(seconds) { sleep() }
    }

    /// One frame. False when nothing is left to move.
    @discardableResult
    func step(_ seconds: Double) -> Bool {
        guard bounds.height > 1, turn >= 0 else { return false }
        var moving = false
        if reduceMotion { now = goal } else { moving = now.ease(to: goal, seconds: seconds) }
        clock.advance(seconds)
        stage.apply(now, phase: clock.phase)
        let drawn = callouts.lines(now, goal: goal, phase: clock.phase, in: bounds.size, seconds: reduceMotion ? 10 : seconds)
        ink.lines = drawn.lines
        ink.needsDisplay = true
        return moving || drawn.moving || !(clock.still || stage.rig.scene.motion.isEmpty && !stage.rig.scene.hasFlow)
    }
}

private struct KumoroModelCanvasView: NSViewRepresentable {
    let show: KumoroModelShow
    let playing: Bool
    let reduceMotion: Bool
    let hands: KumoroModelHands
    let onHandled: () -> Void

    func makeNSView(context: Context) -> KumoroModelCanvas {
        let v = KumoroModelCanvas(show.model)
        hands.canvas = v
        return v
    }
    func updateNSView(_ v: KumoroModelCanvas, context: Context) {
        v.onHandled = onHandled
        v.show(show.cue, turn: show.turn, playing: playing, reduceMotion: reduceMotion)
    }
}

/// Lets the buttons reach the canvas.
@MainActor private final class KumoroModelHands { weak var canvas: KumoroModelCanvas? }

/// The model on its paper: title, note, and a few small controls. Back, Next and the rest stay under the orb, with the
/// other lesson controls.
struct KumoroModelPanelView: View {
    let show: KumoroModelShow
    let onClose: () -> Void
    @State private var hands = KumoroModelHands()
    @State private var paused: Bool?
    @State private var handled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Motion is off to begin with under Reduce Motion; pressing Play is asking for it.
    private var playing: Bool { !(paused ?? reduceMotion) }
    private var moves: Bool { !show.model.motion.isEmpty || show.model.hasFlow }

    var body: some View {
        ZStack {
            KumoroModelCanvasView(show: show, playing: playing, reduceMotion: reduceMotion, hands: hands) {
                if !handled { handled = true }
            }
            .accessibilityElement()
            .accessibilityLabel("3D model\(show.model.title.isEmpty ? "" : ": \(show.model.title)")")
            .accessibilityValue(show.cue.note ?? named)
            .accessibilityHint("Drag to turn, scroll to zoom")
            .accessibilityAction(named: "Turn left") { hands.canvas?.handle(yaw: 30, eased: true) }
            .accessibilityAction(named: "Turn right") { hands.canvas?.handle(yaw: -30, eased: true) }
            .accessibilityAction(named: "Zoom in") { hands.canvas?.handle(zoom: 1.3, eased: true) }
            .accessibilityAction(named: "Zoom out") { hands.canvas?.handle(zoom: 1 / 1.3, eased: true) }
            .accessibilityAction(named: "Reset view") { hands.canvas?.resetView() }
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    if !show.model.title.isEmpty { note(show.model.title, size: 25) }
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).frame(width: 14, height: 14) }
                        .help("Put the model away").accessibilityLabel("Put the model away")
                }
                Spacer()
                HStack(alignment: .bottom) {
                    Group {
                        if !handled { note("Drag to turn, scroll to zoom", size: 15).opacity(0.75) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if let text = show.cue.note { note(text, size: 21).id(text).transition(.opacity) }
                    HStack(spacing: 8) {
                        if moves {
                            Button { paused = playing } label: { Label(playing ? "Hold still" : "Play", systemImage: playing ? "pause.fill" : "play.fill") }
                        }
                        Button { hands.canvas?.resetView() } label: { Label("Reset view", systemImage: "arrow.counterclockwise") }
                    }.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .controlSize(.small)
            .padding(14)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: show.cue.note)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: handled)
        .environment(\.colorScheme, .light)   // it sits on paper whatever the Mac's appearance
    }

    private var named: String {
        show.cue.show.compactMap { id in show.model.index(id).flatMap { show.model.parts[$0].label } }.joined(separator: ", ")
    }

    /// A slip of paper with handwriting, so the words read on any lesson paper.
    private func note(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(InkStroke.handFont.map { .custom($0, size: size) } ?? .system(size: size * 0.9, weight: .medium, design: .rounded))
            .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.12))
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(Color(red: 1, green: 0.992, blue: 0.965).opacity(0.94), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.black.opacity(0.14)))
            .fixedSize()
            .allowsHitTesting(false)
    }
}

extension KumoroModelScene {
    var hasFlow: Bool { parts.contains { if case .flow = $0.shape { true } else { false } } }
}

/// Puts the lesson's model over its paper. The ordinary overlay lets every click through; a model has to be turned, so it
/// gets a small panel of its own, exactly as big as its place on the sheet. It never takes the keyboard.
@MainActor
final class KumoroModelPanelController {
    private var panel: NSPanel?
    private var watching = false
    private var showing: ObjectIdentifier?

    private final class Host<V: View>: NSHostingView<V> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    func show() {
        guard !watching else { return }
        watching = true
        follow()
    }

    func hide() {
        watching = false
        place(nil)
    }

    /// The model comes and goes with the lesson's paper.
    private func follow() {
        guard watching else { return }
        let model = withObservationTracking { KumoroSession.shared.ink.model } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        place(model)
    }

    private func place(_ model: KumoroModelShow?) {
        guard model.map(ObjectIdentifier.init) != showing else { return }
        showing = model.map(ObjectIdentifier.init)
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        guard let model else { return }
        let height = NSScreen.screens.first?.frame.height ?? 0
        let f = NSRect(x: model.frame.minX, y: height - model.frame.maxY, width: model.frame.width, height: model.frame.height)
        let p = NSPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        // Not quite clear: a fully clear window lets clicks through, and the empty paper has to take drags too.
        p.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.02)
        p.hasShadow = false
        p.ignoresMouseEvents = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)   // just over the paper
        KumoroCaptureVisibility.manage(p)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.setAccessibilityLabel("Kumoro 3D model")
        let host = Host(rootView: KumoroModelPanelView(show: model) {
            let s = KumoroSession.shared
            if s.lessonLive != nil { s.submit("stop the lesson") }
            s.clearMarks()
        })
        host.sizingOptions = []
        p.contentView = host
        panel = p
        p.orderFrontRegardless()
    }
}
