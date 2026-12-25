import AppKit
import Foundation
import UserNotifications

/// Something finished (or needs you): a red message pops out of the notch, Instagram-style, then tucks into a red
/// badge until you look. Every kind of work uses it: agents, routines, meeting notes, answers, coding jobs.
struct NotchMessage: Identifiable, Equatable {
    enum Kind: Equatable { case done, needsYou, failed, info }
    /// What opening the message shows.
    enum Target: Equatable { case coding(UUID), file(URL), conversation(UUID) }

    let id = UUID()
    var from: String
    var symbol: String
    /// Shown with Kumoro's own eye instead of a symbol: one assistant, whoever did the work.
    var eye = false
    var text: String
    var kind: Kind = .done
    var target: Target?
    var at = Date()
    var seen = false

    var ok: Bool { kind != .failed }
}

extension AppState {
    /// Pops the message out of the notch (with a chime, a trackpad tick and the eye glancing at it), keeps it in the
    /// inbox for the badge, and — when asked — posts a macOS notification too, for when you're not looking at the notch.
    func postNotchMessage(_ m: NotchMessage, notification: (title: String, subtitle: String?)? = nil) {
        record("island.message", "kind=\(m.kind) from=\(m.from)")
        var m = m
        // Already looking at Kumoro: it's in front of you, so it counts as seen and doesn't pop over the panel.
        let looking = Router.shared.isHomeExpanded()
        m.seen = looking
        notchInbox.append(m)
        if notchInbox.count > 30 { notchInbox.removeFirst(notchInbox.count - 30) }
        guard !looking else { return }
        notchMessage = m
        glanceUntil = Date().addingTimeInterval(1.6)
        if m.kind == .done { celebrateUntil = Date().addingTimeInterval(1.5) }
        if m.kind == .failed { lastErrorAt = Date() }
        if !isQuiet { UISound.message.play() }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        Router.shared.showNotchMessage()
        if let notification, Self.canNotify, !persistenceDisabled {
            let content = UNMutableNotificationContent()
            content.title = notification.title
            if let s = notification.subtitle { content.subtitle = s }
            content.body = m.text
            content.sound = isQuiet ? nil : .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "island.\(m.id)", content: content, trigger: nil))
        }
    }

    /// Messages you haven't looked at. Ones about an agent task are counted by the task itself (see notchUnread).
    var unseenMessages: [NotchMessage] { notchInbox.filter { !$0.seen } }

    /// You looked (opened Kumoro or clicked the message): the badge clears.
    func markMessagesSeen() {
        notchMessage = nil
        for i in notchInbox.indices { notchInbox[i].seen = true }
        markCodingSeen()
    }

    /// Clicking the message: open what it's about.
    func openNotchMessage(_ m: NotchMessage?) {
        guard let target = m?.target else { return }
        switch target {
        case .file(let url): NSWorkspace.shared.open(url)
        case .conversation(let id): currentConversationID = id
        case .coding: break
        }
    }

    // MARK: What finished

    /// The badge: messages you haven't seen (finished coding jobs, answers, meeting notes).
    var notchUnread: Int { unseenMessages.count }
}
