import Foundation
import Testing
@testable import Kumoro

/// Knows when you are talking to it: speech about something else isn't picked up.
@Suite(.serialized) struct KumoroAddresseeTests {
    @Test func onlyTheNameOrAnApprovalAnswerSkipsTheCheck() {
        #expect(KumoroSession.addressed(named: true, awaitingApproval: false))
        #expect(KumoroSession.addressed(named: false, awaitingApproval: true))
        // Mid-conversation speech is still checked: in a demo you turn to the room between requests.
        #expect(!KumoroSession.addressed(named: false, awaitingApproval: false))
    }

    @Test func theCheckKnowsTheLastExchange() {
        let lone = KumoroSession.overheardNote(recent: nil)
        #expect(lone.contains("without your name") && !lone.contains("You were talking"))
        let followUp = KumoroSession.overheardNote(recent: (asked: "open Notes", replied: "Opened Notes.", ago: 6))
        #expect(followUp.contains("they asked \"open Notes\"") && followUp.contains("you answered \"Opened Notes.\""))
        #expect(followUp.contains("Turning to other people"))
    }

    @Test func ignoreIsAWholeReplyOnly() throws {
        for reply in ["ignore", "Ignore.", "ignore\n", "ignore not a request"] {
            let d = try KumoroLines.parse(reply, ids: [], final: true)
            #expect(d.ignored && d.steps.isEmpty && d.reply == nil, "\(reply)")
        }
        let acted = try KumoroLines.parse("k cmd+n\ncontinue", ids: [], final: true)
        #expect(!acted.ignored)
    }

    @MainActor @Test func overheardChatterIsDroppedSilentlyAndCanBeClaimed() async {
        let planner = FakePlanner(["ignore", "k cmd+n\ndone"]), actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = false
        s.lastExchange = nil
        s.heardFinal("yeah I'll send the deck to Priya after lunch")
        await waitUntil { planner.turns.count >= 1 && s.goal == nil }
        #expect(planner.turns[0].notes.joined(separator: " ").contains("without your name"))
        #expect(s.reply == nil && actor.ran.isEmpty && s.recents.isEmpty && s.lastExchange == nil)
        #expect(s.lastIgnored?.text == "yeah I'll send the deck to Priya after lunch")
        #expect(!s.log.contains { $0.kind == .user })
        // Kumoro got it wrong: "that was for you" runs the words, with no overheard note.
        s.heardFinal("that was for you")
        await waitUntil { planner.turns.count >= 2 && s.goal == nil }
        #expect(!planner.turns[1].notes.joined(separator: " ").contains("without your name"))
        #expect(actor.ran == [.key("cmd+n")])
        await s.end(reason: nil)
    }

    @MainActor @Test func namedSpeechIsNeverQuestionedAndFollowUpsCarryTheExchange() async {
        let planner = FakePlanner([]), actor = RecordingActor()
        var acted = false
        planner.respond = { turn in
            if turn.notes.joined(separator: " ").contains("without your name") { return ("ignore", 0) }
            if acted { return (#"{"next":"done"}"#, 0) }
            acted = true
            return ("k cmd+n\ndone", 0)
        }
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = false
        s.lastExchange = nil
        s.heardFinal("Kumo make a new note please")
        await waitUntil { planner.turns.count >= 1 && s.goal == nil }
        #expect(!planner.turns[0].notes.joined(separator: " ").contains("without your name"))
        // Turning to the audience right after: checked, with the exchange it might follow, and dropped.
        let before = planner.turns.count
        s.heardFinal("so as you can see it just made the note by itself")
        await waitUntil { planner.turns.count > before && s.goal == nil }
        let note = planner.turns[before].notes.joined(separator: " ")
        #expect(note.contains("without your name") && note.contains("they asked \"Kumo make a new note please\""))
        #expect(actor.ran == [.key("cmd+n")] && s.lastIgnored != nil)
        await s.end(reason: nil)
    }

    @MainActor @Test func typedRequestsAreAlwaysForKumoro() async {
        let planner = FakePlanner(["k cmd+n\ndone"]), actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = false
        s.lastExchange = nil
        s.submit("make a new note")
        await waitUntil { planner.turns.count >= 1 && s.goal == nil }
        #expect(!planner.turns[0].notes.joined(separator: " ").contains("without your name"))
        #expect(actor.ran == [.key("cmd+n")])
        await s.end(reason: nil)
    }
}

/// "can it intelligently know if I am interrupting… not with a keyword."
@Suite(.serialized) struct KumoroTalkOverTests {
    @MainActor @Test func talkingOverATaskHoldsItsNextActionAndTheModelDecides() async {
        let planner = FakePlanner(["k cmd+n\ncontinue", "k cmd+t\ndone"]), actor = RecordingActor()
        planner.delays = [0: 0.3]
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = false
        s.submit("make a new note")
        await waitUntil { planner.turns.count == 1 }
        s.heardPartial("so as you can see")                  // talking to the room while it works
        try? await Task.sleep(for: .milliseconds(600))
        #expect(actor.ran.isEmpty, "the next action waits while you're talking")
        #expect(s.goal == "make a new note", "nothing was cancelled")
        s.heardFinal("so as you can see it does this by itself")
        await waitUntil { planner.turns.count >= 2 }
        #expect(actor.ran.first == .key("cmd+n"))
        let steer = planner.turns[1].steer ?? ""
        #expect(steer.contains("microphone") && steer.contains("it does this by itself"), "the user's channel, not screen evidence")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.contains(.key("cmd+t")), "carried on with the same task")
        await s.end(reason: nil)
    }

    @MainActor @Test func theHoldLiftsOnItsOwnDuringLongNarration() async {
        let planner = FakePlanner(["k cmd+n\ndone"]), actor = RecordingActor()
        planner.delays = [0: 0.2]
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = false
        s.talkHoldLimit = 0.5
        s.submit("make a new note")
        await waitUntil { planner.turns.count == 1 }
        for _ in 0..<12 { s.heardPartial("and this part of the demo is about the launcher"); try? await Task.sleep(for: .milliseconds(100)) }
        #expect(actor.ran == [.key("cmd+n")], "keeps working if you just keep talking")
        await s.end(reason: nil)
    }

    @Test func theNoteLetsTheModelTellInterruptionsFromTalk() {
        let note = KumoroSession.heardDuringTaskNote(["actually make it a list"])
        #expect(note.contains("actually make it a list") && note.contains("carry on with the task"))
    }
}
