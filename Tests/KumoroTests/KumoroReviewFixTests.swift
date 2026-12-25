import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

/// One test for each bug an independent review or a live run found on 22 December 2026.
@Suite struct KumoroReviewFixTests {
    /// Codex adds a check to every finish. Refusing it failed 19 of 19 tasks at the last word.
    @Test func aSpareCheckOnTheFinishIsIgnored() throws {
        let d = try KumoroParser.parse(#"{"say":"Sign-up submitted.","steps":[],"next":"done","expect":"text Thanks, you are signed up."}"#, ids: [], pictureSize: nil)
        #expect(d.next == .done && d.expected == nil && d.steps.isEmpty)
        let acting = try KumoroParser.parse(#"{"steps":[{"op":"click","at":"e1"}],"next":"done","expect":"title Saved"}"#, ids: ["e1"], pictureSize: nil)
        #expect(acting.expected == KumoroCompletion(kind: .title, value: "Saved"))
        let odd = try KumoroParser.parse(#"{"steps":[{"op":"click","at":"e1"}],"next":"done","expect":"it worked"}"#, ids: ["e1"], pictureSize: nil)
        #expect(odd.expected == nil && odd.next == .done)
    }

    @Test func divideByMeansDivide() throws {
        func sum(_ s: String) -> KumoroCalculatorCommand? { KumoroCalculatorCommand.parse("In Calculator, " + s) }
        #expect(sum("divide 100 by 4")?.expected == "25")
        #expect(sum("multiply 100 by 4")?.expected == "400")
        #expect(sum("calculate 100 by 4")?.expected == "400")
        #expect(sum("divide 100 times 4") == nil && sum("multiply 9 plus 2") == nil)
        #expect(sum("calculate 9999999999 times 9999999999") == nil)   // used to crash the app
        let third = try #require(KumoroCalculatorCommand.parse("Open Calculator and calculate 100 divided by 3"))
        #expect(third.represented(in: ["33.333333333333333"]) && !third.represented(in: ["33.34"]))
    }

    /// Clicking "Delete" in a menu asks first; naming it in a dropdown has to as well.
    @Test func namingARiskyOptionPauses() {
        func gate(_ text: String, role: String = "dropdown") -> KumoroGate.Verdict {
            KumoroGate.check(.type(.element("e9"), text: text, replace: false), .init(label: "Bulk actions", role: role, app: "Safari"), permission: .pauseOnRisk)
        }
        if case .pause = gate("Delete") {} else { Issue.record("Delete went through") }
        #expect(gate("Archive") == .allow)
        #expect(gate("delete the old draft", role: "text field") == .allow)   // just words in a field
    }

    /// Only the engines that answer in lines were told; Codex spent an extra call on every dropdown.
    @Test func everyEngineKnowsTheOneStepDropdown() {
        #expect(KumoroLines.instructions.contains("For a [dropdown]"))
        let turn = KumoroTurn(goal: "x", revision: 1, screenText: "", picture: nil, pictureSize: .zero, recent: [], results: [], steer: nil)
        #expect(KumoroPrompt.format(turn).contains("on a [dropdown]: picks that option in one step") || KumoroPrompt.text(turn).contains("on a [dropdown]: picks that option in one step"))
    }

    @Test func lookalikeOptionsAreNotGuessed() {
        let start = String(repeating: "12 Long Street Name, ", count: 4)
        #expect(KumoroChoice.pick(start + "Lyon", from: [start + "Delhi", start + "Lyon"]) == 1)
        #expect(KumoroChoice.pick("Home", from: ["Home", "Home"]) == nil)
    }

    @Test func aBlankDropdownIsUnknownNotWrong() {
        let c = KumoroChoice(option: "Pro", before: "", hidden: false, value: { "" }, isOpen: { false }, close: {})
        #expect(c.failure.contains("may have worked") && !c.failure.contains("not chosen"))
    }

    @Test func aChangedStateWordIsNeverNoise() {
        for (a, b) in [("Notifications on", "Notifications off"), ("Dark mode is on", "Dark mode is off"), ("Password is correct", "Password is incorrect"),
                       ("Account is locked", "Account is unlocked"), ("Now available", "Not available"), ("Zoom 1.5", "Zoom 15"), ("$1.50", "$150"), ("-5", "5")] {
            #expect(!KumoroNoise.same(a, b), "\(a) / \(b)")
        }
        #expect(KumoroNoise.same("Your subscription renews", "Your subscriptlon renews"))
    }

    /// This ran on the main thread and took four seconds.
    @Test func aLongDocumentIsCorrectedQuickly() {
        let words = (0..<3500).map { ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot"][$0 % 6] + "\($0 / 6)" }
        let rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        let source = ScreenControl(role: ScreenControls.exactRole, label: words.joined(separator: " "), rect: rect)
        let right = (0..<40).map { words[($0 * 80)..<($0 * 80 + 12)].joined(separator: " ") }
        let read = right.enumerated().map { i, t in
            ScreenElement(id: i, text: t.replacingOccurrences(of: "alpha1", with: "a1pha1"), rect: CGRect(x: 0.4, y: Double(i) / 50, width: 0.2, height: 0.01))
        }
        let start = ContinuousClock.now
        let merged = ScreenControls.merge(read, [source])
        #expect(ContinuousClock.now - start < .seconds(4))   // an unoptimised build; the app is many times faster
        #expect(merged.map(\.text) == right)
    }

    @Test func aWaitingReplyIsNotAFinish() throws {
        #expect(KumoroLines.compact("continue, done once it loads") && KumoroLines.compact("done."))
        #expect(try KumoroLines.parse("continue, done once it loads", ids: [], final: true).next == .continue)
        #expect(!KumoroLines.compact("continued fractions are fun"))
    }

    @Test func aWildScrollAmountIsClamped() throws {
        for (n, want) in [("inf", 30), ("1e30", 30), ("-4", 1), ("nan", 5)] {
            #expect(try KumoroLines.parse("s - down \(n)\ncontinue", ids: [], final: true).steps == [.scroll(nil, direction: "down", amount: want)], "\(n)")
        }
    }

    @Test func macOSPromptsAreRecognised() {
        #expect(KumoroGate.isSystemPrompt(bundle: "com.apple.UserNotificationCenter", owner: nil))
        #expect(KumoroGate.isSystemPrompt(bundle: nil, owner: "SecurityAgent"))
        #expect(!KumoroGate.isSystemPrompt(bundle: "com.google.Chrome", owner: "Google Chrome"))
    }

    @Test func aFailureNeverSoundsLikeSuccess() {
        var t = KumoroMetrics.Trace(started: 0, calls: 0)
        t.ended = 10
        t.verified = true
        t.ending = "done"
        func cue(_ reply: String?) -> UISound? { KumoroFinishCue.sound(for: t, failed: false, speaking: false, reply: reply) }
        #expect(cue("The message didn't go through, Mail is offline.") == nil)
        #expect(cue("I couldn’t open the file.") == nil)
        #expect(cue("The form is filled in. I did not submit it.") == .done)
    }

    @Test func correctionsNeverDropASignOrSwapANumber() {
        #expect(KumoroNoise.exact("-499", in: "499") == nil)
        #expect(KumoroNoise.exact("$499", in: "499") == nil)
        #expect(KumoroNoise.exact("2 499", in: "499") == nil)
        #expect(KumoroNoise.exact("Total 108", in: "Total 1000 due. Total 1080 paid.") == nil)   // either could be meant
        #expect(KumoroNoise.exact("12:45", in: "Meeting moved to 12:40 on the third floor, bring the signed papers and a pen") == nil)
    }

    @Test func oddModelsNeverCrashOrStall() throws {
        let tiny = try KumoroModelReader.scene(#"{"parts":[{"id":"a","shape":"tube","r":0.0005,"h":1},{"id":"b","shape":"tube","r":1e-9,"hole":5,"h":1}]}"#)
        #expect(KumoroModelRig(tiny).triangles > 0)
        let profile = (0..<40).map { "[\(1 + $0 % 3),\($0)]" }.joined(separator: ",")
        let heavy = (0..<60).map { #"{"id":"p\#($0)","shape":"lathe","sides":64,"smooth":true,"profile":[\#(profile)]}"# }.joined(separator: ",")
        let scene = try KumoroModelReader.scene("{\"parts\":[\(heavy)]}")
        do { #expect(KumoroModelRig(try KumoroModelReader.light(scene)).triangles <= KumoroModelRig.budget * 2) } catch is KumoroModelProblem {}
    }

    @Test func otherEnginesAndHeartsAreLeftAlone() {
        for no in ["how does a database engine work", "explain how the storage engine works", "teach me how the query engine works",
                   "how do electric car engines work", "explain why trust is at the heart of banking", "explain the hearts card game"] {
            #expect(KumoroReadyModel.fitting(no) == nil, "\(no)")
        }
        for yes in ["how does an engine work", "explain how a four-stroke engine works in 3D", "how does a car engine work", "show me the heart in 3D",
                    "how does the human heart work", "how does the heart pump blood"] { #expect(KumoroReadyModel.fitting(yes) != nil, "\(yes)") }
    }

    @Test func brokenStreamLinesAreAnErrorNotAShorterAnswer() {
        var s = KumoroClaudeStream(who: "Anthropic", model: "m", key: "k")
        #expect(throws: KumoroAPIProblem.self) { _ = try s.take(#"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_del"#) }
        #expect(throws: Never.self) { _ = try s.take("data:") }
    }
}

@Suite struct KumoroLongSpeechTests {
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var sizes: [Int] = [], finals: [String] = []
        func decoded(_ n: Int) { lock.withLock { sizes.append(n) } }
        func final(_ t: String) { lock.withLock { finals.append(t) } }
        var all: (sizes: [Int], finals: [String]) { lock.withLock { (sizes, finals) } }
    }

    /// Talking for a minute without a pause used to throw the whole minute away.
    @Test func aMinuteWithoutAPauseIsWrittenDown() {
        let heard = Heard()
        let sink = KumoroParakeetSink(pause: 1, allowQuick: false, decode: { samples, done in
            if let samples { heard.decoded(samples.count) }
            done("all of it")
        }, reply: { text, final, _ in if final { heard.final(text ?? "nil") } })
        let chunk = [Float](repeating: 0.05, count: 16_000)
        for second in 0..<62 { sink.accept(chunk, now: Double(second)) }
        #expect(heard.all.finals == ["all of it"])
        #expect((heard.all.sizes.max() ?? 0) > 900_000 && (heard.all.sizes.max() ?? 0) <= 960_000)
    }
}

@Suite(.serialized) struct KumoroReviewFixSessionTests {
    /// "Actually don't send it", said over the task, had been handed to the model and forgotten by the safety check.
    @MainActor @Test func wordsSaidOverTheTaskKeepTheSafetyCheckFromDeciding() async {
        let p = FakePlanner([#"{"steps":[],"next":"continue"}"#, #"{"steps":[{"op":"click","at":"e3"}],"next":"continue"}"#, #"{"reply":"ok","next":"done"}"#])
        p.delays[0] = 0.3
        let reviewer = FakePlanner(["ALLOW"]), a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.makePlanner = { $0 == .control ? p : $0 == .review ? reviewer : nil }
        s.submit("Send the message")
        await waitUntil { !p.turns.isEmpty }
        s.noteHeardForTests("actually don't send it, leave it as a draft")
        await waitUntil { s.goal == nil || s.approval != nil }
        #expect(s.approval != nil && a.ran.isEmpty && reviewer.turns.isEmpty)
        await s.end(reason: nil)
    }

    /// Two replies in a row without a closing word used to end the task.
    @MainActor @Test func repliesWithoutAClosingWordCarryOn() async {
        let p = FakePlanner(["c e1", "c e2", "done All set"])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.muscleMemory = false
        s.submit("press both buttons")
        await waitUntil { s.goal == nil }
        #expect(a.ran.count == 2 && s.reply == "All set", "\(a.ran) \(s.lastError ?? "")")
        await s.end(reason: nil)
    }
}
