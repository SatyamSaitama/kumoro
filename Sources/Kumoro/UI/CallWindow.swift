import AppKit
import SwiftUI

/// FaceTime-style call window: a tile per character (their face talks when they speak), you, captions, controls.
@MainActor
final class CallWindowController {
    static let shared = CallWindowController()
    private var controller: HostedWindowController<CallView>?

    func show() {
        if controller == nil {
            let c = HostedWindowController(title: "Call", size: NSSize(width: 900, height: 620), autosave: "CallWindow") { CallView() }
            c.onClose = { AppState.shared.endCall() }
            controller = c
        }
        controller?.show()
    }

    func hide() {
        controller?.close()
    }
}

struct CallView: View {
    let app = AppState.shared

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.08), Color(white: 0.03)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            if let c = app.call {
                VStack(spacing: 14) {
                    header(c)
                    tiles(c)
                    if c.captions { captions(c) }
                    controls(c)
                }
                .padding(18)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "phone.down.fill").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Call ended").font(.title3)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 520, minHeight: 420)
    }

    private func header(_ c: CallSession) -> some View {
        HStack {
            Image(systemName: "video.fill").foregroundStyle(.green)
            Text(c.title).font(.headline)
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let s = Int(ctx.date.timeIntervalSince(c.started))
                Text(String(format: "%d:%02d", s / 60, s % 60)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func tiles(_ c: CallSession) -> some View {
        let people = c.agentIDs.compactMap { app.agent($0) }
        let count = people.count + 1
        let columns = count <= 2 ? count : count <= 4 ? 2 : 3
        return GeometryReader { geo in
            let rows = Int(ceil(Double(count) / Double(columns)))
            let spacing: CGFloat = 12
            let w = (geo.size.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let h = (geo.size.height - spacing * CGFloat(rows - 1)) / CGFloat(rows)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: spacing), count: columns), spacing: spacing) {
                ForEach(people) { a in
                    CallTile(agent: a, speaking: c.speakingAgentID == a.id, thinking: c.thinkingAgentID == a.id && c.speakingAgentID != a.id)
                        .frame(width: w, height: h)
                }
                YouTile(muted: c.muted, listening: app.speech.state == .listening && !c.muted)
                    .frame(width: w, height: h)
            }
        }
    }

    private func captions(_ c: CallSession) -> some View {
        let recent = c.lines.suffix(2)
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(recent)) { l in
                (Text(l.speaker + ": ").bold().foregroundColor(l.agentID == nil ? .accentColor : .white) + Text(l.text).foregroundColor(.white.opacity(0.9)))
                    .font(.callout)
                    .lineLimit(3)
            }
            if recent.isEmpty {
                Text(c.phase == .connecting ? "Calling…" : "Say hi — they can hear you.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .animation(.easeOut(duration: 0.2), value: c.lines.count)
    }

    private func controls(_ c: CallSession) -> some View {
        HStack(spacing: 18) {
            Spacer()
            CallButton(symbol: c.muted ? "mic.slash.fill" : "mic.fill", label: c.muted ? "Unmute" : "Mute",
                       tint: c.muted ? .white : Color.white.opacity(0.15), fg: c.muted ? .black : .white) { app.toggleCallMute() }
            CallButton(symbol: "captions.bubble.fill", label: c.captions ? "Hide captions" : "Captions",
                       tint: c.captions ? Color.white.opacity(0.3) : Color.white.opacity(0.15), fg: .white) { c.captions.toggle() }
            CallButton(symbol: "phone.down.fill", label: "End", tint: .red, fg: .white) { app.endCall() }
                .keyboardShortcut(.cancelAction)
            Spacer()
        }
    }
}

struct CallTile: View {
    let agent: Agent
    let speaking: Bool
    let thinking: Bool

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 18)
                    .fill(LinearGradient(colors: [(agent.character?.look.bg ?? Color(white: 0.2)).opacity(0.9), Color(white: 0.06)],
                                         startPoint: .top, endPoint: .bottom))
                AgentAvatar(agent: agent, size: side * 0.62, showsBadge: false,
                            moodOverride: speaking ? .talking : thinking ? .waiting : .idle)
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
                    .scaleEffect(speaking ? 1.03 : 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 6) {
                    if speaking { Image(systemName: "waveform").symbolEffect(.variableColor.iterative) }
                    Text(agent.name).font(.callout.weight(.semibold))
                    if let ch = agent.character { Text(ch.series).font(.caption).foregroundStyle(.secondary) }
                    if thinking { TypingDots() }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.45), in: Capsule())
                .padding(10)
            }
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(speaking ? Color.green : Color.white.opacity(0.08), lineWidth: speaking ? 3 : 1))
            .animation(.easeOut(duration: 0.2), value: speaking)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(agent.name)\(speaking ? ", speaking" : thinking ? ", thinking" : "")")
    }
}

struct YouTile: View {
    let muted: Bool
    let listening: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 18).fill(Color(white: 0.13))
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !listening)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                ZStack {
                    if listening {
                        Circle().stroke(Color.accentColor.opacity(0.5), lineWidth: 3)
                            .scaleEffect(1 + 0.08 * abs(sin(t * 3)))
                    }
                    Image(systemName: "person.crop.circle.fill").resizable().scaledToFit()
                        .foregroundStyle(Color(white: 0.55))
                }
                .frame(width: 96, height: 96)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 6) {
                Image(systemName: muted ? "mic.slash.fill" : listening ? "mic.fill" : "mic")
                    .foregroundStyle(muted ? .red : listening ? .green : .secondary)
                Text("You").font(.callout.weight(.semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.45), in: Capsule())
            .padding(10)
        }
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(listening ? Color.accentColor.opacity(0.6) : Color.white.opacity(0.08)))
    }
}

struct TypingDots: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<3) { i in
                    Circle().frame(width: 5, height: 5).opacity(0.35 + 0.65 * max(0, sin(t * 6 - Double(i))))
                }
            }
        }
    }
}

struct CallButton: View {
    let symbol: String
    let label: String
    let tint: Color
    let fg: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.title2).foregroundStyle(fg)
                    .frame(width: 56, height: 56).background(tint, in: Circle())
                Text(label).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
