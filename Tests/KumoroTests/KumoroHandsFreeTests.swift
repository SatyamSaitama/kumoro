import Foundation
import Testing
@testable import Kumoro

/// Scripted observations, no real mic, mouse, applications, or network.
@MainActor private final class HandsFreeReplay {
    var look = fakeLook()
    var now: TimeInterval = 100
    let actor = RecordingActor()
    let planner = FakePlanner([])
    let seed: Int

    init(seed: Int) {
        self.seed = seed
        look.anchor = .init(pid: 21, app: "Safari", window: 9, title: "Fixture", at: now)
        if seed % 2 == 1 { look.elements.swapAt(0, 1) }
    }

    func session() async -> KumoroSession {
        let s = await makeSession(planner, actor: actor)
        s.numbersEnabled = true
        s.controlsEnabled = true
        s.clock = { self.now }
        s.anchorNow = { self.look.anchor }
        s.looker = { _, _ in self.look }
        s.keyboardTarget = { scope in
            .init(pid: 21, app: "Safari", bundle: "test", window: self.look.anchor?.window ?? 0, scope: scope)
        }
        return s
    }

    func say(_ words: String, to s: KumoroSession) async {
        s.heardPartial(words)
        s.heardFinal(words)
        await waitUntil(2) { s.goal == nil || s.approval != nil }
    }
}

extension KumoroSessionTests {
    @MainActor @Test func gridRequiresFinalApproval() async {
        let r = HandsFreeReplay(seed: 0)
        r.look.elements = []
        let s = await r.session()
        await r.say("show grid", to: s)
        await r.say("click five", to: s)
        #expect(s.approval != nil && r.actor.ran.isEmpty)
        s.heardPartial("yes")
        s.heardFinal("no")
        await waitUntil(2) { s.goal == nil }
        #expect(r.actor.ran.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func replayReorderedTargetsAndAnimatedMenus() async {
        for seed in [0, 1] {
            for moved in [false, true] {
                let r = HandsFreeReplay(seed: seed)
                let s = await r.session()
                await r.say("Show numbers", to: s)
                #expect(s.labels?.entries.count == 3)
                if moved { r.look.elements[0].rect.origin.y += 0.04 }
                await r.say("Actually, click number one", to: s)
                let expected = KumoroStep.click(.element(seed == 0 ? "e1" : "e2"), button: "left", count: 1)
                #expect(r.actor.ran == (moved ? [] : [expected]))
                #expect(r.planner.turns.isEmpty)
                await s.end(reason: nil)
            }
        }
    }

    @MainActor @Test func replayExpiredOrMovedSend() async {
        for expired in [false, true] {
            let r = HandsFreeReplay(seed: 0)
            let s = await r.session()
            await r.say("Show numbers", to: s)
            await r.say("Click three", to: s)
            #expect(s.approval != nil)
            s.heardPartial("yes")
            s.heardFinal("Yes but first check the recipient")
            s.heardFinal("someone in the background")
            #expect(s.approval != nil && r.actor.ran.isEmpty)
            if expired { r.now += 31 } else { r.look.anchor?.window = 10 }
            s.heardFinal("yes")
            await waitUntil(2) { s.goal == nil }
            #expect(r.actor.ran.isEmpty)
            await s.end(reason: nil)
        }
    }

    @MainActor @Test func replayLateReplyWaitAndEnd() async {
        let r = HandsFreeReplay(seed: 1)
        let s = await r.session()
        r.planner.respond = { _ in (#"{"steps":[{"op":"click","at":"e1"}],"next":"done"}"#, 2) }
        s.heardFinal("choose the blue item")
        await waitUntil(2) { !r.planner.turns.isEmpty }
        s.heardFinal("quiet")
        #expect(s.goal != nil)
        s.heardFinal("wait for me")
        s.heardFinal("click one")
        #expect(s.goal == nil && r.actor.released > 0)
        s.heardFinal("resume")
        await r.say("show numbers", to: s)
        #expect(s.labels != nil)
        s.heardPartial("Stop")
        s.heardFinal("End session")
        await waitUntil(2) { !s.isActive }
        #expect(!s.isActive && r.actor.ran.isEmpty && s.labels == nil && s.conversation.isEmpty)
    }

    @MainActor @Test func nativePermissionFocusAndDecline() async {
        let r = HandsFreeReplay(seed: 0)
        let s = await r.session()
        var changes = 0
        s.performNative = { _, _ in changes += 1; return "Verified" }
        s.permission = .observeOnly
        await r.say("turn the volume down a little", to: s)
        #expect(changes == 0)
        s.permission = .askEveryTime
        await r.say("volume up", to: s)
        r.look.anchor?.window = 10
        s.approve()
        await waitUntil(2) { s.goal == nil }
        #expect(changes == 0)
        s.permission = .pauseOnRisk
        await r.say("switch audio output to fixture", to: s)
        #expect(s.approval != nil)
        s.heardFinal("no")
        await waitUntil(2) { s.goal == nil }
        await r.say("volume down", to: s)
        #expect(changes == 1 && r.planner.turns.isEmpty)
        await s.end(reason: nil)
    }
}

@Test func handsFreeGrammarAndEditing() {
    #expect(WakeWordListener.kumoroCommand("Kumoro, open Finder.") == "open finder")
    #expect(WakeWordListener.kumoroCommand("I watched Kumoro yesterday") == nil)
    #expect(KumoroLabelCommand.parse("right-click 4") == .click(4, right: true, open: false))
    #expect(KumoroLabelCommand.parse("drag 3 to 8") == .drag(3,8))
    #expect(KumoroLabelCommand.parse("open number three") == .click(3, right: false, open: true))
    #expect(KumoroNative.parse("turn the volume down a little") == .level(brightness: false, delta: -5, absolute: nil))
    #expect(KumoroNative.parse("volume up and send") == nil)
    #expect(KumoroNative.parse("turn off wifi") == nil)
    let value = "🍎 One. Two."
    func edit(_ speech: String, editing: Bool = true) -> KumoroEdit? {
        KumoroEdit.parse(speech, value: value, selection: NSRange(location: value.utf16.count, length: 0), editing: editing)
    }
    #expect(edit("replace One with Three") == KumoroEdit(range: NSRange(location: 3, length: 3), replacement: "Three"))
    #expect(edit("select o") == nil)
    #expect(edit("stop", editing: false)?.replacement == " stop")
    #expect(edit("new paragraph", editing: false)?.replacement == "\n\n")
    #expect(edit("spell A B C", editing: false)?.replacement == " ABC")
    #expect(edit("delete the last sentence")?.range == NSRange(location: 7, length: 5))
    #expect(KumoroSpeechTiming.elapsed(10, 13, approval: 2500) == 500)
}

extension KumoroSessionTests {
    @MainActor @Test func duplicateControlAndGridPreview() async {
        let r = HandsFreeReplay(seed: 0)
        r.look.elements[1].text = r.look.elements[0].text
        let s = await r.session()
        await r.say("click Blue", to: s)
        #expect(s.labels?.entries.count == 2 && r.actor.ran.isEmpty)
        await r.say("actually, click two", to: s)
        #expect(r.actor.ran == [.click(.element("e2"), button: "left", count: 1)])
        await r.say("show grid", to: s)
        await r.say("zoom five", to: s)
        await r.say("preview two", to: s)
        #expect(s.labels?.preview == 2)
        await r.say("nudge right", to: s)
        r.look.layoutLight = Array(repeating: 200, count: 64 * 48)
        await r.say("click two", to: s)
        #expect(r.actor.ran.count == 1 && s.labels == nil)
        await s.end(reason: nil)
    }

    @MainActor @Test func tutorialHandoffExecutesOnlyTheShownClick() async {
        let r = HandsFreeReplay(seed: 0)
        r.planner.replies = [
            #"{"say":"Click Blue","steps":[{"op":"click","at":"e1"}],"next":"continue"}"#,
            #"{"reply":"Check the active tab.","next":"done"}"#
        ]
        let s = await r.session()
        s.mode = .teach
        s.simulateLearner = true
        s.submit("Walk me through selecting Blue")
        await waitUntil(2) { s.waitingForLearner }
        #expect(s.waitingForLearner && r.actor.ran.isEmpty)
        s.heardFinal("do this step for me")
        await waitUntil(2) { s.goal == nil }
        #expect(r.actor.ran == [.click(.element("e1"), button: "left", count: 1)])
        #expect(s.taskMode == .teach && r.planner.turns.count == 2)
        await s.end(reason: nil)
    }

    @MainActor @Test func sameRequestCannotRepeatSubmission() async {
        let r = HandsFreeReplay(seed: 1)
        r.planner.replies = [
            #"{"steps":[{"op":"click","at":"e3"},{"op":"click","at":"e3"}],"next":"done"}"#
        ]
        let s = await r.session()
        s.submit("Send fixture to Leah")
        await waitUntil(2) { s.approval != nil }
        s.heardFinal("Yes")
        await waitUntil(2) { s.goal == nil }
        #expect(r.actor.ran.count == 1 && s.approval == nil)
        await s.end(reason: nil)
    }
}
