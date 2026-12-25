import AppKit
import SwiftUI

// MARK: - Walkthrough pill

@MainActor
final class WalkthroughPillController {
    private var panel: KeyablePanel?

    func update() {
        let app = AppState.shared
        guard app.walkthrough != nil else { panel?.orderOut(nil); return }
        if panel == nil {
            let p = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 52), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: WalkthroughPill())
            panel = p
        }
        let s = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        panel?.setFrameOrigin(NSPoint(x: s.frame.midX - 230, y: s.visibleFrame.minY + 28))
        panel?.sharingType = app.settings.showInScreenRecordings ? .readOnly : .none
        panel?.orderFrontRegardless()
    }
}

struct WalkthroughPill: View {
    let app = AppState.shared
    var body: some View {
        if let w = app.walkthrough {
            HStack(spacing: 10) {
                Text(w.plan.isEmpty ? "Step \(w.step)" : "Step \(w.step) of ~\(max(w.plan.count, w.step))").font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                Text(w.goal).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if app.talkBusy { ProgressView().controlSize(.small) }
                Button("Next") { Task { await app.handleTalk("I did that, what's next?") } }
                    .buttonStyle(.borderedProminent).disabled(app.talkBusy)
                    .help("Or just say “next” while holding your talk keys")
                Button("Stop") { app.endWalkthrough() }
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .frame(width: 460, height: 52)
            .background(Color.black.opacity(0.9), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Walkthrough step \(w.step): \(w.goal)")
        }
    }
}

// MARK: - Agent activity card (top right)

// MARK: - Alarm card

@MainActor
final class AlarmCardController {
    private var panel: KeyablePanel?

    func update() {
        let app = AppState.shared
        guard app.ringingAlarm != nil else { panel?.orderOut(nil); return }
        if panel == nil {
            let p = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            p.level = .popUpMenu
            p.isOpaque = false
            p.backgroundColor = .clear
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: AlarmCard())
            panel = p
        }
        let s = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        panel?.setFrameOrigin(NSPoint(x: s.frame.midX - 190, y: s.visibleFrame.maxY - 150))
        panel?.orderFrontRegardless()
    }
}

struct AlarmCard: View {
    let app = AppState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if let a = app.ringingAlarm {
            HStack(spacing: 14) {
                TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { ctx in
                    Image(systemName: "alarm.fill").font(.system(size: 34))
                        .foregroundStyle(.orange)
                        .rotationEffect(.degrees(reduceMotion ? 0 : sin(ctx.date.timeIntervalSinceReferenceDate * 30) * 10))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(a.message).font(.headline).lineLimit(2)
                    HStack {
                        Button("Snooze 5 min") { app.snoozeAlarm() }
                        Button("Stop") { app.dismissAlarm() }.buttonStyle(.borderedProminent).keyboardShortcut(.cancelAction)
                    }
                    .controlSize(.regular)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(width: 380, height: 120)
            .background(Color.black.opacity(0.92), in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.orange.opacity(0.5), lineWidth: 1.5))
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Alarm: \(a.message)")
        }
    }
}
