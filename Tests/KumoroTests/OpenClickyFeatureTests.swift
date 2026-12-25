import Foundation
import Testing
@testable import Kumoro

@Suite struct AutomationParsingTests {
    @Test func weekdaysWithTime() {
        let a = Automation.parse("Every weekday at 9am summarize my email")
        #expect(a?.time == "9:00")
        #expect(a?.days == [2, 3, 4, 5, 6])
        #expect(a?.prompt == "summarize my email")
    }

    @Test func partsOfDayAndWeekdays() {
        #expect(Automation.parse("each morning check my email")?.time == "8:00")
        #expect(Automation.parse("every evening at 6 draft my standup")?.time == "18:00")
        let m = Automation.parse("every monday at 10:30 pm, remind me to send the report")
        #expect(m?.time == "22:30")
        #expect(m?.days == [2])
        #expect(m?.prompt == "remind me to send the report")
        #expect(Automation.parse("every day at 7 to water the plants")?.prompt == "water the plants")
    }

    @Test func ordinaryRequestsAreNotAutomations() {
        #expect(Automation.parse("every time I open safari it crashes") == nil)
        #expect(Automation.parse("summarize my email") == nil)
    }

    @Test func dueOnlyAtItsMinuteAndDays() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let monday9 = cal.date(from: DateComponents(year: 2026, month: 9, day: 28, hour: 9, minute: 0))!   // a Monday
        let a = Automation(prompt: "x", time: "9:00", days: [2, 3, 4, 5, 6])
        #expect(a.isDue(monday9, calendar: cal))
        #expect(!a.isDue(monday9.addingTimeInterval(60), calendar: cal))
        #expect(!Automation(prompt: "x", time: "9:00", days: [1, 7]).isDue(monday9, calendar: cal))
        var ran = a; ran.lastRun = monday9
        #expect(!ran.isDue(monday9.addingTimeInterval(20), calendar: cal))
    }
}

@Suite struct WakeWordTests {
    @Test func findsTheCommandAfterThePhrase() {
        #expect(WakeWordListener.command(after: "hey kumoro", in: "Hey Kumoro, turn the volume down") == "turn the volume down")
        #expect(WakeWordListener.command(after: "hey kumoro", in: "okay kumoro open safari") == "open safari")
        #expect(WakeWordListener.command(after: "hey kumoro", in: "hey kumoro") == "")
        #expect(WakeWordListener.command(after: "hey kumoro", in: "we talked about the kumoro app") == nil)
    }
}

@Suite struct ControlBridgeRequestTests {
    @Test func parsesJSONPosts() {
        let body = #"{"x":640,"y":400,"caption":"Here"}"#
        let raw = "POST /point?token=abc HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let r = HTTPRequest(Data(raw.utf8))
        #expect(r?.path == "/point")
        #expect(r?.query["token"] == "abc")
        #expect(r?.json["caption"] as? String == "Here")
    }

    @Test func waitsForTheWholeBody() {
        let raw = "POST /speak HTTP/1.1\r\nContent-Length: 50\r\n\r\n{\"text\":"
        #expect(HTTPRequest(Data(raw.utf8)) == nil)
    }
}

@MainActor @Suite struct MeetingNotesTests {
    @Test func picksOutMyActionItems() {
        let notes = """
            ## Summary
            - Agreed to ship on Friday.
            ## Action items
            - [ ] Me: send the deck to Priya (due Thursday)
            - [ ] Them: review the budget
            - [ ] I: book the room
            """
        #expect(AppState.myActionItems(notes) == ["send the deck to Priya (due Thursday)", "book the room"])
        #expect(AppState.firstSummaryLine(notes) == "Agreed to ship on Friday.")
    }

    @Test func dropsMicLinesThatEchoTheCall() {
        let t = Date()
        let lines = [
            MeetingRecorder.Line(at: t, who: "Them", text: "We should move the launch to next Tuesday"),
            MeetingRecorder.Line(at: t.addingTimeInterval(2), who: "Me", text: "should move the launch to next Tuesday"),
            MeetingRecorder.Line(at: t.addingTimeInterval(5), who: "Me", text: "Sounds good, I'll update the plan"),
        ]
        let kept = MeetingRecorder.dedupe(lines)
        #expect(kept.count == 2)
        #expect(kept.last?.text == "Sounds good, I'll update the plan")
    }

    @Test func recognisesMeetingPhrases() {
        #expect(AppState.looksLikeMeetingCommand("Take meeting notes"))
        #expect(AppState.looksLikeMeetingCommand("stop taking notes."))
        #expect(!AppState.looksLikeMeetingCommand("take notes on this article in Notes"))
    }
}

@MainActor @Suite struct ClickyIdeasTests {
    @Test func speechDropsMarkdownLinksAndCode() {
        let s = AppState.forSpeech("**Open** the [Settings page](https://example.com/x), e.g. via ⌘, then:\n- run this:\n```\nls -la\n```")
        #expect(!s.contains("**"))
        #expect(!s.contains("https://"))
        #expect(!s.contains("ls -la"))
        #expect(s.contains("Settings page"))
        #expect(s.contains("for example"))
        #expect(AppState.forSpeech("open binary_search.py") == "open binary_search.py")
    }

    @Test func sayHiPhrases() {
        #expect(AppState.looksLikeSayHi("Say hi!"))
        #expect(AppState.looksLikeSayHi("look around"))
        #expect(!AppState.looksLikeSayHi("say hi to Priya on WhatsApp"))   // that's a message to send
        #expect(!AppState.looksLikeSayHi("summarize this page"))
    }
}

@MainActor @Suite struct TalkReplyParsingTests {
    func parsed(_ raw: String) -> [String: Any]? {
        let n = AppState.normalizeTalkJSON(raw)
        return (try? JSONSerialization.jsonObject(with: Data(n.utf8))) as? [String: Any]
    }

    @Test func proseWithFunctionCallsBlock() {
        let raw = """
            I can see Safari has 7 tabs open. I'll close them all using cmd+w repeatedly.
            <function_calls>
            [{"do":"key","keys":"cmd+w, cmd+w, cmd+w"},{"do":"wait","seconds":1}]
            </function_calls>
            """
        let obj = parsed(raw)
        #expect((obj?["actions"] as? [[String: Any]])?.count == 2)
        let say = obj?["say"] as? String ?? ""
        #expect(say.hasPrefix("I can see Safari has 7 tabs open"))
        #expect(!say.contains("function_calls") && !say.contains("{"))
    }

    @Test func fencedJSONActions() {
        let obj = parsed("Opening it now.\n```json\n[{\"do\":\"open\",\"app\":\"Safari\"}]\n```")
        #expect((obj?["actions"] as? [[String: Any]])?.first?["app"] as? String == "Safari")
        #expect(obj?["say"] as? String == "Opening it now.")
    }

    @Test func proseAroundAFullReply() {
        let obj = parsed("Sure! {\"say\":\"Done.\",\"actions\":[{\"do\":\"key\",\"keys\":\"cmd+t\"}]}")
        #expect(obj?["say"] as? String == "Done.")
    }

    @Test func normalRepliesAreUntouched() {
        let raw = #"{"say":"Hi","marks":[],"actions":[]}"#
        #expect(AppState.normalizeTalkJSON(raw) == raw)
    }
}
