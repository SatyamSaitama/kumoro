import Foundation
import Testing
@testable import Kumoro

@MainActor @Suite(.serialized) struct KumoroAssistantTests {
    private typealias C = KumoroAssistantCommand
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Kolkata")!; return c }
    /// Tue 22 Dec 2026, 14:30 IST.
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 14, minute: 30))! }
    private func hm(_ d: Date) -> (Int, Int, Int) { (cal.component(.day, from: d), cal.component(.hour, from: d), cal.component(.minute, from: d)) }

    @Test func everydayPhrasesParse() {
        let cases: [(String, C)] = [
            ("What time is it?", .clock(.time)), ("what's the date", .clock(.date)), ("What day is it", .clock(.day)),
            ("What's the weather", .weather), ("weather in the evening", .weather),
            ("What's on my calendar?", .agenda(tomorrow: false)), ("what do I have tomorrow", .agenda(tomorrow: true)),
            ("When is my next meeting", .nextMeeting), ("When am I free tomorrow", .freeTime("when am i free tomorrow")),
            ("Join the meeting", .joinMeeting), ("Check my email", .unreadMail),
            ("Find my lease agreement pdf", .findFile("lease agreement")), ("find the file called budget", .findFile("budget")),
            ("Turn off Wi-Fi", .wifi(false)), ("turn wifi on", .wifi(true)),
            ("Turn on dark mode", .darkMode(true)), ("toggle dark mode", .darkMode(nil)), ("switch to light mode", .darkMode(false)),
            ("Turn on Bluetooth", .openSettings("com.apple.BluetoothSettings", "Bluetooth")),
            ("turn on do not disturb", .openSettings("com.apple.Focus-Settings.extension", "Focus")),
            ("Sleep the display", .sleepDisplay),
            ("Text +91 98765 43210 saying running late", .message(to: "+91 98765 43210", body: "running late")),
            ("Message dana@example.com saying see you at 6", .message(to: "dana@example.com", body: "see you at 6")),
            ("Call +14155550123", .call("+14155550123")),
        ]
        for (text, want) in cases {
            #expect(C.parse(text, now: now, calendar: cal) == want, "\(text)")
        }
        #expect(C.parse("Message dana@example.com saying see you at 6", now: now, calendar: cal) == .message(to: "dana@example.com", body: "see you at 6"))
        for other in ["Open Finder", "Play Clair de Lune on YouTube", "Set a timer for one minute", "call it a day",
                      "Summarize this page", "What can you do?", "Point at the blue tab"] {
            #expect(C.parse(other, now: now, calendar: cal) == nil, "\(other) belongs to another route")
        }
    }

    @Test func alarmTimesResolveToTheNextMatchingClockTime() {
        func alarm(_ s: String) -> (Date, String)? {
            if case .alarm(let d, let m) = C.parse(s, now: now, calendar: cal) { return (d, m) }
            return nil
        }
        #expect(alarm("Wake me up at 7 am").map { hm($0.0) } ?? (0, 0, 0) == (23, 7, 0))      // 7 am already passed today
        #expect(alarm("set an alarm for 6:45 pm").map { hm($0.0) } ?? (0, 0, 0) == (22, 18, 45))
        #expect(alarm("set an alarm for 7").map { hm($0.0) } ?? (0, 0, 0) == (22, 19, 0))    // next 7 o'clock is this evening
        #expect(alarm("remind me tomorrow at 9 to pay rent").map { hm($0.0) } ?? (0, 0, 0) == (23, 9, 0))
        #expect(alarm("remind me at 5 pm to call Dana")?.1 == "Reminder: call Dana")
        #expect(alarm("Wake me up at 7 am")?.1 == "Wake up! It’s time.")
        #expect(alarm("set an alarm for 25:00") == nil)
        #expect(alarm("remind me in 10 minutes") == nil, "relative times stay with the timer route")
    }

    @Test func mailListParsesSenderAndSubjectOnly() {
        let raw = "Dana <d@x.com>\u{1F}Lunch?\u{1E}Bank\u{1F}Statement ready\u{1E}\n"
        let m = KumoroAssistant.parseMail(raw)
        #expect(m.count == 2 && m[0].subject == "Lunch?" && m[1].sender == "Bank")
        #expect(KumoroAssistant.parseMail("").isEmpty)
    }

    @Test func slowToolsAreAbandonedAtTheTimeout() async {
        let t0 = Date()
        let out = await Task.detached { KumoroAssistant.capture("/bin/sleep", ["5"], timeout: 0.5) }.value
        #expect(out == nil && Date().timeIntervalSince(t0) < 3)
        #expect(await Task.detached { KumoroAssistant.capture("/bin/echo", ["hi"], timeout: 3) }.value == "hi\n")
    }

    @Test func onlyRealAddressesAreMessagedOrCalled() {
        #expect(C.address("+1 (415) 555-0123") == "+14155550123")
        #expect(C.address("dana@example.com") == "dana@example.com")
        #expect(C.address("Dana") == nil)
        #expect(C.address("123") == nil)
    }

    @Test func clockQuestionIsAnsweredLocallyAndWatchOnlyBlocksChanges() async {
        let p = FakePlanner([])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        var ran: [C] = []
        s.assistantRunner = { ran.append($0); return await KumoroAssistant.run(.clock(.time)) }   // the clock is harmless
        s.submit("What time is it?")
        await waitUntil(3) { s.reply != nil }
        #expect(s.reply?.hasPrefix("It’s ") == true)
        #expect(ran == [.clock(.time)])
        #expect(p.turns.isEmpty && a.ran.isEmpty)

        s.permission = .observeOnly
        s.submit("Turn off Wi-Fi")
        await waitUntil(3) { s.lastError != nil || s.goal == nil }
        #expect(s.lastError?.contains("watch-only") == true, "no Wi-Fi change in watch-only mode")
        #expect(ran == [.clock(.time)], "the Wi-Fi command never ran")
        #expect(p.turns.isEmpty)
        await s.end(reason: nil)
    }
}

@Suite struct KumoroContactsTests {
    typealias P = KumoroContacts.Person
    static let book = [
        P(name: "Dana Lee", phones: [("home", "+1 415 555 0100"), ("mobile", "+1 415 555 0199")], emails: ["dana@example.com"]),
        P(name: "Mom", phones: [("iPhone", "+91 98765 43210")], emails: []),
        P(name: "Sam Ortiz", phones: [], emails: ["sam@example.org"]),
        P(name: "Sam Patel", phones: [("work", "020 7946 0000")], emails: []),
        P(name: "Old Fax", phones: [], emails: []),
        P(name: "José Núñez", phones: [("mobile", "600 111 222")], emails: []),
    ]

    @Test func namesResolveToTheBestNumber() {
        #expect(KumoroContacts.pick("Dana", from: Self.book) == .found(name: "Dana Lee", address: "+14155550199"), "mobile first")
        #expect(KumoroContacts.pick("dana lee", from: Self.book) == .found(name: "Dana Lee", address: "+14155550199"))
        #expect(KumoroContacts.pick("mom", from: Self.book) == .found(name: "Mom", address: "+919876543210"))
        #expect(KumoroContacts.pick("Sam Ortiz", from: Self.book) == .found(name: "Sam Ortiz", address: "sam@example.org"), "email when no phone")
        #expect(KumoroContacts.pick("Jose", from: Self.book) == .found(name: "José Núñez", address: "600111222"), "accents ignored")
    }

    @Test func unclearOrMissingPeopleAreAskedAboutNotGuessed() {
        guard case .problem(let two) = KumoroContacts.pick("Sam", from: Self.book) else { Issue.record("ambiguous"); return }
        #expect(two.contains("Sam Ortiz") && two.contains("Sam Patel") && two.hasSuffix("Which one?"))
        guard case .problem(let none) = KumoroContacts.pick("Priya", from: Self.book) else { Issue.record("missing"); return }
        #expect(none.contains("couldn’t find Priya"))
        guard case .problem(let bare) = KumoroContacts.pick("Old Fax", from: Self.book) else { Issue.record("no address"); return }
        #expect(bare.contains("no phone number or email"))
    }

    @MainActor @Test func resolveUsesNumbersDirectlyAndReportsDeniedAccess() async {
        defer { KumoroContacts.directory = nil }
        KumoroContacts.directory = { Self.book }
        #expect(await KumoroContacts.resolve("Dana") == .found(name: "Dana Lee", address: "+14155550199"))
        #expect(KumoroContacts.lastName == "Dana Lee")
        #expect(await KumoroContacts.resolve("+1 415 555 0123") == .found(name: "+14155550123", address: "+14155550123"))
        #expect(KumoroContacts.lastName == nil, "a raw number needs no contact name")
        KumoroContacts.directory = { nil }
        guard case .problem(let why) = await KumoroContacts.resolve("Dana") else { Issue.record("denied"); return }
        #expect(why.contains("Contacts access is off"))
    }

    @Test func textingANameParses() {
        guard case .message(let to, let body)? = KumoroAssistantCommand.parse("text Mom saying I'm running late") else {
            Issue.record("parse"); return
        }
        #expect(to == "Mom" && body == "I'm running late")
        guard case .call(let who)? = KumoroAssistantCommand.parse("call Dana Lee") else { Issue.record("call"); return }
        #expect(who == "Dana Lee")
    }
}
