import AppKit
import SwiftUI

/// The voices offered by name. Every other Kokoro voice stays in Settings.
struct KumoroSpeakingVoice: Identifiable, Equatable {
    let id: String
    let name: String
    static let all = [Self(id: "af_sarah", name: "Sarah"), Self(id: "af_heart", name: "Heart"), Self(id: "am_michael", name: "Michael"),
                      Self(id: "bf_emma", name: "Emma (UK)"), Self(id: "bm_george", name: "George (UK)")]
    static func current(_ saved: String) -> Self { all.first { $0.id == saved } ?? all[0] }
}

/// The quick tour: a small question, then three screens of short silent animations. Nothing is opened, asked or drawn on
/// your real screen.
struct KumoroTourView: View {
    enum Page: Int, CaseIterable { case ask, use, teach, screen }
    static let size = CGSize(width: 900, height: 460)
    @State private var page: Page
    var onClose: () -> Void

    init(page: Page = .ask, onClose: @escaping () -> Void) {
        _page = State(initialValue: page)
        self.onClose = onClose
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 18) {
            switch page {
            case .ask: ask
            case .use:
                card("I can use your computer", "Ask in your own words. I click and type like you do.", width: 500) { KumoroTourSheet() }
            case .teach:
                card("I can teach you anything", "I draw it step by step. Ask me in the middle.") { KumoroTourLesson() }
                card("Even in 3D", "Drag it to look around.") { KumoroTourModel() }
            case .screen:
                card("I can draw on your screen", "To show you exactly where to look.") { KumoroTourMarks() }
                card("Just call me", "Press the keys in any app. Talk or type.") { KumoroTourTalk() }
            }
            if page != .ask { buttons }
        }
        .id(page)
        .transition(.opacity)
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(.easeInOut(duration: 0.2), value: page)
    }

    private var ask: some View {
        VStack(spacing: 16) {
            KumoroOrb(phase: .ready, size: 44).frame(width: 52, height: 52)
            VStack(spacing: 4) {
                Text("Take a quick tour?").font(.title3.weight(.semibold))
                Text("Three short screens.").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("Not now", action: onClose).keyboardShortcut(.cancelAction)
                Button("Start") { page = .use }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(26).frame(width: 300).modifier(KumoroTourCard())
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            if page != .screen { Button("Skip", action: onClose).buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction) }
            Button(page == .screen ? "Done" : "Next") {
                if let next = Page(rawValue: page.rawValue + 1) { page = next } else { onClose() }
            }
            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }
        .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func card(_ title: String, _ detail: String, width: CGFloat = 356, @ViewBuilder picture: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            picture().frame(width: width - 28, height: 230).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .padding(14).frame(width: width, alignment: .leading).modifier(KumoroTourCard())
    }
}

private struct KumoroTourCard: ViewModifier {
    func body(content: Content) -> some View {
        content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
    }
}

/// Runs a short clip over and over; with Reduce Motion it stands still on its last moment.
private struct KumoroTourClip<V: View>: View {
    let length: Double
    @ViewBuilder let frame: (Double) -> V
    @State private var began = Date.timeIntervalSinceReferenceDate
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduced)) { ctx in
            frame(reduced ? length - 0.01 : (ctx.date.timeIntervalSinceReferenceDate - began).truncatingRemainder(dividingBy: length))
        }
    }
}

/// 1. Kumoro's cursor opens a sheet, adds it up and draws the chart.
struct KumoroTourSheet: View {
    static let rows = [("Rent", 2400), ("Food", 3250), ("Travel", 2800)]
    static let formula = "=SUM(B2:B4)"
    /// When it arrives where. A press happens on arrival, except at the start.
    static let path: [(at: Double, to: CGPoint)] = [(0, CGPoint(x: 400, y: 200)), (1.1, CGPoint(x: 176, y: 20)), (2.4, CGPoint(x: 190, y: 172)),
                                                   (5.2, CGPoint(x: 404, y: 54)), (6.2, CGPoint(x: 430, y: 196))]

    static func cursor(_ t: Double) -> CGPoint {
        guard let i = path.lastIndex(where: { $0.at <= t }), i + 1 < path.count else { return path.last!.to }
        let a = path[i], b = path[i + 1], start = max(a.at, b.at - 0.8), u = min(1, max(0, (t - start) / (b.at - start))), e = u * u * (3 - 2 * u)
        return CGPoint(x: a.to.x + (b.to.x - a.to.x) * e, y: a.to.y + (b.to.y - a.to.y) * e)
    }

    var body: some View {
        KumoroTourClip(length: 9) { t in
            let open = t > 1.15, chart = min(1, max(0, (t - 5.3) / 0.7))
            ZStack(alignment: .topLeading) {
                Color(white: 0.97)
                HStack(spacing: 4) {
                    tab("Mail", on: !open)
                    tab("Budget.xlsx", on: open)
                }
                .padding(.leading, 12).padding(.top, 8)
                Rectangle().fill(.white).frame(height: 194).offset(y: 36)
                if open { sheet(t, chart) } else { mail }
                ForEach(Self.path.indices.dropFirst().dropLast(), id: \.self) { i in
                    let u = (t - Self.path[i].at) / 0.4
                    if u >= 0, u < 1 {
                        Circle().strokeBorder(Color.accentColor.opacity(1 - u), lineWidth: 2).frame(width: 10 + 26 * u, height: 10 + 26 * u).position(Self.path[i].to)
                    }
                }
                let p = Self.cursor(t)
                KumoroCursorArt(flight: KumoroFlight(start: p, end: p, began: 0, returning: false, launchFraction: 1), now: 0, settled: true,
                                 bounds: CGRect(x: 0, y: 0, width: 472, height: 230))
            }
            .environment(\.colorScheme, .light)
        }
    }

    private func tab(_ name: String, on: Bool) -> some View {
        Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(on ? .black : .gray)
            .frame(width: 108, height: 28).background(on ? .white : .clear, in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
    }

    private var mail: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(0..<4, id: \.self) { i in
                HStack(spacing: 10) {
                    Circle().fill(Color(white: 0.88)).frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 5) {
                        Capsule().fill(Color(white: 0.82)).frame(width: 120 + CGFloat(i % 2) * 50, height: 6)
                        Capsule().fill(Color(white: 0.91)).frame(width: 330 - CGFloat(i) * 24, height: 6)
                    }
                }
            }
        }
        .offset(x: 22, y: 56)
    }

    private func sheet(_ t: Double, _ chart: Double) -> some View {
        let typed = String(Self.formula.prefix(Int(max(0, (t - 2.6) * 11))))
        return ZStack(alignment: .topLeading) {
            ForEach(0..<5, id: \.self) { row in line(row, t, typed: typed) }
            Text("Chart").font(.system(size: 11, weight: .medium)).foregroundStyle(.white).frame(width: 60, height: 22)
                .background(Color.green.opacity(0.85), in: RoundedRectangle(cornerRadius: 6)).offset(x: 372, y: 43)
            bars(chart).frame(width: 140, height: 110, alignment: .bottom).offset(x: 298, y: 82)
        }
    }

    private func line(_ row: Int, _ t: Double, typed: String) -> some View {
        let edge = row == 0 || row == 4
        let total = Self.rows.reduce(0) { $0 + $1.1 }
        let name: String, value: String
        switch row {
        case 0: name = "Item"; value = "Cost"
        case 4: name = "Total"; value = t > 4 ? total.formatted() : typed
        default: name = Self.rows[row - 1].0; value = Self.rows[row - 1].1.formatted()
        }
        return HStack(spacing: 0) {
            cell(name, bold: edge, picked: false)
            cell(value, bold: edge, picked: row == 4 && t > 2.45)
        }
        .offset(x: 20, y: 52 + CGFloat(row) * 28)
    }

    private func bars(_ chart: Double) -> some View {
        let colors: [Color] = [.blue, .orange, .green]
        return HStack(alignment: .bottom, spacing: 14) {
            ForEach(Self.rows.indices, id: \.self) { i in
                let height: Double = Double(Self.rows[i].1) / 3250 * 100 * chart
                RoundedRectangle(cornerRadius: 4).fill(colors[i].opacity(0.8)).frame(width: 30, height: CGFloat(height))
            }
        }
    }

    private func cell(_ text: String, bold: Bool, picked: Bool) -> some View {
        Text(text).font(.system(size: 12, weight: bold ? .semibold : .regular, design: .rounded)).foregroundStyle(.black).lineLimit(1)
            .padding(.horizontal, 8).frame(width: 118, height: 28, alignment: .leading)
            .overlay(Rectangle().strokeBorder(picked ? Color.green : Color(white: 0.87), lineWidth: picked ? 2 : 0.5))
    }
}

/// Real ink on a small stage, drawn once.
private struct KumoroTourInk: View {
    let svg: String
    let size: CGSize
    let style: DrawingStyle
    let paper: KumoroPaper?
    @State private var start = Date()
    @State private var shapes: [DrawShape] = []

    var body: some View {
        DrawingLayer(shapes: shapes, viewBox: CGRect(origin: .zero, size: size), start: start, size: size, style: style, paper: paper)
            .onAppear {
                shapes = KumoroInkBuilder.sketch(svg, frame: CGRect(origin: .zero, size: size), pictureSize: size, color: KumoroInkBuilder.accent)
                if style == .chalk { for i in shapes.indices { shapes[i].bare = true } }
                start = Date().addingTimeInterval(0.5)
            }
    }
}

/// 2. A drawn lesson, and a question in the middle of it.
struct KumoroTourLesson: View {
    static let size = CGSize(width: 328, height: 230)
    static let drawing = """
    <svg viewBox="0 0 328 230">
    <path d="M40 60 L40 170 L160 170 Z" fill="#a5d8ff" stroke="#1971c2" stroke-width="3"/>
    <path d="M40 154 L56 154 L56 170" fill="none" stroke="#1971c2" stroke-width="2"/>
    <text x="16" y="122" font-size="19" fill="#f08c00">a</text>
    <text x="92" y="196" font-size="19" fill="#2f9e44">b</text>
    <text x="108" y="104" font-size="19" fill="#9c36b5">c</text>
    </svg>
    """
    @State private var shown = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 1, green: 0.992, blue: 0.965)
            KumoroTourInk(svg: Self.drawing, size: Self.size, style: .sketchbook, paper: .plain)
            VStack(alignment: .trailing, spacing: 8) {
                if shown > 0 { bubble("What is c?", mine: true) }
                if shown > 1 { bubble("The longest side.\na² + b² = c²", mine: false) }
            }
            .frame(width: 130, alignment: .trailing).offset(x: 186, y: 60)
        }
        .environment(\.colorScheme, .light)
        .task {
            for i in 1...2 {
                try? await Task.sleep(for: .seconds(i == 1 ? 3 : 1.1))
                withAnimation(.spring(duration: 0.3)) { shown = i }
            }
        }
    }

    private func bubble(_ text: String, mine: Bool) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(mine ? .white : .black)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(mine ? Color.accentColor : Color(white: 0.92), in: RoundedRectangle(cornerRadius: 12))
            .fixedSize().transition(.scale(scale: 0.8, anchor: .bottomTrailing).combined(with: .opacity))
    }
}

/// 2. The built-in heart, turning. The same view lessons use, without the names on it.
struct KumoroTourModel: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduced

    static let heart: KumoroModelScene? = {
        guard var scene = KumoroReadyModel.named("heart") else { return nil }
        for i in scene.parts.indices { scene.parts[i].label = nil }
        return scene
    }()

    final class Turner { var task: Task<Void, Never>?; deinit { task?.cancel() } }
    func makeCoordinator() -> Turner { Turner() }

    func makeNSView(context: Context) -> NSView {
        guard let heart = Self.heart else { return NSView() }
        let view = KumoroModelCanvas(heart), reduced = reduced
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0.992, blue: 0.965, alpha: 1).cgColor
        context.coordinator.task = Task { @MainActor [weak view] in
            var turn = 0
            while !Task.isCancelled, let view {
                view.show(KumoroModelCue(look: SIMD2(turn % 2 == 0 ? -32 : 32, 12), zoom: 1), turn: turn, playing: !reduced, reduceMotion: reduced)
                if reduced { return }
                turn += 1
                try? await Task.sleep(for: .seconds(2.6))
            }
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// 3. Chalk marks on a dimmed app, with the one button that matters lit up.
struct KumoroTourMarks: View {
    static let size = CGSize(width: 328, height: 230)
    static let drawing = """
    <svg viewBox="0 0 328 230">
    <path d="M256 180 C262 150 74 146 68 182 C64 216 262 220 260 182" fill="none" stroke="#ffffff" stroke-width="3"/>
    <path d="M250 172 C230 148 78 154 74 186 C74 210 250 214 264 178" fill="none" stroke="#ffffff" stroke-width="2.5"/>
    <path d="M166 68 Q 118 88 126 142 M113 128 L126 143 L138 126" fill="none" stroke="#ffffff" stroke-width="3"/>
    <text x="232" y="66" font-size="30" text-anchor="middle" fill="#ffffff">Click here!</text>
    <path d="M182 80 Q 236 86 284 76" fill="none" stroke="#ffffff" stroke-width="2.5"/>
    <path d="M226 108 L234 92 L240 109 L224 98 L243 97 Z" fill="none" stroke="#ffffff" stroke-width="1.8"/>
    </svg>
    """

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 0.31, green: 0.36, blue: 0.41)
            Group {
                Capsule().frame(width: 74, height: 8).offset(x: 18, y: 18)
                Circle().frame(width: 16, height: 16).offset(x: 294, y: 14)
                ForEach(0..<2, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 9).strokeBorder(lineWidth: 1).frame(width: 140, height: 92).offset(x: 18 + CGFloat(i) * 152, y: 44)
                    Circle().frame(width: 18, height: 18).offset(x: 30 + CGFloat(i) * 152, y: 56)
                    Capsule().frame(width: 104, height: 6).offset(x: 30 + CGFloat(i) * 152, y: 88)
                    Capsule().frame(width: 70, height: 6).offset(x: 30 + CGFloat(i) * 152, y: 102)
                }
            }
            .foregroundStyle(.black.opacity(0.22))
            Text("Get Started").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(white: 0.1)).frame(width: 156, height: 32)
                .background(Color(red: 0.92, green: 0.95, blue: 0.98), in: Capsule()).shadow(color: .white.opacity(0.35), radius: 10).offset(x: 86, y: 166)
            KumoroTourInk(svg: Self.drawing, size: Self.size, style: .chalk, paper: .chalkboard)
        }
    }
}

/// 3. The keys to press, and that it listens.
struct KumoroTourTalk: View {
    var body: some View {
        KumoroTourClip(length: 4.5) { t in
            let down = t > 0.6 && t < 1.1, on = t > 0.9
            VStack(spacing: 20) {
                HStack(spacing: 10) {
                    key("⌥", width: 50, down: down)
                    key("Space", width: 128, down: down)
                }
                HStack(spacing: 4) {
                    ForEach(0..<15, id: \.self) { i in
                        Capsule().fill(Color.accentColor.opacity(on ? 1 : 0.25))
                            .frame(width: 4, height: on ? 7 + 22 * abs(sin(t * 5 + Double(i) * 0.75) * sin(Double(i + 1) / 16 * .pi)) : 5)
                    }
                }
                .frame(height: 32)
                Text("“Open YouTube and play lo-fi”").font(.callout.weight(.medium)).opacity(t > 1.6 ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.primary.opacity(0.05))
        }
    }

    private func key(_ name: String, width: CGFloat, down: Bool) -> some View {
        Text(name).font(.system(size: 17, weight: .semibold, design: .rounded)).frame(width: width, height: 46)
            .background(down ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.15)))
            .offset(y: down ? 2 : 0)
    }
}

/// A clear floating window for the tour's cards.
@MainActor
final class KumoroTourController {
    private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
    private var panel: NSPanel?

    /// `then` runs when the tour is over, whichever way it ended.
    func show(then: @escaping () -> Void = {}) {
        close()
        let p = Panel(contentRect: NSRect(origin: .zero, size: KumoroTourView.size), styleMask: [.borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        KumoroCaptureVisibility.manage(p)
        p.setAccessibilityLabel("Quick tour")
        p.contentView = NSHostingView(rootView: KumoroTourView { [weak self] in self?.close(); then() })
        p.center()
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Under every lesson: the one key to know.
/// Under a finished lesson or a picture: how to put it away.
struct KumoroEscHint: View {
    static var key: some View {
        Text("Esc").font(.caption.weight(.semibold)).padding(.horizontal, 9).padding(.vertical, 3)
            .background(Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
    }
    var body: some View {
        HStack(spacing: 7) { Self.key; Text("Close") }
            .font(.caption).padding(.horizontal, 12).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .accessibilityElement(children: .combine)
    }
}

struct KumoroSpaceHint: View {
    let held: Bool
    let paused: Bool

    var body: some View {
        HStack(spacing: 7) {
            if held {
                Image(systemName: "mic.fill").foregroundStyle(.red)
                Text("Listening… circle anything and ask, then let go")
            } else {
                Text("Space").font(.caption.weight(.semibold)).padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                Text(paused ? "Tap to carry on, or hold to circle and ask" : "Hold, circle anything and ask “what is this?” Tap to pause")
                KumoroEscHint.key
                Text("Leave")
            }
        }
        .font(.caption).padding(.horizontal, 12).padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}
