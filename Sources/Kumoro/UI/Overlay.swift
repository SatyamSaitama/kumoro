import AppKit
import SwiftUI

enum OverlayMode: String, CaseIterable, Identifiable {
    case none, point, highlight, draw
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "Pass-through"
        case .point: "Point"
        case .highlight: "Highlight"
        case .draw: "Draw"
        }
    }
    var symbol: String {
        switch self {
        case .none: "cursorarrow"
        case .point: "hand.point.up.left"
        case .highlight: "rectangle.dashed"
        case .draw: "scribble"
        }
    }
}

@MainActor @Observable
final class OverlayModel {
    var mode: OverlayMode = .none
    var strokes: [[CGPoint]] = []
    var highlights: [CGRect] = []
    var points: [CGPoint] = []
    var current: [CGPoint] = []
    var dragStart: CGPoint?
    var isEmpty: Bool { strokes.isEmpty && highlights.isEmpty && points.isEmpty }
    func clear() { strokes = []; highlights = []; points = []; current = []; dragStart = nil }
}

/// Temporary annotation layer on top of the screen. It never touches the apps underneath,
/// is click-through unless a mode is active, and nothing is saved when it closes.
@MainActor
final class OverlayController {
    let model = OverlayModel()
    private var canvas: KeyablePanel?
    private var toolbar: KeyablePanel?
    private var screen: NSScreen?

    var isVisible: Bool { canvas?.isVisible == true }

    func show() {
        let s = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        screen = s
        if canvas == nil {
            let c = KeyablePanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            c.level = .floating
            c.isOpaque = false
            c.backgroundColor = .clear
            c.hasShadow = false
            c.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            c.onCancel = { [weak self] in self?.close() }
            c.contentView = NSHostingView(rootView: OverlayCanvasView(model: model))
            canvas = c

            let t = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 44), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            t.level = .popUpMenu
            t.isOpaque = false
            t.backgroundColor = .clear
            t.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            t.onCancel = { [weak self] in self?.close() }
            t.contentView = NSHostingView(rootView: OverlayToolbarView(model: model, controller: self))
            toolbar = t
        }
        canvas?.setFrame(s.frame, display: true)
        toolbar?.setFrameOrigin(NSPoint(x: s.frame.midX - 260, y: s.visibleFrame.minY + 24))
        setMode(.draw)
        canvas?.orderFrontRegardless()
        toolbar?.orderFrontRegardless()
        toolbar?.makeKey()
    }

    func setMode(_ m: OverlayMode) {
        model.mode = m
        canvas?.ignoresMouseEvents = (m == .none)
    }

    func close() {
        model.clear()
        model.mode = .none
        canvas?.orderOut(nil)
        toolbar?.orderOut(nil)
    }

}

struct OverlayCanvasView: View {
    @Bindable var model: OverlayModel
    private var highContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    private var line: CGFloat { highContrast ? 6 : 4 }
    private let ink = Color(red: 1.0, green: 0.27, blue: 0.42)

    var body: some View {
        ZStack {
            // A near-transparent fill so the view receives drags while a mode is active.
            Color.black.opacity(model.mode == .none ? 0 : 0.02)
            Canvas { ctx, _ in
                for s in model.strokes + [model.current] where s.count > 1 {
                    var p = Path(); p.addLines(s)
                    ctx.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
                }
                for r in model.highlights + (liveRect.map { [$0] } ?? []) {
                    ctx.fill(Path(roundedRect: r, cornerRadius: 6), with: .color(Color.yellow.opacity(0.22)))
                    ctx.stroke(Path(roundedRect: r, cornerRadius: 6), with: .color(.yellow), lineWidth: line - 1)
                }
                for pt in model.points {
                    let ring = CGRect(x: pt.x - 22, y: pt.y - 22, width: 44, height: 44)
                    ctx.stroke(Path(ellipseIn: ring), with: .color(ink), lineWidth: line)
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10)), with: .color(ink))
                }
            }
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                switch model.mode {
                case .draw: model.current.append(v.location)
                case .highlight: model.dragStart = v.startLocation; model.current = [v.location]
                default: break
                }
            }
            .onEnded { v in
                switch model.mode {
                case .draw: model.strokes.append(model.current)
                case .highlight: if let r = liveRect, r.width > 4 { model.highlights.append(r) }
                case .point: model.points.append(v.location)
                case .none: break
                }
                model.current = []
                model.dragStart = nil
            })
        .ignoresSafeArea()
        .accessibilityLabel("Annotation layer, \(model.mode.title) mode")
    }

    private var liveRect: CGRect? {
        guard model.mode == .highlight, let a = model.dragStart, let b = model.current.last else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

struct OverlayToolbarView: View {
    @Bindable var model: OverlayModel
    let controller: OverlayController

    var body: some View {
        HStack(spacing: 4) {
            ForEach(OverlayMode.allCases) { m in
                Button { controller.setMode(m) } label: {
                    Label(m.title, systemImage: m.symbol).labelStyle(.iconOnly).frame(width: 30, height: 26)
                }
                .buttonStyle(.plain)
                .background(model.mode == m ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .help(m == .none ? "Pass-through: click the apps underneath" : m.title)
                .accessibilityLabel(m == .none ? "Pass-through mode" : "\(m.title) mode")
                .accessibilityAddTraits(model.mode == m ? .isSelected : [])
            }
            Divider().frame(height: 20)
            Button("Clear") { model.clear() }.disabled(model.isEmpty)
                .help("Capture this display with your annotations and attach it to the composer")
            Button { controller.close() } label: { Label("Done", systemImage: "xmark") }
                .keyboardShortcut(.cancelAction)
                .help("Close the overlay and discard annotations (Esc)")
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator))
    }
}
