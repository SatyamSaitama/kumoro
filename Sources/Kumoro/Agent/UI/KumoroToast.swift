import AppKit
import SwiftUI

/// One line at the top of the screen for something that finished by itself. Goes away on its own and never takes clicks.
@MainActor
enum KumoroToast {
    private static var panel: NSPanel?
    private static var away: Task<Void, Never>?

    static func show(_ text: String, symbol: String, color: Color) {
        present(HStack(spacing: 9) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).font(.callout.weight(.medium))
        }, saying: text, seconds: 6, clickable: false)
    }

    /// Rare (KumoroFeedback.shouldAsk). Goes away by itself; it never takes the keyboard.
    static func askForFeedback() {
        let text = "How is Kumoro doing?"
        present(HStack(spacing: 12) {
            Text(text).font(.callout.weight(.medium))
            Button("Send feedback") { dismiss(); KumoroFeedback.open() }.buttonStyle(.borderedProminent).controlSize(.small)
            Button("Don’t ask again") { UserDefaults.standard.set(true, forKey: KumoroFeedback.offKey); dismiss() }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
            Button { dismiss() } label: { Image(systemName: "xmark").font(.caption.bold()) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close")
        }, saying: text, seconds: 14, clickable: true)
    }

    private static func dismiss() {
        away?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    private final class FirstClickHost<V: View>: NSHostingView<V> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private static func present(_ content: some View, saying text: String, seconds: Double, clickable: Bool) {
        away?.cancel()
        panel?.orderOut(nil)
        let host = FirstClickHost(rootView: content
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
        .padding(12).fixedSize())
        let size = host.fittingSize
        guard let screen = (ScreenDriver.screenUnderMouse() ?? NSScreen.main)?.visibleFrame else { return }
        let p = NSPanel(contentRect: NSRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 64, width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = !clickable
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        KumoroCaptureVisibility.manage(p)
        p.contentView = host
        p.orderFrontRegardless()
        panel = p
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        away = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            p.orderOut(nil)
            if panel === p { panel = nil }
        }
    }
}
