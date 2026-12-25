import Foundation
import Testing
@testable import Kumoro

@MainActor @Suite(.serialized) struct KumoroRoundBudgetTests {
    @Test func navigationStepsGetALongerSettle() {
        #expect(KumoroSession.navigates(.openURL("https://poki.com")))
        #expect(KumoroSession.navigates(.key("Return")))
        #expect(KumoroSession.navigates(.open("Safari")))
        #expect(!KumoroSession.navigates(.key("space")))
        #expect(!KumoroSession.navigates(.click(.element("e1"), button: "left", count: 1)))
    }

    @Test func progressIsAScreenChange() {
        #expect(KumoroSession.madeProgress(["Clicked Play · confirmed: the screen changed there"]))
        #expect(KumoroSession.madeProgress(["Clicked · no change seen yet (check the screen before repeating it)"]), "unsure is not a stall")
        #expect(!KumoroSession.madeProgress([]))
        #expect(!KumoroSession.madeProgress(["Clicked X · nothing changed on screen (look before repeating it)"]))
        #expect(!KumoroSession.madeProgress(["FAILED: it isn't in the window that has focus"]), "a refused step repeated for ever")
        #expect(KumoroSession.madeProgress(["FAILED: the control changed", "Clicked Play · confirmed"]))
    }

    @Test func aLongTaskThatKeepsChangingTheScreenRunsPast30Turns() async {
        // 40 turns that each click and continue, then done: the old cap stopped at 30.
        let click = #"{"say":"Next","steps":[{"op":"click","at":"e1"}],"next":"continue"}"#
        let p = FakePlanner(Array(repeating: click, count: 40) + [#"{"say":"All done","steps":[],"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("keep going until the list is finished")
        await waitUntil(30) { s.goal == nil }
        #expect(p.turns.count == 41)
        #expect(s.lastError == nil)
        await s.end(reason: nil)
    }

    @Test func aTaskThatChangesNothingStopsAfterTenTurns() async {
        let wait = #"{"say":"Waiting","steps":[],"next":"continue"}"#
        let p = FakePlanner(Array(repeating: wait, count: 40))
        let s = await makeSession(p, actor: RecordingActor())
        s.submit("keep going until the list is finished")
        await waitUntil(30) { s.goal == nil }
        #expect(p.turns.count == KumoroSession.stallRounds)
        #expect(s.lastError?.contains("Nothing on screen changed") == true)
        await s.end(reason: nil)
    }
}
