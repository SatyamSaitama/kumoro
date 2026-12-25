import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroHoldParseTests {
    @Test func onlySteeringKeysCanBeHeld() {
        #expect(KumoroHoldKeys.parse("w+d") == ["w", "d"])
        #expect(KumoroHoldKeys.parse("W") == ["w"])
        #expect(KumoroHoldKeys.parse("arrowup + left") == ["up", "left"])
        #expect(KumoroHoldKeys.parse("space") == ["space"])
        for bad in ["", "cmd", "shift+w", "return", "enter", "escape", "tab", "delete", "w+w", "a+b+c+d+e", "f13", "w+"] {
            #expect(KumoroHoldKeys.parse(bad) == nil, "\(bad)")
        }
    }

    @Test func linesHoldAndRelease() throws {
        let d = try KumoroLines.parse("h w+d 0.5\nh w\nu w\nu\ncontinue", ids: [], final: true)
        #expect(d.steps == [.hold("w+d", seconds: 0.5), .hold("w", seconds: nil), .release("w"), .release("all")])
        #expect(try KumoroLines.parse("h w 99\ncontinue", ids: [], final: true).steps == [.hold("w", seconds: 10)])
        // Watching while a key stays held: look again without acting.
        let watch = try KumoroLines.parse("continue", ids: [], final: true, watching: true)
        #expect(watch.steps.isEmpty && watch.next == .continue)
        // With nothing held it means "look again" (the session sends a screenshot and caps the repeats).
        #expect(try KumoroLines.parse("continue", ids: [], final: true).steps.isEmpty)
        for bad in ["h cmd 1\ncontinue", "h w 0\ncontinue", "h w x\ncontinue", "h\ncontinue", "u shift\ncontinue", "h w 1 2\ncontinue"] {
            #expect(throws: KumoroParseError.self, "\(bad)") { try KumoroLines.parse(bad, ids: [], final: true) }
        }
    }

    @Test func jsonHoldAndRelease() throws {
        #expect(try KumoroParser.step(["op": "hold", "keys": "W+Left", "seconds": 2], ids: [], pictureSize: nil) == .hold("w+left", seconds: 2))
        #expect(try KumoroParser.step(["op": "hold", "keys": "space"], ids: [], pictureSize: nil) == .hold("space", seconds: nil))
        #expect(try KumoroParser.step(["op": "release"], ids: [], pictureSize: nil) == .release("all"))
        #expect(throws: KumoroParseError.self) { try KumoroParser.step(["op": "hold", "keys": "cmd+q"], ids: [], pictureSize: nil) }
        #expect(throws: KumoroParseError.self) { try KumoroParser.step(["op": "hold", "keys": "w", "seconds": 0], ids: [], pictureSize: nil) }
    }

    @Test func gateTreatsHoldsLikeKeys() {
        #expect(KumoroGate.check(.hold("w", seconds: nil), .init(app: "Chrome"), permission: .pauseOnRisk) == .allow)
        #expect(KumoroGate.check(.release("all"), .init(role: "secure text field"), permission: .pauseOnRisk) == .allow)
        guard case .block = KumoroGate.check(.hold("a", seconds: 1), .init(role: "secure text field"), permission: .pauseOnRisk) else {
            Issue.record("a password field must block holds"); return
        }
        guard case .pause = KumoroGate.check(.hold("a", seconds: 1), .init(app: "Terminal"), permission: .pauseOnRisk) else {
            Issue.record("holding keys in Terminal types into it"); return
        }
    }

    @Test func lineTurnsNeverListHoldsAsJSON() {
        let goal = "drive the car to the finish"
        var t = KumoroTurn(goal: goal, revision: 0, screenText: "App: Chrome.", picture: nil, pictureSize: nil,
                            recent: [], results: [], steer: nil)
        t.notes = [KumoroLines.instructions + "\n" + KumoroLines.holdGuidance]
        #expect(!KumoroPrompt.format(t).contains("\"op\":\"hold\""))
        t.notes = []
        #expect(KumoroPrompt.format(t).contains("\"op\":\"hold\""))
    }

}

@MainActor @Suite(.serialized) struct KumoroHeldKeysTests {
    final class Fake {
        var events: [(CGKeyCode, Bool)] = []
        var now: TimeInterval = 100
        var problem: String?
    }

    func make() -> (KumoroHeldKeys, Fake) {
        let f = Fake()
        let k = KumoroHeldKeys()
        k.post = { f.events.append(($0, $1)) }
        k.clock = { f.now }
        k.focusProblem = { _ in f.problem }
        return (k, f)
    }

    let game = KumoroInputLock(pid: 42, app: "Chrome", window: 7)
    var w: CGKeyCode { ScreenDriver.keyCode("w")! }
    var d: CGKeyCode { ScreenDriver.keyCode("d")! }

    @Test func pressesOnceAndReleasesEachKey() {
        let (k, f) = make()
        k.down(["w", "d"], lock: game)
        k.down(["w"], lock: game)   // renewing never sends a second key down
        #expect(f.events.map(\.0) == [w, d] && f.events.allSatisfy(\.1))
        k.up(["d"])
        #expect(f.events.last! == (d, false))
        #expect(k.holding)
        k.releaseAll()
        #expect(f.events.last! == (w, false))
        #expect(!k.holding)
        #expect(f.events.filter { !$0.1 }.count == 2)
    }

    @Test func letsGoWhenFocusLeavesTheWindow() {
        let (k, f) = make()
        k.down(["w"], lock: game)
        k.check()
        #expect(k.holding)
        f.problem = "TextEdit is in front now."
        k.check()
        #expect(!k.holding)
        #expect(f.events.last! == (w, false))
        #expect(k.takeNotice()?.contains("TextEdit is in front now.") == true)
        #expect(k.takeNotice() == nil)
    }

    @Test func openHoldsExpireUnlessRenewed() {
        let (k, f) = make()
        k.down(["w", "d"], lock: game)
        f.now += 20
        k.down(["w"], lock: game)    // the model holds w again; d isn't renewed
        f.now += KumoroHoldKeys.openLimit - 10
        k.check()
        #expect(k.held.keys.sorted() == ["w"])
        #expect(k.takeNotice()?.contains("Released d") == true)
        f.now += 15
        k.check()
        #expect(!k.holding)
    }

    @Test func aDifferentWindowReleasesFirst() {
        let (k, f) = make()
        k.down(["w"], lock: game)
        var other = game
        other.window = 8
        k.down(["d"], lock: other)
        #expect(f.events.map { "\($0.0)\($0.1)" } == ["\(w)true", "\(w)false", "\(d)true"])
        #expect(k.held.keys.sorted() == ["d"])
    }
}

@MainActor @Suite(.serialized) struct KumoroHoldSessionTests {
    @Test func keysAreReleasedWhenTheTaskEnds() async {
        let p = FakePlanner(["h w\nh d 0.4\ncontinue"])
        let actor = RecordingActor()
        let s = await makeSession(p, actor: actor)
        s.submit("drive the car forward")
        await waitUntil { s.phase == .ready && s.lastTrace != nil }
        #expect(actor.ran == [.hold("w", seconds: nil), .hold("d", seconds: 0.4)])
        #expect(actor.released >= 1)
        await s.end(reason: nil)
    }
}

@MainActor @Suite struct KumoroReplyRecoveryTests {
    @Test func narrationBeforeActionsIsSkippedNeverRun() throws {
        let raw = "The car is 95 px right of centre, so I'll steer left.\nh a 0.4\ncontinue"
        let lines = try #require(KumoroLines.withoutPreamble(raw))
        #expect(try KumoroLines.parse(lines, ids: [], final: true, watching: true).steps == [.hold("a", seconds: 0.4)])
        // Pure narration, or actions buried after a long essay, still count as a bad reply.
        #expect(KumoroLines.withoutPreamble("The race is underway. I'll steer right briefly.") == nil)
        #expect(KumoroLines.withoutPreamble("one\ntwo\nthree\nfour\nh a 0.4\ncontinue") == nil)
        #expect(KumoroLines.withoutPreamble("h a 0.4\ncontinue") == nil)   // already plain lines
    }

    @Test func linesClickPointsOnlyWithAScreenshot() throws {
        let size = CGSize(width: 1280, height: 720)
        let d = try KumoroLines.parse("c 545,340\ncontinue", ids: [], final: true, pictureSize: size)
        #expect(d.steps == [.click(.point(CGPoint(x: 545, y: 340)), button: "left", count: 1)])
        #expect(throws: KumoroParseError.self) { try KumoroLines.parse("c 545,340\ncontinue", ids: [], final: true) }
        #expect(throws: KumoroParseError.self) { try KumoroLines.parse("c 2000,340\ncontinue", ids: [], final: true, pictureSize: size) }
    }

    @Test func gamesAndDrivingAlwaysGetAScreenshot() {
        // A browser window: plenty of real controls (tabs, toolbar) around a canvas that lists nothing.
        let handle = AXHandle(element: AXUIElementCreateApplication(getpid()), pid: getpid(), role: "AXButton", frame: .zero, web: false)
        let browser = (0..<20).map { ScreenElement(id: $0, text: "tab \($0)", rect: .zero, handle: handle) }
        #expect(!KumoroCapture.needsPicture("save the note in TextEdit", browser))
        for asked in ["what is this?", "What’s on my screen", "what am I watching", "can you see the map"] { #expect(KumoroCapture.needsPicture(asked, browser), "\(asked)") }
        for goal in ["play red ball 4", "drive the car", "jump over the gap", "finish this level"] {
            #expect(KumoroCapture.needsPicture(goal, browser), "\(goal)")
        }
    }
}

@MainActor @Suite struct KumoroTypingGameTests {
    @Test func typingTestsMayMoveFocusWithinTheWindow() {
        var lock = KumoroInputLock(pid: 7, app: "Chrome", window: 3, focus: 11, focusRole: "AXTextField", focusLabel: "")
        var now = KumoroInputState(pid: 7, app: "Chrome", window: 3, focus: 22, focusRole: "AXWebArea", focusLabel: "Monkeytype", blocked: false)
        #expect(KumoroInputGuard.problem(lock, now) != nil)   // an ordinary form: stop
        lock.pageFocusOK = true
        #expect(KumoroInputGuard.problem(lock, now) == nil)   // a typing test: keep typing
        now.window = 4
        #expect(KumoroInputGuard.problem(lock, now) != nil)   // never into another window
        now.window = 3; now.focusRole = "AXSecureTextField"
        #expect(KumoroInputGuard.problem(lock, now) != nil)   // never into a password field
    }


}

@Suite struct KumoroTypingPassageTests {
    typealias L = (text: String, box: CGRect)
    static func line(_ t: String, y: Double, h: Double = 0.06) -> L { (t, CGRect(x: 0.1, y: y, width: 0.8, height: h)) }

    @Test func findsThePassageAndIgnoresMenus() {
        let lines = [Self.line("punctuation numbers time words quote", y: 0.05, h: 0.02),
                     Self.line("world same day over a", y: 0.4), Self.line("as early into then the", y: 0.48),
                     Self.line("tab enter restart test", y: 0.9, h: 0.02)]
        #expect(KumoroTypingPassage.passage(lines)?.words == ["world", "same", "day", "over", "a", "as", "early", "into", "then", "the"])
    }

    @Test func keepsItsPlaceByWords() {
        #expect(KumoroTypingPassage.after([], in: ["a", "b"]) == ["a", "b"])
        #expect(KumoroTypingPassage.after(["over", "a", "as"], in: ["a", "as", "early", "into"]) == ["early", "into"])
        #expect(KumoroTypingPassage.after(["develop", "your"], in: ["devel0p", "your", "ask"]) == ["ask"])   // one slip
        #expect(KumoroTypingPassage.after(["x", "y"], in: ["a", "b"]) == nil)
    }

    @Test func typesOnlyWhatTwoReadingsAgreeOn() {
        let p = KumoroTypingPassage()
        let lines = [Self.line("one two three", y: 0.4)]
        p.read(lines, now: 0)
        #expect(p.tick(now: 0.1).isEmpty)          // seen once: nothing yet
        // The next reading is of the area around the passage: same line, in that area's coordinates.
        let a = p.area!, b = lines[0].box
        p.read([(lines[0].text, CGRect(x: (b.minX - a.minX) / a.width, y: (b.minY - a.minY) / a.height,
                                       width: b.width / a.width, height: b.height / a.height))], now: 0.2)
        var typed = ""
        var t = 0.3
        while t < 2 { for case .press(let k, _) in p.tick(now: t) { typed.append(k) }; t += 0.01 }
        #expect(typed == "one two three ")
        #expect(p.typed == ["one", "two", "three"])
    }

    @Test func focusPromptGetsAnArrowKey() {
        let p = KumoroTypingPassage()
        p.read([Self.line("Click here or press any key to focus", y: 0.5)], now: 0)
        #expect(p.tick(now: 0.1) == [.press("→", hold: p.keyHold)])
    }
}

@Suite struct KumoroLiveLoopTests {
    @Test func keepsPlaceInAnySequence() {
        #expect(KumoroLive.after([1, 2, 3], in: [2, 3, 4, 5], same: ==) == [4, 5])
        #expect(KumoroLive.after([7, 8], in: [1, 2], same: ==) == nil)
        #expect(KumoroLive.after([Int](), in: [1], same: ==) == [1])
    }

    @Test func actsOnlyOnWhatTwoReadingsAgree() {
        var a = KumoroAgreement<String>()
        #expect(a.confirm(["a", "b", "c"], same: ==).isEmpty)
        #expect(a.confirm(["a", "b", "x"], same: ==) == ["a", "b"])
        #expect(a.confirm(["x", "y"], same: ==) == ["x"])
    }

    @Test func keyQueueWaitsForARepeatedKeysRelease() {
        var q = KumoroKeyQueue()
        q.add("ll")
        #expect(q.next(now: 0) == .press("l", hold: q.hold))
        #expect(q.next(now: 0.02) == nil)
        #expect(q.next(now: 0.03) == .press("l", hold: q.hold))
    }


}

@Suite struct KumoroPassageEndTests {
    @Test func aLastWordAloneOnItsLineStillCounts() {
        let lines: [(text: String, box: CGRect)] = [("few become school other day", CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.06)),
                                                    ("more", CGRect(x: 0.1, y: 0.48, width: 0.1, height: 0.06))]
        #expect(KumoroTypingPassage.passage(lines)?.words.last == "day")            // size not known yet
        #expect(KumoroTypingPassage.passage(lines, lineHeight: 0.06)?.words.last == "more")
        #expect(KumoroTypingPassage.passage([("menu", CGRect(x: 0, y: 0, width: 0.1, height: 0.02))], lineHeight: 0.06) == nil)
    }
}
