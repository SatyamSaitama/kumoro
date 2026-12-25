import AppKit
import Contacts
import EventKit

/// Siri-style everyday commands that run on the Mac with no model call.
/// Anything that sends or calls only prepares it: the user presses Send or confirms the call.
enum KumoroAssistantCommand: Equatable {
    enum Clock: Equatable { case time, date, day }
    case clock(Clock)
    case alarm(Date, String)
    case weather
    case agenda(tomorrow: Bool)
    case nextMeeting
    case freeTime(String)
    case joinMeeting
    case unreadMail
    case findFile(String)
    case wifi(Bool)
    case darkMode(Bool?)
    case openSettings(String, String)          // (pane id, spoken name)
    case sleepDisplay
    case message(to: String, body: String)
    case call(String)

    // MARK: Parsing

    static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> Self? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, ".?!".contains(last) { t.removeLast() }
        let l = t.lowercased()
            .replacingOccurrences(of: "please ", with: "")
            .replacingOccurrences(of: "hey kumoro ", with: "")
            .replacingOccurrences(of: "hey kumoro ", with: "")
            .replacingOccurrences(of: "can you ", with: "")
            .replacingOccurrences(of: "could you ", with: "")
        guard !l.isEmpty, l.count <= 200 else { return nil }

        if ["what time is it", "what's the time", "whats the time", "what is the time", "time now", "tell me the time"].contains(l) { return .clock(.time) }
        if ["what's the date", "whats the date", "what is the date", "what's today's date", "what is today's date", "today's date"].contains(l) { return .clock(.date) }
        if ["what day is it", "what day is today", "what's today", "which day is it"].contains(l) { return .clock(.day) }

        if let alarm = parseAlarm(l, original: t, now: now, calendar: calendar) { return alarm }

        if l.contains("weather") || ["is it going to rain", "will it rain today", "how hot is it", "how cold is it", "temperature outside"].contains(l) {
            return .weather
        }
        if ["what's on my calendar", "whats on my calendar", "what's my day", "what is my day", "my agenda", "what's on today",
            "what do i have today", "my schedule", "what's my schedule", "show my calendar"].contains(l) { return .agenda(tomorrow: false) }
        if ["what do i have tomorrow", "my schedule tomorrow", "what's on tomorrow", "what's my schedule tomorrow", "tomorrow's agenda"].contains(l) {
            return .agenda(tomorrow: true)
        }
        if ["what's my next meeting", "whats my next meeting", "my next meeting", "when is my next meeting", "next meeting",
            "what's next on my calendar", "what is next on my calendar"].contains(l) { return .nextMeeting }
        if ["when am i free", "am i free", "find a free slot", "find me a slot", "find a slot", "when am i available"].contains(where: { l.hasPrefix($0) }) {
            return .freeTime(l)
        }
        if ["join the meeting", "join meeting", "join my meeting", "open the meeting link"].contains(l) { return .joinMeeting }
        if ["check my email", "check my mail", "any new email", "any new emails", "read my email", "summarize my email",
            "summarise my email", "what's in my inbox", "do i have new email", "unread email", "unread emails"].contains(l) { return .unreadMail }

        if let q = capture(l, #"^(?:find|where is|where's|look for|search for|locate) (?:my |the )?(.+?) (?:file|document|pdf|doc)s?$"#)
            ?? capture(l, #"^(?:find|locate) (?:my |the )?file (?:called |named )?(.+)$"#) {
            return .findFile(q)
        }

        if let v = capture(l, #"^(?:turn|switch) (on|off) (?:the )?wi-?fi$"#) ?? capture(l, #"^(?:turn|switch) (?:the )?wi-?fi (on|off)$"#) {
            return .wifi(v == "on")
        }
        if let v = capture(l, #"^(?:turn|switch) (on|off) dark mode$"#) ?? capture(l, #"^(?:turn|switch) dark mode (on|off)$"#) {
            return .darkMode(v == "on")
        }
        if ["toggle dark mode", "switch appearance", "toggle appearance"].contains(l) { return .darkMode(nil) }
        if ["turn on light mode", "switch to light mode", "light mode"].contains(l) { return .darkMode(false) }
        if ["switch to dark mode", "dark mode"].contains(l) { return .darkMode(true) }

        let panes: [(String, String, String)] = [
            ("bluetooth", "com.apple.BluetoothSettings", "Bluetooth"),
            ("do not disturb", "com.apple.Focus-Settings.extension", "Focus"),
            ("focus", "com.apple.Focus-Settings.extension", "Focus"),
            ("night shift", "com.apple.Displays-Settings.extension", "Displays"),
            ("hotspot", "com.apple.wifi-settings-extension", "Wi-Fi"),
        ]
        for (word, pane, name) in panes where l.hasPrefix("turn on \(word)") || l.hasPrefix("turn off \(word)")
            || l.hasPrefix("turn \(word)") || l.hasPrefix("switch on \(word)") || l.hasPrefix("switch off \(word)")
            || l == "open \(word) settings" || l == "\(word) settings" {
            return .openSettings(pane, name)
        }
        if ["sleep the display", "turn off the display", "turn off the screen", "sleep display", "screen off"].contains(l) { return .sleepDisplay }

        if let m = firstMatch(t, #"(?i)^(?:text|message|imessage|send a message to|send a text to) (\+?[\d(][\d \-()]{4,}\d|[^ ]+@[^ ]+|[^ ]+(?: [^ ]+)?) (?:saying|that says|:) (.+)$"#), m.count == 2 {
            return .message(to: m[0], body: m[1])
        }
        if let who = capture(t, #"(?i)^(?:call|facetime|phone|ring) (.+)$"#), !who.lowercased().hasPrefix("it ") {
            return .call(who)
        }
        return nil
    }

    /// "wake me up at 7", "set an alarm for 6:30 am", "remind me at 5 pm to call Dana", "remind me tomorrow at 9 to pay rent".
    static func parseAlarm(_ l: String, original: String, now: Date, calendar: Calendar) -> Self? {
        guard ["wake me", "alarm", "remind me"].contains(where: { l.contains($0) }) else { return nil }
        guard let m = firstMatch(l, #"(?:at|for)\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)?"#) else { return nil }
        guard var hour = Int(m[0]), (0...23).contains(hour) else { return nil }
        let minute = m.count > 1 && !m[1].isEmpty ? Int(m[1]) ?? -1 : 0
        guard (0...59).contains(minute) else { return nil }
        let ampm = m.count > 2 ? m[2].replacingOccurrences(of: ".", with: "") : ""
        if ampm == "pm", hour < 12 { hour += 12 }
        if ampm == "am", hour == 12 { hour = 0 }
        if ampm.isEmpty, hour < 12, ["evening", "tonight", "afternoon"].contains(where: { l.contains($0) }) { hour += 12 }
        var day = calendar.startOfDay(for: now)
        if l.contains("tomorrow") { day = calendar.date(byAdding: .day, value: 1, to: day)! }
        guard var fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { return nil }
        if fire <= now {
            // "at 7" with no am/pm: the next 7 o'clock. Otherwise tomorrow at that time.
            if ampm.isEmpty, hour < 12, let later = calendar.date(byAdding: .hour, value: 12, to: fire), later > now { fire = later }
            else { fire = calendar.date(byAdding: .day, value: 1, to: fire)! }
        }
        var message = l.contains("wake me") ? "Wake up! It’s time." : "Alarm"
        if l.contains("remind me"), let r = original.range(of: #"(?i)\bto\s+(.+)$"#, options: .regularExpression) {
            var what = String(original[r]).replacingOccurrences(of: #"(?i)^to\s+"#, with: "", options: .regularExpression)
            what = what.replacingOccurrences(of: #"(?i)\s+(?:at|tomorrow)\b.*$"#, with: "", options: .regularExpression)
            if !what.isEmpty { message = "Reminder: \(what)" }
        }
        return .alarm(fire, message)
    }

    private static func capture(_ s: String, _ pattern: String) -> String? {
        firstMatch(s, pattern)?.first.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func firstMatch(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        // Keep every group's position (unmatched optional groups become "").
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    /// A phone number or email address written out; names go through `KumoroContacts`.
    static func address(_ who: String) -> String? {
        let w = who.trimmingCharacters(in: .whitespaces)
        if w.range(of: #"^[^@\s]+@[^@\s]+\.[a-z]{2,}$"#, options: [.regularExpression, .caseInsensitive]) != nil { return w }
        let digits = w.filter { $0.isNumber || $0 == "+" }
        if digits.filter(\.isNumber).count >= 6, w.allSatisfy({ $0.isNumber || " +-()".contains($0) }) { return digits }
        return nil
    }

    var changesComputer: Bool {
        switch self {
        case .wifi, .darkMode, .sleepDisplay, .message, .call, .alarm: return true
        default: return false
        }
    }
}

/// Runs a parsed command and returns the reply. Side effects go through the system's own apps.
@MainActor
enum KumoroAssistant {
    static func run(_ command: KumoroAssistantCommand) async -> String {
        switch command {
        case .clock(let c):
            let now = Date()
            switch c {
            case .time: return "It’s \(now.formatted(date: .omitted, time: .shortened))."
            case .date: return "Today is \(now.formatted(date: .complete, time: .omitted))."
            case .day: return "It’s \(now.formatted(.dateTime.weekday(.wide)))."
            }
        case .alarm(let date, let message):
            KumoroTimerCenter.shared.add(seconds: date.timeIntervalSinceNow, message: message)
            let when = Calendar.current.isDateInToday(date) ? "today" : "tomorrow"
            return "Alarm set for \(date.formatted(date: .omitted, time: .shortened)) \(when)\(message.hasPrefix("Reminder") ? " — \(message.dropFirst(10))" : ""). Keep Kumoro running; say “cancel timer” to remove it."
        case .weather:
            guard let w = await AppState.weather() else { return "I couldn’t get the weather right now. Check your connection." }
            return "Weather where you are: \(w). (From wttr.in, located by your network.)"
        case .agenda(let tomorrow):
            let cal = Calendar.current
            let start = cal.date(byAdding: .day, value: tomorrow ? 1 : 0, to: cal.startOfDay(for: Date()))!
            let end = cal.date(byAdding: .day, value: 1, to: start)!
            guard await calendarReady() else { return calendarDenied }
            let events = await CalendarBridge.events(from: start, to: end, ask: true)
            if events.isEmpty { return "Nothing on your calendar \(tomorrow ? "tomorrow" : "today")." }
            let lines = events.prefix(8).map { e in
                (e.isAllDay ? "All day" : CalendarBridge.time(e.startDate)) + " · " + (e.title ?? "Event")
            }
            return "\(tomorrow ? "Tomorrow" : "Today"): " + lines.joined(separator: "; ") + (events.count > 8 ? "; and \(events.count - 8) more." : ".")
        case .nextMeeting:
            guard await calendarReady() else { return calendarDenied }
            let events = await CalendarBridge.events(from: Date(), to: Date().addingTimeInterval(7 * 86400), ask: true)
                .filter { !$0.isAllDay && $0.endDate > Date() }
            guard let e = events.first else { return "No meetings in the next 7 days." }
            let day = Calendar.current.isDateInToday(e.startDate) ? "today" : e.startDate.formatted(.dateTime.weekday(.wide))
            return "Next: \(e.title ?? "an event") \(day) at \(CalendarBridge.time(e.startDate))\(CalendarBridge.meetingLink(e) != nil ? " (has a meeting link — say “join the meeting”)" : "")."
        case .freeTime(let request):
            guard await calendarReady() else { return calendarDenied }
            return await AppState.shared.freeSlots(request)
        case .joinMeeting:
            guard await calendarReady() else { return calendarDenied }
            let events = await CalendarBridge.events(from: Date().addingTimeInterval(-3600), to: Date().addingTimeInterval(3600), ask: true)
            guard let e = events.first(where: { $0.endDate > Date() && CalendarBridge.meetingLink($0) != nil }),
                  let link = CalendarBridge.meetingLink(e) else { return "I don’t see a meeting with a link in the next hour." }
            NSWorkspace.shared.open(link)
            return "Opening the link for \(e.title ?? "your meeting")."
        case .unreadMail:
            guard NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.apple.mail" }) else {
                return "Open Mail first; I won’t launch it behind your back."
            }
            guard let mails = await Task.detached(operation: { unreadMail(limit: 8) }).value else {
                return "Mail didn’t answer. If macOS asked whether Kumoro may control Mail, allow it there and ask again."
            }
            if mails.isEmpty { return "No unread email in your inbox." }
            return "\(mails.count) unread: " + mails.prefix(6).map { "\(AppState.personName($0.sender)): \($0.subject)" }.joined(separator: "; ") + "."
        case .findFile(let query):
            let hits = await Task.detached { findFiles(query) }.value
            if hits.isEmpty { return "I couldn’t find a file matching “\(query)” in your home folder." }
            let names = hits.prefix(5).map { $0.lastPathComponent }
            if let first = hits.first { NSWorkspace.shared.activateFileViewerSelecting([first]) }
            return "Found \(hits.count): " + names.joined(separator: "; ") + ". Showing the first in Finder."
        case .wifi(let on):
            guard let device = await Task.detached(operation: { wifiDevice() }).value else { return "I couldn’t find a Wi-Fi adapter." }
            let ok = await run("/usr/sbin/networksetup", ["-setairportpower", device, on ? "on" : "off"]) == 0
            return ok ? "Wi-Fi \(on ? "on" : "off")." : "macOS didn’t allow changing Wi-Fi. Use the Wi-Fi menu instead."
        case .darkMode(let on):
            let value = on.map { $0 ? "true" : "false" } ?? "not dark mode"
            let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(value)"
            let ok = await run("/usr/bin/osascript", ["-e", script]) == 0
            return ok ? "Appearance updated." : "macOS needs you to allow Kumoro to control System Events (it asks once)."
        case .openSettings(let pane, let name):
            if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
            return "Opened \(name) settings. macOS doesn’t let apps switch this directly, so flip it there."
        case .sleepDisplay:
            _ = await run("/usr/bin/pmset", ["displaysleepnow"])
            return "Display going to sleep."
        case .message(let to, let body):
            let addr: String
            switch await KumoroContacts.resolve(to) {
            case .found(_, let a): addr = a
            case .problem(let why): return why
            }
            var comps = URLComponents(); comps.scheme = "sms"; comps.path = addr
            comps.queryItems = [URLQueryItem(name: "body", value: body)]
            guard let url = comps.url else { return "That message couldn’t be prepared." }
            NSWorkspace.shared.open(url)
            return "Drafted in Messages to \(KumoroContacts.lastName ?? addr). Check it and press Send yourself."
        case .call(let who):
            let addr: String
            switch await KumoroContacts.resolve(who) {
            case .found(_, let a): addr = a
            case .problem(let why): return why
            }
            guard let url = URL(string: "facetime-audio://\(addr.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? addr)") else {
                return "That call couldn’t be prepared."
            }
            NSWorkspace.shared.open(url)
            return "Asking FaceTime to call \(KumoroContacts.lastName ?? addr). Confirm the call in FaceTime."
        }
    }

    private static let calendarDenied = "Calendar access is off. Allow Kumoro in System Settings › Privacy & Security › Calendars, then ask again."

    private static func calendarReady() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return true
        case .notDetermined: return (try? await CalendarBridge.store.requestFullAccessToEvents()) == true
        default: return false
        }
    }

    nonisolated static func findFiles(_ query: String) -> [URL] {
        let words = query.split(separator: " ").map(String.init).filter { $0.count >= 2 }
        guard !words.isEmpty else { return [] }
        let predicate = words.map { "kMDItemFSName == \"*\($0.replacingOccurrences(of: "\"", with: ""))*\"cd" }.joined(separator: " && ")
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", NSHomeDirectory(), predicate]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let paths = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        return paths.filter { !$0.contains("/Library/") && !$0.contains("/.") }
            .prefix(20).map { URL(fileURLWithPath: $0) }
    }

    /// Sender and subject only (no message bodies), off the main thread, given up after 8 s.
    nonisolated static func unreadMail(limit: Int) -> [(sender: String, subject: String)]? {
        let script = """
        tell application "Mail"
            set out to ""
            set msgs to (messages of inbox whose read status is false)
            set n to count of msgs
            if n > \(limit) then set n to \(limit)
            repeat with i from 1 to n
                set m to item i of msgs
                set out to out & (sender of m) & (character id 31) & (subject of m) & (character id 30)
            end repeat
            return out
        end tell
        """
        guard let raw = capture("/usr/bin/osascript", ["-e", script], timeout: 8) else { return nil }
        return parseMail(raw)
    }

    nonisolated static func parseMail(_ raw: String) -> [(sender: String, subject: String)] {
        raw.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1E}").compactMap { r in
            let f = r.components(separatedBy: "\u{1F}")
            guard f.count >= 2, !f[0].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return (f[0], f[1])
        }
    }

    /// Runs a tool and returns its output, or nil when it fails or outlasts the timeout.
    nonisolated static func capture(_ exe: String, _ args: [String], timeout: TimeInterval) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0), read = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return nil }
        let box = DataBox()
        DispatchQueue.global().async { box.data = out.fileHandleForReading.readDataToEndOfFile(); read.signal() }
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return nil }
        _ = read.wait(timeout: .now() + 2)
        return p.terminationStatus == 0 ? String(decoding: box.data, as: UTF8.self) : nil
    }

    nonisolated private static func wifiDevice() -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = ["-listallhardwareports"]
        p.standardOutput = out
        guard (try? p.run()) != nil else { return nil }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let lines = text.split(separator: "\n").map(String.init)
        for (i, line) in lines.enumerated() where line.contains("Wi-Fi") || line.contains("AirPort") {
            if i + 1 < lines.count, lines[i + 1].hasPrefix("Device: ") { return String(lines[i + 1].dropFirst(8)) }
        }
        return nil
    }

    /// Off the main thread: osascript may wait on a macOS consent prompt.
    private static func run(_ exe: String, _ args: [String]) async -> Int32 {
        await Task.detached { runSync(exe, args) }.value
    }

    nonisolated private static func runSync(_ exe: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.runToExit() } catch { return -1 }
        return p.terminationStatus
    }
}

private final class DataBox: @unchecked Sendable { var data = Data() }

/// Names to numbers for texts and calls. Reads Contacts only when a message or call names someone; nothing is stored.
enum KumoroContacts {
    struct Person: Equatable, Sendable {
        var name: String
        var phones: [(label: String, number: String)]
        var emails: [String]
        static func == (a: Person, b: Person) -> Bool {
            a.name == b.name && a.emails == b.emails && a.phones.map(\.number) == b.phones.map(\.number)
        }
    }

    enum Result: Equatable {
        case found(name: String, address: String)
        case problem(String)
    }

    /// The name of the last contact resolved (for the reply), cleared when a raw number or email was used.
    @MainActor static var lastName: String?
    /// Test seam: the people to search instead of the real Contacts (nil = ask macOS).
    @MainActor static var directory: (() async -> [Person]?)? = nil

    @MainActor static func resolve(_ who: String) async -> Result {
        lastName = nil
        if let raw = KumoroAssistantCommand.address(who) { return .found(name: raw, address: raw) }
        guard let people = await (directory ?? load)() else {
            return .problem("Contacts access is off. Allow Kumoro in System Settings › Privacy & Security › Contacts, or say the number.")
        }
        let r = pick(who, from: people)
        if case .found(let name, _) = r { lastName = name }
        return r
    }

    /// Exact full name, then first name, then a whole-word part of the name. Mobile number first, then any phone, then email.
    static func pick(_ who: String, from people: [Person]) -> Result {
        let q = norm(who)
        guard !q.isEmpty else { return .problem("Who should I contact?") }
        let exact = people.filter { norm($0.name) == q }
        let first = people.filter { norm($0.name).split(separator: " ").first.map(String.init) == q }
        let word = people.filter { (" " + norm($0.name) + " ").contains(" " + q + " ") }
        let matches = [exact, first, word].first { !$0.isEmpty } ?? []
        let reachable = matches.filter { !$0.phones.isEmpty || !$0.emails.isEmpty }
        guard let person = reachable.first else {
            return .problem(matches.isEmpty ? "I couldn’t find \(who) in your contacts. Say the number instead."
                                            : "\(matches[0].name) has no phone number or email in Contacts.")
        }
        if reachable.count > 1 {
            let names = reachable.prefix(3).map(\.name)
            return .problem("I found more than one \(who): \(names.joined(separator: ", ")). Which one?")
        }
        let mobile = person.phones.first { $0.label.lowercased().contains("mobile") || $0.label.lowercased().contains("iphone") }
        let address = mobile?.number ?? person.phones.first?.number ?? person.emails[0]
        return .found(name: person.name, address: address.filter { !$0.isWhitespace })
    }

    static func norm(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: #"[^a-z0-9 ]"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    /// Asks macOS once (its own prompt), then reads names, phones and emails off the main thread.
    private static func load() async -> [Person]? {
        let store = CNContactStore()
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await store.requestAccess(for: .contacts)
        }
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> [Person] in
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
                        CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
            var out: [Person] = []
            try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
                let full = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let phones = c.phoneNumbers.map { (CNLabeledValue<NSString>.localizedString(forLabel: $0.label ?? ""), $0.value.stringValue) }
                let emails = c.emailAddresses.map { $0.value as String }
                for name in Set([full, c.nickname, full.isEmpty ? c.organizationName : ""]) where !name.isEmpty {
                    out.append(Person(name: name, phones: phones, emails: emails))
                }
            }
            return out
        }.value
    }
}
