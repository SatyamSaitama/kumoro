import AppKit
import EventKit
import Foundation

/// Your calendar and reminders through EventKit (asks for access the first time it's needed; never in the background).
@MainActor
enum CalendarBridge {
    static let store = EKEventStore()

    static var hasEventAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    static var hasReminderAccess: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    /// Asks once (a system prompt) when `ask` is true; otherwise only uses access you already gave.
    static func events(from start: Date, to end: Date, ask: Bool) async -> [EKEvent] {
        if !hasEventAccess {
            guard ask, (try? await store.requestFullAccessToEvents()) == true else { return [] }
        }
        let p = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: p).filter { !$0.isAllDay || Calendar.current.isDate($0.startDate, inSameDayAs: start) }
            .sorted { $0.startDate < $1.startDate }
    }

    static func remindersDue(by end: Date, ask: Bool) async -> [EKReminder] {
        if !hasReminderAccess {
            guard ask, (try? await store.requestFullAccessToReminders()) == true else { return [] }
        }
        let p = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        return await withCheckedContinuation { c in store.fetchReminders(matching: p) { c.resume(returning: $0 ?? []) } }
    }

    /// The video-call link in an event (Zoom, Meet, Teams, Webex), from its URL, location or notes.
    static func meetingLink(_ e: EKEvent) -> URL? {
        let hay = [e.url?.absoluteString, e.location, e.notes].compactMap { $0 }.joined(separator: " ")
        let pattern = #"https://[^\s<>"]*(zoom\.us|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com)[^\s<>"]*"#
        guard let r = hay.range(of: pattern, options: .regularExpression) else { return nil }
        return URL(string: String(hay[r]))
    }

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
}

/// Mail.app through AppleScript: unread mail, what you sent, drafting replies. It never sends on its own — sending
/// goes through the "shall I send it?" step and your yes.
@MainActor
enum MailBridge {
    struct Mail {
        var id: String
        var sender: String
        var subject: String
        var date: String
        var snippet: String
    }

    static var isRunning: Bool { NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.mail" } }

    private static let field = "character id 31", record = "character id 30"

    private static func parse(_ raw: String) -> [Mail] {
        raw.components(separatedBy: "\u{1E}").compactMap { r in
            let f = r.components(separatedBy: "\u{1F}")
            guard f.count >= 5, !f[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Mail(id: f[0].trimmingCharacters(in: .whitespacesAndNewlines), sender: f[1], subject: f[2], date: f[3],
                        snippet: f[4].replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces))
        }
    }

    private static func listScript(_ source: String, limit: Int) -> String {
        """
        tell application "Mail"
            set out to ""
            set msgs to (\(source))
            set n to count of msgs
            if n > \(limit) then set n to \(limit)
            repeat with i from 1 to n
                set m to item i of msgs
                set c to ""
                try
                    set c to content of m
                    if (length of c) > 400 then set c to text 1 thru 400 of c
                end try
                set out to out & (id of m) & \(field) & (sender of m) & \(field) & (subject of m) & \(field) & ((date received of m) as string) & \(field) & c & \(record)
            end repeat
            return out
        end tell
        """
    }

    /// Unread mail in the inbox, newest first (only when Mail is open — it won't launch Mail behind your back).
    static func unread(limit: Int = 15) -> [Mail] {
        guard isRunning, let raw = try? SystemControls.script(listScript("messages of inbox whose read status is false", limit: limit)) else { return [] }
        return parse(raw)
    }

    /// Mail you sent in the last few days (for follow-ups you promised).
    static func sent(days: Int = 3, limit: Int = 25) -> [Mail] {
        guard isRunning,
              let raw = try? SystemControls.script(listScript("messages of sent mailbox whose date sent > ((current date) - \(days) * days)", limit: limit)) else { return [] }
        return parse(raw)
    }

    /// Opens a reply to that message with your text in it. Doesn't send.
    static func draftReply(to id: String, body: String) throws {
        try SystemControls.script("""
            tell application "Mail"
                set m to first message of inbox whose id is \(Int(id) ?? 0)
                set r to reply m with opening window
                set content of r to \(SystemControls.appleQuote(body))
                activate
            end tell
            """)
    }
}
