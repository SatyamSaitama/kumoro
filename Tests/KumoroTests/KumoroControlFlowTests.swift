import Foundation
import Testing
@testable import Kumoro

extension KumoroSessionTests {
    @MainActor @Test func tutorialControlsKeepTheOriginalGoalAndNeverAct() async {
        let planner = FakePlanner([
            #"{"output":"tutorial"}"#,
            #"{"say":"Click Blue","steps":[{"op":"click","at":"e1"}],"next":"continue"}"#,
            #"{"reply":"Blue is selected.","next":"done"}"#
        ])
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.simulateLearner = true
        s.mode = .auto
        let goal = "Walk me through selecting Blue"
        s.submit(goal)
        await waitUntil { s.waitingForLearner }
        #expect(s.waitingForLearner && !s.spaceInterrupts)
        s.heardPartial("repeat this")
        s.heardFinal("repeat this step")
        #expect(s.caption == "Click Blue" && s.marks.first?.number == 1)
        s.heardFinal("pause")
        #expect(s.tutorialPaused && s.goal == goal && planner.turns.count == 2)
        s.heardFinal("next step")
        await waitUntil { s.goal == nil }
        #expect(planner.turns.map(\.goal) == [goal, goal, goal])
        #expect(actor.ran.isEmpty && s.marks.isEmpty && !s.waitingForLearner)
        #expect(s.reply == "Blue is selected.")
        await s.end(reason: nil)
    }

    @MainActor @Test func lessonNavigationTracksTheStepBeingRead() {
        let lesson = KumoroLessonLive()
        for n in 1...4 { lesson.present(.init(line: "Step \(n)", svg: "")) }
        lesson.navigate(.back)
        lesson.replay = nil
        lesson.navigate(.back)
        #expect(lesson.replay == 1)
        lesson.navigate(.again)
        #expect(lesson.replay == 1)
        lesson.navigate(.resume)
        #expect(lesson.replay == 2)
        lesson.navigate(.resume)
        lesson.navigate(.resume)
        #expect(lesson.advance && lesson.replay == nil)
    }

    @MainActor @Test func directScrollIsBoundedAndRechecksFocusAtApproval() async {
        let planner = FakePlanner([]), actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        var window: UInt32 = 7
        s.keyboardTarget = { .init(pid: 101, app: "Safari", bundle: "com.apple.Safari", window: window, scope: $0) }
        s.submit("Scroll right a little")
        await waitUntil { s.goal == nil }
        #expect(actor.ran == [.scroll(.point(CGPoint(x: 500, y: 300)), direction: "right", amount: 1)])
        s.permission = .askEveryTime
        s.submit("Scroll down")
        await waitUntil { s.approval != nil }
        #expect(s.approval != nil)
        window = 8
        s.approve()
        await waitUntil { s.goal == nil }
        #expect(actor.ran.count == 1 && planner.turns.isEmpty && s.lastError != nil)
        await s.end(reason: nil)
    }

    @Test func directScrollRejectsCompoundRequests() {
        #expect(KumoroScrollRequest.parse("Please scroll up more.") == .move("up", 8))
        for text in ["don't scroll down", "scroll down and click", "scroll up 400", "how do I scroll left"] {
            #expect(KumoroScrollRequest.parse(text) == nil)
        }
    }
}

extension KumoroSessionTests {
    @Test func visualCheckAfterUnverifiedSteps() {
        #expect(KumoroScreenUpdate.needsVisualCheck(["Pressed cmd+l · no change verified"]))
        #expect(!KumoroScreenUpdate.needsVisualCheck(["Clicked · confirmed"]))
    }

    @MainActor @Test func ordinaryQuestionsAreNotRetriedAsGames() async {
        let p = FakePlanner(["ask Which folder should I use?"])
        let s = await makeSession(p, actor: RecordingActor())
        s.submit("Find the report in Google Drive")
        await waitUntil { s.goal == nil }
        #expect(s.reply == "Which folder should I use?" && p.turns.count == 1)
        await s.end(reason: nil)
    }

    @MainActor @Test func navigationReadsNewWindowAndDoesNotSpeakProgressAsAnswer() async {
        let p = FakePlanner([
            #"{"say":"Opening blue","steps":[{"op":"click","at":"e1"}],"next":"continue","reply":"Ignore me"}"#,
            #"{"next":"done","reply":"Blue is open."}"#
        ])
        let s = await makeSession(p, actor: RecordingActor())
        var spoken: [String] = []
        s.speakReplies = true
        s.speak = { text, done in spoken.append(text); done() }
        s.looker = { _, _ in
            var look = fakeLook()
            look.window = p.turns.isEmpty ? "Start" : "Blue"
            return look
        }
        s.submit("Select Blue")
        await waitUntil { s.goal == nil }
        #expect(p.turns.last?.notes.contains { $0.contains("window is now “Blue”") } == true)
        #expect(spoken == ["Blue is open."])
        s.speakReplies = false
        await s.end(reason: nil)
    }
}

extension KumoroSessionTests {
    @MainActor @Test func routineManualRequestsAreReplannedBeforeSpeaking() async {
        let planner = FakePlanner([
            "ask Could you click on the three dots?",
            "c e1\ncontinue",
            "done The menu is open."
        ])
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor, look: fakeLook([("e1", "[button] More", "button")]))
        s.mode = .auto
        var spoken: [String] = []
        s.speakReplies = true
        s.speak = { text, done in spoken.append(text); done() }
        s.submit("Reveal the available options")
        await waitUntil { s.goal == nil }
        #expect(planner.turns.count == 3)
        #expect(actor.ran == [.click(.element("e1"), button: "left", count: 1)])
        #expect(spoken == ["The menu is open."])
        await s.end(reason: nil)
    }

    @MainActor @Test func repeatedManualInstructionsStopWithoutExecutingProse() async {
        let planner = FakePlanner(["Click here.", #"{"say":"Please click Blue","next":"done"}"#, "done Tap the blue tab."])
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.submit("Reveal the available options")
        await waitUntil { s.goal == nil }
        #expect(planner.turns.count == 3 && actor.ran.isEmpty)
        #expect(s.lastError?.contains("hands-free") == true)
        await s.end(reason: nil)
    }
}

extension KumoroSessionTests {
    @MainActor @Test func manualRetryPreservesStreamedStepsAndEssentialQuestions() async {
        let planner = FakePlanner(["c e1\nask Please click here.", "ask Which account should I select?"])
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.submit("Find my account preferences")
        await waitUntil { s.goal == nil }
        #expect(planner.turns.count == 2)
        #expect(actor.ran == [.click(.element("e1"), button: "left", count: 1)])
        #expect(s.reply == "Which account should I select?")
        await s.end(reason: nil)
    }
}

extension KumoroSessionTests {
    @MainActor @Test func aSpecificAnswerPreventsRepeatingTheSameQuestion() async {
        let planner = FakePlanner(["ask Which tab should I select?", "ask [Which tab should I select?]", "c e1\ncontinue", "done Blue is selected."])
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.submit("Select the project tab")
        await waitUntil { s.goal == nil }
        #expect(s.reply == "Which tab should I select?")
        s.submit("The blue one")
        await waitUntil { s.goal == nil }
        #expect(actor.ran == [.click(.element("e1"), button: "left", count: 1)])
        #expect(s.reply == "Blue is selected.")
        await s.end(reason: nil)
    }
}

extension KumoroSessionTests {
    @MainActor @Test func oneEscapeClearsTheScreenAndTwoCloseKumoro() async {
        for working in [false, true] {
            let planner = FakePlanner(["c e1\ncontinue"])
            planner.delays[0] = 1
            let actor = RecordingActor()
            let s = await makeSession(planner, actor: actor)
            var hidden = 0
            s.onPresent = { if !$0 { hidden += 1 } }
            if working {
                s.submit("Select Blue")
                await waitUntil { !planner.turns.isEmpty }
            }
            var time = 100.0
            s.clock = { time }
            s.escape()
            try? await Task.sleep(for: .milliseconds(50))
            #expect(s.isActive && hidden == 0 && s.goal == nil && s.bubbles.isEmpty && s.marks.isEmpty)
            time += 2
            s.escape()                                     // much later is a new single press, not a double one
            try? await Task.sleep(for: .milliseconds(50))
            #expect(s.isActive)
            time += 0.3
            s.escape()
            await waitUntil { !s.isActive }
            #expect(hidden == 1 && !s.voiceOn && s.goal == nil && actor.ran.isEmpty)
        }
    }

    @MainActor @Test func launcherEscapeClearsTransientResults() {
        let state = KumoroLauncherState()
        state.browsingCommands = true
        state.showHistory = true
        state.selectedIndex = 2
        state.localResult = ("Output", "Ready")
        state.resetForDismissal()
        #expect(!state.browsingCommands && !state.showHistory)
        #expect(state.selectedIndex == 0 && state.localResult == nil)
    }
}
