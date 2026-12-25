import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroUserHoldTests {
    @Test func waitsForQuietThenNeedsOneFreshLook() {
        var h = KumoroUserHold(resumeAfter: 2)
        #expect(!h.needsCheck)
        h.input(.pointer, at: 10)
        #expect(h.paused && h.stale)
        #expect(h.holding(at: 11.9))
        h.input(.pointer, at: 11.5)              // more input pushes the resume out
        #expect(h.holding(at: 13.4))
        #expect(!h.holding(at: 13.5))
        h.resumed()
        #expect(!h.paused && h.needsCheck)       // still owes a fresh look
        h.looked()
        #expect(!h.needsCheck)
    }

    @Test func typingWaitsALittleLonger() {
        var h = KumoroUserHold(resumeAfter: 1)
        h.input(.keys, at: 0)
        #expect(h.holding(at: 1.4))
        #expect(!h.holding(at: 1.5))
    }

    @Test func givesUpWhenTheUserKeepsWorking() {
        var h = KumoroUserHold(resumeAfter: 2)
        h.input(.pointer, at: 0)
        h.input(.pointer, at: 119)
        #expect(!h.expired(at: 119))
        #expect(h.expired(at: 120))
    }

    @Test func zeroMeansStop() {
        #expect(!KumoroUserHold(resumeAfter: 0).pauses)
        #expect(KumoroUserHold.title(0) == "Stop the task")
        #expect(KumoroUserHold.title(2).contains("2 s"))
    }
}

/// The user grabs the mouse mid-task: Kumoro waits, drops the old plan, looks again and carries on.
@MainActor final class SlowActor: KumoroActing {
    var ran: [KumoroStep] = []
    var cut = 0
    var onRun: ((KumoroStep) -> Void)?
    var released = 0
    func releaseHeld() { released += 1 }
    func run(_ step: KumoroStep, look: KumoroLook, speed: Double) async throws -> String {
        ran.append(step)
        onRun?(step)
        do { try await Task.sleep(for: .milliseconds(300)) } catch { cut += 1; throw error }
        return "ok"
    }
}

@Suite(.serialized) struct KumoroPauseOnInputTests {
    @MainActor @Test func pausesThenCarriesOnWithAFreshLook() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e1"},{"op":"click","at":"e2"}],"next":"continue"}"#,
                             #"{"steps":[{"op":"click","at":"e3"}],"next":"continue"}"#,
                             #"{"reply":"Done.","next":"done"}"#])
        let a = SlowActor()
        let tabs = fakeLook([("e1", "[tab] Blue", "tab"), ("e2", "[tab] Green", "tab"), ("e3", "[tab] Red", "tab")])
        let s = await makeSession(p, actor: RecordingActor(), look: tabs)
        s.actor = a
        s.resumeAfterInput = 1
        s.frontApp = { 42 }
        a.onRun = { [weak s] step in
            if step == .click(.element("e1"), button: "left", count: 1) {
                Task { @MainActor in s?.userInput("clicked") }
            }
        }
        s.submit("Click the tabs")
        await waitUntil { s.pausedForUser }
        #expect(s.pausedForUser)
        #expect(s.takeoverNotice?.hasPrefix("Paused") == true)
        #expect(s.goal != nil)                    // the task is still alive
        await waitUntil { s.goal == nil }
        #expect(!s.pausedForUser)
        #expect(a.cut == 1)                       // the step in flight was cut short
        #expect(a.released >= 1)
        // The old plan's second click never ran; the model looked again and its new step did.
        #expect(!a.ran.contains(.click(.element("e2"), button: "left", count: 1)))
        #expect(a.ran.contains(.click(.element("e3"), button: "left", count: 1)))
        #expect(p.turns[1].results.contains { $0.contains("used the mouse or keyboard") })
        #expect(s.reply == "Done.")
        await s.end(reason: nil)
    }

    @MainActor @Test func switchingAppsWhilePausedStops() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e1"},{"op":"click","at":"e2"}],"next":"continue"}"#])
        let a = SlowActor()
        let s = await makeSession(p, actor: RecordingActor())
        s.actor = a
        s.resumeAfterInput = 1
        var front: pid_t = 42
        s.frontApp = { front }
        a.onRun = { [weak s] _ in Task { @MainActor in s?.userInput("clicked"); front = 7 } }
        s.submit("Click the tabs")
        await waitUntil { s.goal == nil }
        #expect(s.say.contains("switched apps"))
        #expect(p.turns.count == 1)
        await s.end(reason: nil)
    }

    @MainActor @Test func stopSettingKeepsTheOldBehaviour() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e1"},{"op":"click","at":"e2"}],"next":"continue"}"#])
        let a = SlowActor()
        let s = await makeSession(p, actor: RecordingActor())
        s.actor = a
        s.resumeAfterInput = 0
        a.onRun = { [weak s] _ in Task { @MainActor in s?.userInput("clicked") } }
        s.submit("Click the tabs")
        await waitUntil { s.goal == nil }
        #expect(s.say == "You took over")
        #expect(!s.pausedForUser)
        await s.end(reason: nil)
    }
}
