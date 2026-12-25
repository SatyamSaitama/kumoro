import Testing
@testable import Kumoro

/// The end-of-task "What I did" list: a short trace of the steps that ran and changed something.
@Suite struct KumoroActivityTests {
    @Test func repeatsMergeAndLongListsAreCapped() {
        #expect(KumoroSession.activitySummary([]) == [])
        #expect(KumoroSession.activitySummary(["Click “Play”", "Click “Play”", "Click “Play”", "Type “Ada” into “Name”"])
                == ["Click “Play” ×3", "Type “Ada” into “Name”"])
        // Not merged when separated: the order of what happened stays readable.
        #expect(KumoroSession.activitySummary(["Press tab", "Click “OK”", "Press tab"]) == ["Press tab", "Click “OK”", "Press tab"])
        let many = (1...9).map { "Click “Row \($0)”" }
        let capped = KumoroSession.activitySummary(many, limit: 4)
        #expect(capped == ["Click “Row 1”", "Click “Row 2”", "Click “Row 3”", "…and 6 more steps"])
        #expect(KumoroSession.activitySummary(Array(many.prefix(5)), limit: 4).last == "…and 2 more steps")
    }

    @MainActor @Test func aTaskRecordsWhatItChangedAndANewTaskStartsClean() async {
        let p = FakePlanner([#"{"say":"Clicking Green","steps":[{"op":"click","at":"e2"}],"reply":"Selected Green.","next":"done"}"#,
                             #"{"next":"done"}"#,
                             #"{"reply":"It is green.","next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil && p.turns.count == 2 }
        #expect(s.activity.count == 1)
        #expect(s.activity.first?.hasPrefix("Click “") == true)
        // A question that changes nothing starts with an empty list.
        s.submit("What colour is the tab?")
        await waitUntil { s.goal == nil && p.turns.count == 3 }
        #expect(s.activity.isEmpty)
        await s.end(reason: nil)
    }
}

@Suite struct KumoroFollowUpContextTests {
    @Test func aFreshChangingTaskBecomesContextForTheNextRequest() throws {
        let note = try #require(KumoroSession.previousTaskNote(goal: "Turn on dark mode", activity: ["Click “Dark mode”"], ago: 12))
        #expect(note.contains("“Turn on dark mode”"))
        #expect(note.contains("Click “Dark mode”"))
        #expect(note.contains("undo"))
        #expect(KumoroSession.previousTaskNote(goal: "What time is it?", activity: [], ago: 5) == nil, "nothing changed")
        #expect(KumoroSession.previousTaskNote(goal: "Turn on dark mode", activity: ["Click “Dark mode”"], ago: 600) == nil, "too old")
    }

    @MainActor @Test func undoThatSeesWhatTheLastTaskChanged() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e2"}],"reply":"Selected Green.","next":"done"}"#,
                             #"{"next":"done"}"#,
                             #"{"reply":"Undone.","next":"done"}"#,
                             #"{"reply":"Still undone.","next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil && p.turns.count == 2 }
        s.submit("Undo that")
        await waitUntil { s.goal == nil && p.turns.count == 3 }
        #expect(p.turns[2].notes.contains { $0.hasPrefix("Previous task") && $0.contains("Select the green tab") } == true)
        // One shot: a later request in the same session doesn't carry it again (nothing changed in between).
        s.submit("Thanks, what colour is it now?")
        await waitUntil { s.goal == nil && p.turns.count == 4 }
        #expect(p.turns[3].notes.contains { $0.hasPrefix("Previous task") } == false)
        await s.end(reason: nil)
    }
}
