import AppKit
import EventKit
import Foundation

/// What the notch shows at a glance, and what you can do to it directly (hold to talk, drop to ask).
extension AppState {
    // MARK: Hold the notch to talk

    /// Press and hold the notch: listen right away (the model warms up while you talk); let go to send.
    func holdNotchToTalk(_ pressed: Bool) {
        guard settings.pushToTalkEnabled else { return }
        if pressed {
            uxRequestStarted("notch")
            record("notch.hold", "")
            Router.shared.cursorWake()
            startPrefetch()
            Task { await beginVoice(mode: .talk) }
        } else if voiceMode == .talk || voiceMode == .assistant {
            speech.endListening()
        }
    }

    // MARK: Drop onto the notch

    /// Files or text dropped on the notch become attachments, with a starter question you can edit or just send.
    func droppedOnNotch(files: [URL], text: String?) {
        for f in files.prefix(10) { attachFile(f) }
        if let text, !text.isEmpty {
            draftAttachments.append(ContextAttachment(kind: .selectedText, label: "Dropped text", text: String(text.prefix(40_000))))
        }
        if draft.trimmingCharacters(in: .whitespaces).isEmpty {
            draft = Self.dropPrompt(files: files, hasText: text?.isEmpty == false)
        }
        record("notch.drop", "files=\(files.count) text=\(text?.count ?? 0)")
        Router.shared.expandHome()
    }

    /// "Summarize this PDF", "What's in these 3 files?", "What do you make of this?".
    nonisolated static func dropPrompt(files: [URL], hasText: Bool) -> String {
        if files.count == 1 {
            let ext = files[0].pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "gif", "heic", "tiff", "webp"].contains(ext) { return "What's in this image?" }
            if ext == "pdf" { return "Summarize this PDF." }
            return "Summarize this \(ext.isEmpty ? "file" : ext.uppercased() + " file")."
        }
        if files.count > 1 { return "What's in these \(files.count) files?" }
        return hasText ? "What do you make of this?" : ""
    }

    // MARK: Glances

    /// A new answer or finished task: the eye glances toward the trailing ear where it shows up.
    var glancingAtResult: Bool { Date() < glanceUntil }

    /// The next timer or alarm within the hour, for a countdown in the notch.
    func nextTimer(now: Date = Date()) -> ScheduledAlarm? {
        alarms.filter { !$0.fired && $0.fireAt > now && $0.fireAt.timeIntervalSince(now) <= 3600 }.min { $0.fireAt < $1.fireAt }
    }

    /// "4:32" or "12:05" for the countdown.
    nonisolated static func countdown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        return s >= 3600 ? "\(s / 3600):\(String(format: "%02d", s % 3600 / 60)):\(String(format: "%02d", s % 60))"
            : "\(s / 60):\(String(format: "%02d", s % 60))"
    }

    /// The last thing Kumoro answered in the current conversation.
    var lastAnswer: Message? {
        currentConversation?.messages.last { $0.role == .coordinator && $0.status == .complete && !$0.text.isEmpty }
    }

    /// The next meeting in the next 12 hours, only if Calendar access was already given (never asks from a hover).
    func nextMeeting(now: Date = Date()) -> EKEvent? {
        guard CalendarBridge.hasEventAccess else { return nil }
        let p = CalendarBridge.store.predicateForEvents(withStart: now.addingTimeInterval(-5 * 60), end: now.addingTimeInterval(12 * 3600), calendars: nil)
        return CalendarBridge.store.events(matching: p).filter { !$0.isAllDay && $0.endDate > now }.min { $0.startDate < $1.startDate }
    }

    /// "Song — Artist" from Spotify or Music, only when one is running and Kumoro may already control it (never
    /// triggers the Automation prompt from a hover). Runs off the main thread.
    static func nowPlaying() async -> String? {
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        let app = running.contains("com.spotify.client") ? ("Spotify", "com.spotify.client")
            : running.contains("com.apple.Music") ? ("Music", "com.apple.Music") : nil
        guard let (name, bundle) = app else { return nil }
        return await Task.detached {
            guard canAutomate(bundle) else { return nil }
            var err: NSDictionary?
            let src = "tell application \"\(name)\" to if player state is playing then return (name of current track) & \" — \" & (artist of current track)"
            let s = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue ?? ""
            return s.isEmpty ? nil : s
        }.value
    }

    /// Whether Apple Events to `bundleID` are already allowed, without asking.
    nonisolated static func canAutomate(_ bundleID: String) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return false }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, false) == 0
    }
}
