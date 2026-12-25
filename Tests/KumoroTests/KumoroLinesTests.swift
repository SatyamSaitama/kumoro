import Foundation
import Testing
@testable import Kumoro

@Suite(.serialized) struct KumoroLinesTests {
    @Test func completeLinesOnly() throws {
        let text = "c e1\r\nt e2 Ada  512\nk cmd+w"
        let steps = try KumoroLines.parse(text, ids: ["e1", "e2"], final: false).steps
        #expect(steps == [.click(.element("e1"), button: "left", count: 1), .type(.element("e2"), text: "Ada  512", replace: false)])
        let final = try KumoroLines.parse(text + "\ncontinue", ids: ["e1", "e2"], final: true)
        #expect(final.steps == steps + [.key("cmd+w")])
        for bad in ["c e9\ndone", "k cmd+w", "w\ndone\nw", "t - \ncontinue"] {
            #expect(throws: KumoroParseError.self) { try KumoroLines.parse(bad, ids: [], final: true) }
        }
        // Long replies run whole (13 lines used to be rejected); only past the backstop are they cut and looked at again.
        let thirteen = try KumoroLines.parse(String(repeating: "w\n", count: 13) + "continue", ids: [], final: true)
        #expect(thirteen.steps.count == 13 && !thirteen.truncated)
        let long = try KumoroLines.parse(String(repeating: "w\n", count: KumoroParser.maxSteps + 1) + "continue", ids: [], final: true)
        #expect(long.steps.count == KumoroParser.maxSteps && long.truncated && long.next == .continue)
    }

    @Test func bareShortcutIsAKeyPress() throws {
        let d = try KumoroLines.parse("c e1\ncmd+v\nShift+Left\nreturn\ncontinue", ids: ["e1"], final: true)
        #expect(d.steps == [.click(.element("e1"), button: "left", count: 1), .key("cmd+v"), .key("shift+left"), .key("return")])
        #expect(throws: KumoroParseError.self) { try KumoroLines.parse("paste it\ncontinue", ids: [], final: true) }
    }

    @MainActor @Test func runsBeforeFinalAndNeverRepeats() async {
        let p = FakePlanner(["c e1\nk cmd+l\ncontinue"])
        p.snapshots = [0: ["c e1\n", "c e1\nk cmd"]]
        p.delays = [0: 2]   // room for a busy machine: the step must still run before the reply ends
        let actor = RecordingActor()
        let s = await makeSession(p, actor: actor)
        s.submit("choose the blue item")
        await waitUntil { !actor.ran.isEmpty }
        #expect(p.replies.count == 1)
        #expect(actor.ran.count == 1)
        await waitUntil { s.phase == .ready }
        #expect(actor.ran == [.click(.element("e1"), button: "left", count: 1), .key("cmd+l")])
        #expect(s.lastTrace?.streamed == 1)
        await s.end(reason: nil)
    }

    @MainActor @Test func declineStopsQueuedLines() async {
        let p = FakePlanner(["c e3\nc e1\ncontinue"])
        p.snapshots = [0: ["c e3\nc e1\n"]]
        p.delays = [0: 0.3]
        let actor = RecordingActor()
        let s = await makeSession(p, actor: actor)
        s.submit("choose the blue item")
        await waitUntil { s.approval != nil }
        #expect(s.approval != nil)
        s.decline()
        await waitUntil { s.phase == .ready }
        #expect(actor.ran.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func changedFinalStopsWithoutRetry() async {
        let p = FakePlanner(["c e2\ncontinue"])
        p.snapshots = [0: ["c e1\n"]]
        p.delays = [0: 0.3]
        let actor = RecordingActor()
        let s = await makeSession(p, actor: actor)
        s.submit("choose the blue item")
        await waitUntil { s.phase == .ready && s.lastTrace != nil }
        #expect(actor.ran == [.click(.element("e1"), button: "left", count: 1)])
        #expect(s.lastTrace?.outcome == "Interrupted reply")
        await s.end(reason: nil)
    }

    @MainActor @Test func blockedFinalLineCannotClaimSuccess() async {
        let p = FakePlanner(["c e1\ndone Selected Blue", "ask Please select Blue yourself."])
        let actor = RecordingActor()
        let s = await makeSession(p, actor: actor)
        s.permission = .observeOnly
        s.submit("choose the blue item")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty)
        #expect(p.turns.last?.results.first?.hasPrefix("BLOCKED") == true)
        #expect(s.reply == "Please select Blue yourself.")
        #expect(s.lastTrace?.verified == false)
        s.permission = .pauseOnRisk
        await s.end(reason: nil)
    }

    @Test func waitsRequireAFreshAndQuietChange() {
        #expect(!KumoroResponse.settled(since: 1, change: nil, now: 2))
        #expect(!KumoroResponse.settled(since: 1, change: 0.99, now: 2))
        #expect(!KumoroResponse.settled(since: 1, change: 1.96, now: 2))
        #expect(KumoroResponse.settled(since: 1, change: 1.90, now: 2))
    }

    @Test func voiceVocabulary() {
        for command in everydayCommands where command != "open notes" {
            let finder = ["open downloads", "move file here"].contains(command)
            let bundle = finder ? "com.apple.finder" : "com.apple.Safari"
            #expect(KumoroShortcuts.match(command, app: finder ? "Finder" : "Safari", id: bundle) != nil)
        }
    }
}
