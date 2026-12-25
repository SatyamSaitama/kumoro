import Foundation
import Testing
@testable import Kumoro

struct KumoroLineCodesTests {
    @Test func webAddressScrollAndDragHaveShortCodes() throws {
        let d = try KumoroLines.parse("g poki.com\ns e1 down 3\ns - up\nd e1 e2\ncontinue", ids: ["e1", "e2"], final: true)
        #expect(d.steps.count == 4)
        guard case .openURL(let u) = d.steps[0] else { Issue.record("open_url"); return }
        #expect(u == "https://poki.com")
        guard case .scroll(let at, let dir, let n) = d.steps[1] else { Issue.record("scroll"); return }
        #expect(at != nil && dir == "down" && n == 3)
        guard case .scroll(let at2, "up", _) = d.steps[2] else { Issue.record("scroll at pointer"); return }
        #expect(at2 == nil)
        guard case .drag = d.steps[3] else { Issue.record("drag"); return }
    }

    @Test func letterKeysStillGoThroughK() throws {
        // Single letters were never bare keys; "k s" presses S, so the new codes can't swallow a game key.
        let d = try KumoroLines.parse("k s\nk d\nk g\ncontinue", ids: [], final: true)
        #expect(d.steps.count == 3)
        for (step, key) in zip(d.steps, ["s", "d", "g"]) {
            guard case .key(let k) = step else { Issue.record("\(key) is a key"); continue }
            #expect(k == key)
        }
    }

    @Test func pressAndHoldIsAGeneralGesture() throws {
        let d = try KumoroLines.parse("h e1 0.6\nh e2\nh 545,340 9\nh w 1.5\ncontinue", ids: ["e1", "e2"], final: true,
                                       pictureSize: CGSize(width: 1000, height: 600))
        #expect(d.steps.count == 4)
        guard case .hold("w", _) = d.steps[3] else { Issue.record("keys still hold"); return }
        guard case .press(_, let a) = d.steps[0], case .press(_, let b) = d.steps[1], case .press(_, let c) = d.steps[2] else {
            Issue.record("press"); return
        }
        #expect(a == 0.6 && b == 0.5 && c == 3, "default 0.5 s, clamped to 3 s")
        #expect(d.steps[0].changesComputer, "watch-only mode blocks it")
        #expect(throws: (any Error).self) { try KumoroLines.parse("h e1 long\ncontinue", ids: ["e1"], final: true) }
    }

    @Test func holdingIsGatedLikeAClick() {
        let p = KumoroStep.press(.element("e1"), seconds: 0.5)
        #expect(KumoroGate.check(p, .init(label: "Play", app: "Chrome"), permission: .pauseOnRisk) == .allow)
        if case .pause = KumoroGate.check(p, .init(label: "Delete account", app: "Chrome"), permission: .pauseOnRisk) {} else {
            Issue.record("a consequential label pauses like a click")
        }
        if case .block = KumoroGate.check(p, .init(label: "Play", app: "Chrome"), permission: .observeOnly) {} else {
            Issue.record("watch-only blocks it")
        }
    }

    @Test func newCodesCountAsCompactReplies() {
        for line in ["g poki.com", "s e1 down", "d e1 e2", "h 10,10 0.5"] { #expect(KumoroLines.compact(line), "\(line)") }
    }

    @Test func clicksFollowAControlThatShifted() {
        let was = CGRect(x: 100, y: 200, width: 120, height: 40)
        let f = KumoroExecutor.followShift
        #expect(f(CGPoint(x: 160, y: 220), was, was.offsetBy(dx: 0, dy: 90)) == CGPoint(x: 160, y: 310), "banner pushed it down")
        #expect(f(CGPoint(x: 160, y: 220), was, was.offsetBy(dx: 1, dy: 1)) == CGPoint(x: 160, y: 220), "jitter ignored")
        #expect(f(CGPoint(x: 160, y: 220), was, .zero) == CGPoint(x: 160, y: 220), "gone: keep the point")
        #expect(f(CGPoint(x: 160, y: 220), was, CGRect(x: 100, y: 290, width: 300, height: 40)) == CGPoint(x: 160, y: 220), "a different control")
        #expect(f(CGPoint(x: 160, y: 220), was, was.offsetBy(dx: 0, dy: 900)) == CGPoint(x: 160, y: 220), "jumped off-screen")
    }

    @Test func openEndedGoalsNeverAskToKeepGoing() {
        // Live Stickman Hook run: "clear as many levels as you can" ended with "Should I keep trying?".
        #expect(KumoroLines.instructions.contains("whether to keep going on the goal"))
        #expect(KumoroPrompt.system.contains("Never ask whether to keep going on the goal you were given"))
        // The same run then quit with "done" after 20 s: the per-turn reminder repeats it.
        #expect(KumoroLines.sameFormat.contains("while you can still act, keep acting instead of asking"))
        // hf-video then kept going past a visible "Complete" and asked: finishing on visible success comes first.
        #expect(KumoroLines.sameFormat.contains("Reply done as soon as the screen shows the goal met"))
    }

    @Test func movingScenesGetBurstsOfTimedPresses() throws {
        // Live Stickman Hook: one 0.3–0.8 s hold per ~2 s look let the stickman fall between turns.
        #expect(KumoroLines.instructions.contains("send a burst of 3–6 timed h lines in one reply"))
        let d = try KumoroLines.parse("h 640,300 0.5\nh 700,300 0.4\nh 760,300 0.5\ncontinue", ids: [], final: true, pictureSize: CGSize(width: 1280, height: 720))
        #expect(d.steps.count == 3)
        #expect(d.next == .continue)
    }

    @Test func overLongRepliesRunTheFirstTwelveAndLookAgain() throws {
        // Two replies over the 12-line limit ended the task as "Bad reply".
        let lines = (1...(KumoroParser.maxSteps + 3)).map { "t - row \($0)" } + ["done title Sales"]
        let d = try KumoroLines.parse(lines.joined(separator: "\n"), ids: [], final: true)
        #expect(d.steps.count == KumoroParser.maxSteps)
        #expect(d.truncated)
        #expect(d.next == .continue, "a done after skipped steps is not believed")
        #expect(d.reply == nil && d.expected == nil)
        let short = try KumoroLines.parse("t - one\ncontinue", ids: [], final: true)
        #expect(!short.truncated)
    }

    @Test func badShortCodesAreRejected() {
        #expect(throws: (any Error).self) { try KumoroLines.parse("g javascript:alert(1)\ncontinue", ids: [], final: true) }
        #expect(throws: (any Error).self) { try KumoroLines.parse("s e1 sideways\ncontinue", ids: ["e1"], final: true) }
        #expect(throws: (any Error).self) { try KumoroLines.parse("d e1\ncontinue", ids: ["e1"], final: true) }
    }
}
