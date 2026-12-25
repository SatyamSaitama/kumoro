import AppKit
import SwiftUI

@MainActor @Observable
final class GuideModel {
    var result: GuideResult?
    var shownAt = Date()
    var progress: CGFloat = 0
}

/// Click-through layer that draws the model's marks on a display. Any click anywhere clears marks; a drawing stays
/// (like ink on a whiteboard) until you clear it — Esc, or “clear the drawing”.
@MainActor
final class GuideOverlayController {
    private let model = GuideModel()
    private var panel: NSPanel?
    private var clickMonitor: Any?
    private var hideWork: DispatchWorkItem?

    func show(on screen: NSScreen, result: GuideResult, seconds: Int) {
        if panel == nil {
            let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            // Above open menus: a walkthrough's next step is often an item inside the menu that just opened.
            p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.contentView = NSHostingView(rootView: GuideOverlayView(model: model))
            panel = p
        }
        panel?.sharingType = AppState.shared.settings.showInScreenRecordings ? .readOnly : .none
        panel?.setFrame(screen.frame, display: false)
        model.result = result
        model.shownAt = Date()
        model.progress = 0
        panel?.orderFrontRegardless()
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduce ? nil : .spring(response: 0.55, dampingFraction: 0.82)) { model.progress = 1 }

        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard self?.showingDrawing != true else { return }   // drawings stay through clicks
                    AppState.shared.clearGuide()
                }
            }
        }
        scheduleHide(seconds)
    }

    private var showingDrawing: Bool { !(model.result?.drawing.isEmpty ?? true) }

    /// Marks fade after a while; a drawing never does on its own.
    private func scheduleHide(_ seconds: Int) {
        hideWork?.cancel()
        guard !showingDrawing else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: work)
    }

    /// Streamed drawings: swap in the strokes so far without restarting the ones already drawn.
    func update(on screen: NSScreen, result: GuideResult, since start: Date, seconds: Int) {
        guard panel?.isVisible == true, model.result != nil else {
            show(on: screen, result: result, seconds: seconds)
            model.shownAt = start
            return
        }
        model.result = result
        scheduleHide(seconds)
    }

    func hide() {
        hideWork?.cancel()
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        guard panel?.isVisible == true else { return }
        withAnimation(.easeOut(duration: 0.2)) { model.progress = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            self?.panel?.orderOut(nil)
            self?.model.result = nil
        }
    }
}

struct GuideOverlayView: View {
    @Bindable var model: GuideModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var accent: Color { Palette.cursor[AppState.shared.settings.cursorColor % Palette.cursor.count].color }
    private var line: CGFloat { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 5 : 3.5 }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let r = model.result, !r.drawing.isEmpty {
                    DrawingLayer(shapes: r.drawing, viewBox: r.viewBox, start: model.shownAt, size: geo.size, style: AppState.shared.settings.drawingStyle)
                }
                if let r = model.result {
                    ForEach(Array(r.marks.enumerated()), id: \.element.id) { i, m in
                        mark(m, in: geo.size, index: i)
                    }
                    if let first = r.marks.first, !r.say.isEmpty {
                        callout(r.say, near: frame(first.rect, geo.size), in: geo.size)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.result?.say ?? "")
    }

    private func frame(_ r: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: r.minX * size.width, y: r.minY * size.height, width: r.width * size.width, height: r.height * size.height)
    }

    @ViewBuilder
    private func mark(_ m: GuideMark, in size: CGSize, index i: Int) -> some View {
        let f = frame(m.rect, size)
        // Staggered, trimmed strokes so marks feel "drawn" rather than popped in.
        // The stagger shrinks with the number of marks so every one of them finishes drawing, however many there are.
        let n = CGFloat(model.result?.marks.count ?? 1)
        let p = max(0, min(1, model.progress * 1.4 - CGFloat(i) * min(0.18, 0.4 / max(1, n - 1))))
        Group {
            switch m.kind {
            case .circle:
                Ellipse().trim(from: 0, to: p)
                    .stroke(accent, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .frame(width: f.width + 36, height: f.height + 28)
                    .position(x: f.midX, y: f.midY)
                    .shadow(color: accent.opacity(0.5), radius: 6)
            case .highlight:
                RoundedRectangle(cornerRadius: 8)
                    .fill(accent.opacity(0.18 * p))
                    .overlay(RoundedRectangle(cornerRadius: 8).trim(from: 0, to: p).stroke(accent, lineWidth: line - 1))
                    .frame(width: f.width + min(16, f.height), height: f.height + min(12, f.height * 0.6))   // snug around single words
                    .position(x: f.midX, y: f.midY)
            case .underline:
                Path { path in
                    path.move(to: CGPoint(x: f.minX - 4, y: f.maxY + 5))
                    path.addQuadCurve(to: CGPoint(x: f.maxX + 4, y: f.maxY + 4), control: CGPoint(x: f.midX, y: f.maxY + 10))
                }
                .trim(from: 0, to: p)
                .stroke(accent, style: StrokeStyle(lineWidth: line, lineCap: .round))
            case .arrow:
                ArrowShape(to: CGPoint(x: f.minX - 6, y: f.midY), from: CGPoint(x: f.minX - 120, y: f.midY + 70))
                    .trim(from: 0, to: p)
                    .stroke(accent, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            case .point:
                ZStack {
                    Circle().stroke(accent.opacity(0.35), lineWidth: 2).frame(width: 54 * p + 10, height: 54 * p + 10)
                    Circle().fill(accent).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2))
                }
                .position(x: f.midX, y: f.midY)
                .scaleEffect(reduceMotion ? 1 : 0.6 + 0.4 * p, anchor: .center)
            }
        }
        .opacity(p > 0 ? 1 : 0)
        if let label = m.label {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(accent, in: Capsule())
                .foregroundStyle(.white)
                .shadow(radius: 4)
                .position(x: min(max(f.midX, 80), size.width - 80), y: f.minY > 50 ? f.minY - 24 : f.maxY + 26)
                .opacity(Double(p))
        }
    }

    private func callout(_ text: String, near f: CGRect, in size: CGSize) -> some View {
        let below = f.maxY + 140 < size.height
        let y = below ? f.maxY + 70 : f.minY - 70
        return HStack(alignment: .top, spacing: 8) {
            KumoroEye(size: 18)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: 340, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(0.5)))
        .shadow(radius: 10)
        .position(x: min(max(f.midX, 190), size.width - 190), y: min(max(y, 60), size.height - 60))
        .opacity(Double(model.progress))
        .offset(y: reduceMotion ? 0 : (1 - model.progress) * 12)
    }
}

struct ArrowShape: Shape {
    var to: CGPoint
    var from: CGPoint
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: from)
        p.addQuadCurve(to: to, control: CGPoint(x: from.x + 20, y: to.y))
        let angle = atan2(to.y - (to.y), to.x - (from.x + 20))
        for side in [-1.0, 1.0] {
            let a = angle + .pi + side * .pi / 7
            p.move(to: to)
            p.addLine(to: CGPoint(x: to.x + 14 * cos(a), y: to.y + 14 * sin(a)))
        }
        return p
    }
}


/// Animates a drawing stroke by stroke, like a pen on a whiteboard. Fills and text appear as their turn comes.
struct DrawingLayer: View {
    let shapes: [DrawShape]
    let viewBox: CGRect
    let start: Date
    let size: CGSize
    var style: DrawingStyle = .signature
    /// The sheet under the drawing, or nil when it's straight over your apps.
    var paper: KumoroPaper? = nil
    @State var cache = InkCache()
    /// Once every stroke is down, the timeline stops: a finished drawing costs nothing to keep on screen.
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    private var schedule: (windows: [(Double, Double)], total: Double) {
        // Streamed: each stroke starts when it arrived (or when the one before it finished).
        if !shapes.isEmpty, shapes.allSatisfy({ $0.at != nil }) {
            let windows = shapes.map { s in (s.at!, s.at! + (reduceMotion ? 0.001 : DrawShape.strokeDuration(s.length))) }
            return (windows, windows.last?.1 ?? 0)
        }
        let lengths = shapes.map { Double($0.length) }
        let sum = max(1, lengths.reduce(0, +))
        let total = reduceMotion ? 0.01 : min(8, max(1.8, sum / 1100))
        var t = 0.0
        let windows = lengths.map { l -> (Double, Double) in
            let d = total * l / sum
            defer { t += d }
            return (t, t + d)
        }
        return (windows, total)
    }

    var body: some View {
        let sched = schedule
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || settled)) { ctx in
            let elapsed = ctx.date.timeIntervalSince(start)
            let sx = size.width / max(1, viewBox.width), sy = size.height / max(1, viewBox.height)
            let transform = CGAffineTransform(translationX: -viewBox.minX, y: -viewBox.minY).concatenating(CGAffineTransform(scaleX: sx, y: sy))
            Canvas { g, _ in
                if style == .signature {
                    drawSignature(&g, elapsed: elapsed, windows: sched.windows, transform: transform, scale: min(sx, sy))
                    return
                }
                if style == .studio {
                    drawStudio(&g, elapsed: elapsed, windows: sched.windows, transform: transform, scale: min(sx, sy))
                    return
                }
                if style.isDry {
                    drawDryMedia(&g, elapsed: elapsed, windows: sched.windows, transform: transform, scale: min(sx, sy))
                    return
                }
                if style == .sketchbook {
                    drawSketchbook(&g, elapsed: elapsed, windows: sched.windows, transform: transform, scale: min(sx, sy))
                    return
                }
                for (i, shape) in shapes.enumerated() {
                    let (a, b) = sched.windows[i]
                    let p = reduceMotion ? 1 : max(0, min(1, (elapsed - a) / max(0.001, b - a)))
                    guard p > 0 else { continue }
                    if let text = shape.text {
                        var pt = shape.textPoint.applying(transform)
                        let fontSize = shape.fontSize * min(sx, sy)
                        // Keep labels on screen: shift left/down if they'd run off an edge (anchored start, middle or end).
                        let estWidth = CGFloat(text.count) * fontSize * 0.58
                        let left = pt.x - estWidth * (shape.anchor == 1 ? 0.5 : shape.anchor == 2 ? 1 : 0)
                        pt.x += min(max(8, left), size.width - estWidth - 8) - left
                        pt.y = min(max(fontSize + 4, pt.y), size.height - 4)
                        g.opacity = p
                        let anchor: UnitPoint = shape.anchor == 1 ? .bottom : shape.anchor == 2 ? .bottomTrailing : .bottomLeading
                        let label = Text(text).font(.system(size: fontSize, weight: shape.bold ? .semibold : .regular, design: .rounded))
                        // On a sheet the words are already fitted to it; a shadow would only blur them.
                        if paper == nil { g.draw(label.foregroundColor(.black.opacity(0.55)), at: CGPoint(x: pt.x + 1.5, y: pt.y + 1.5), anchor: anchor) }
                        g.draw(label.foregroundColor(shape.fill?.opacity(1) ?? .white), at: pt, anchor: anchor)
                        g.opacity = 1
                        continue
                    }
                    let path = shape.path.applying(transform)
                    if let fill = shape.fill, p >= 1 {
                        g.fill(path, with: .color(fill), style: shape.fillStyle)
                    }
                    if let stroke = shape.stroke {
                        let w = max(1.5, shape.width * min(sx, sy))
                        let trimmed = path.trimmedPath(from: 0, to: p)
                        let dash = shape.dash.map { $0 * min(sx, sy) }
                        g.stroke(trimmed, with: .color(.black.opacity(0.25)), style: StrokeStyle(lineWidth: w + 2, lineCap: .round, lineJoin: .round, dash: dash))
                        g.stroke(trimmed, with: .color(stroke), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round, dash: dash))
                    }
                }
            }
            .allowsHitTesting(false)
        }
        // Streamed drawings grow: restart the countdown whenever strokes arrive. The tail covers the pen lifting
        // and fills fading in.
        .task(id: "\(start.timeIntervalSinceReferenceDate)-\(shapes.count)") {
            settled = false
            let left = sched.total + 1.2 - Date().timeIntervalSince(start)
            if left > 0 { try? await Task.sleep(for: .milliseconds(Int(left * 1000))) }
            if !Task.isCancelled { settled = true }
        }
    }
}
