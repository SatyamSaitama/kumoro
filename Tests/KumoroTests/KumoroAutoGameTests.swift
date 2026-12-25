import AppKit
import Testing
@testable import Kumoro

@Suite struct KumoroAutoGameTests {
    /// One loop: a request's words never start a reflex; the model picks one from what it sees.
    @MainActor @Test func gameWordsGoThroughTheModel() async {
        let p = FakePlanner([#"{"steps":[{"op":"play","game":"cues"}],"next":"done"}"#])
        let s = await makeSession(p, actor: RecordingActor())
        var calls: [String] = []
        s.realtimePlayer = { calls.append($0); return "Round finished." }
        s.submit("play this game")
        await waitUntil { s.goal == nil }
        #expect(calls == ["cues"])
        #expect(p.turns.count == 1 && !p.turns[0].notes.contains(KumoroGamePlan.guidance))
        #expect(p.turns[0].notes.contains(KumoroSession.reflexNote))
        await s.end(reason: nil)
    }

    @MainActor @Test func noReflexWhileObservingOrRetryAfterFocusLoss() async {
        let step = #"{"steps":[{"op":"play","game":"cues"}],"next":"done"}"#
        let p = FakePlanner([step])
        let s = await makeSession(p, actor: RecordingActor())
        var calls: [String] = []
        s.realtimePlayer = { calls.append($0); return "FAILED: " + KumoroGameFocus.refocus }
        s.submit("play Nebula 27")
        await waitUntil { s.goal == nil }
        #expect(calls == ["cues"])
        #expect(s.lastError == KumoroGameFocus.refocus)
        p.replies = [step, #"{"next":"done"}"#]
        s.permission = .observeOnly
        s.submit("play the game")
        await waitUntil { s.goal == nil }
        #expect(calls == ["cues"])
        s.permission = .pauseOnRisk
        await s.end(reason: nil)
    }

    @MainActor @Test func unmatchedCalibrationGetsOneFreshLook() async {
        let p = FakePlanner([#"{"steps":[{"op":"play","game":"cues"}],"next":"done"}"#,
                             #"{"steps":[{"op":"play","game":"typing-runner"}],"next":"done"}"#])
        let s = await makeSession(p, actor: RecordingActor())
        var calls: [String] = []
        s.realtimePlayer = { calls.append($0); return $0 == "typing-runner" ? "Round finished." : nil }
        s.submit("play this game")
        await waitUntil { s.goal == nil }
        #expect(calls == ["cues", "typing-runner"])
        #expect(p.turns.count == 2 && p.turns[1].results.first?.contains("No keys sent") == true)
        await s.end(reason: nil)
    }

    @Test func focusDenialNeverCountsAPlannedJumpAsSent() async {
        for denied in [true, false] {
            let scheduler = KumoroKeyScheduler()
            scheduler.post = { _, _ in }
            let engine = KumoroRealtimeEngine(skill: KumoroTypingRunner(), keys: scheduler)
            engine.inputBlock = { denied ? KumoroGameFocus.refocus : nil }
            await Task.detached {
                engine.dispatch([.press("a", hold: 0.12), .press("s", hold: 0.12)])
            }.value
            #expect(engine.inputCount == (denied ? 0 : 2))
            #expect((engine.skill as? KumoroTypingRunner)?.jumps == engine.inputCount)
            #expect((engine.outcome == .failure) == denied)
            engine.stop()
        }
    }

    @Test func focusTracksWebContentAndDynamicTitles() {
        let f = KumoroGameFocus(title: "Score 4", document: "game", webFrame: "canvas")
        #expect(f.matches(.init(title: "Score 5", document: "game", webFrame: "canvas")))
        #expect(!f.matches(.init(title: "Score 4", document: "game", webFrame: "ad")))
        #expect(!f.matches(.init(title: "Score 4", document: "other", webFrame: "canvas")))
        let unknown = KumoroGameFocus(title: "Game", document: "", webFrame: "")
        #expect(!unknown.matches(.init(title: "Other", document: "", webFrame: "")))
    }

    @Test func validatesPlayfieldAndKeys() throws {
        let size = CGSize(width: 800, height: 400)
        let fields: [String: Any] = ["area": [80,40,400,200], "player": [0.4,0.8], "controls": "ad"]
        let plan = try KumoroGamePlan.parse(fields, kind: .follow, pictureSize: size)
        #expect(plan.area == CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        #expect(plan.player == CGPoint(x: 0.4, y: 0.8))
        for (field, invalid) in ["area": [80,40,800,400] as Any, "player": [0.1,1.5], "controls": "cmd+q"] {
            var bad = fields
            bad[field] = invalid
            #expect(throws: (any Error).self) { try KumoroGamePlan.parse(bad, kind: .follow, pictureSize: size) }
        }
        #expect(throws: (any Error).self) { try KumoroGamePlan.parse(fields, kind: .follow, pictureSize: nil) }
        #expect(throws: (any Error).self) { try KumoroGamePlan.parse([:], kind: .words, pictureSize: size) }
    }

    @Test func typedPromptsArePacedAndDoNotRepeat() {
        let g = KumoroGameText(.cues)
        g.read([("Type: CAT", .zero)], now: 0)
        #expect(g.tick(now: 0) == [.press("c", hold: 0.022)])
        #expect(g.tick(now: 0.01).isEmpty)
        #expect(g.tick(now: 0.05) == [.press("a", hold: 0.022)])
        #expect(g.tick(now: 0.1) == [.press("t", hold: 0.022)])
        g.read([("Type: CAT", .zero)], now: 0.15)
        #expect(g.tick(now: 0.15).isEmpty)
        g.read([("Press Right", .zero)], now: 0.2)
        #expect(g.tick(now: 0.2) == [.press("→", hold: 0.022)])
        g.read([("Game Over", .zero)], now: 0.25)
        #expect(g.tick(now: 0.25) == [.finish("Round paused or finished.")])
        #expect(KumoroGameText.cue("Press cmd+q") == nil)
        #expect(KumoroGameText.word("submit") == nil)
    }

    @Test func fallingWordsIgnoreStationaryLabelsAndDoNotCycle() {
        let g = KumoroGameText(.falling)
        for i in 0..<5 {
            let t = Double(i) * 0.05
            g.read([("z", CGRect(x: 0, y: 0.88, width: 0.05, height: 0.04)),
                    ("a", CGRect(x: 0, y: 0.2+t, width: 0.05, height: 0.04)),
                    ("b", CGRect(x: 0, y: 0.5+t, width: 0.05, height: 0.04))], now: t)
            let expected: [KumoroRealtimeAction] = i == 1 ? [.press("b", hold: 0.022)] : i == 2 ? [.press("a", hold: 0.022)] : []
            #expect(g.tick(now: t) == expected)
        }
    }

    @Test func heldControlsCanOverlapButAreBounded() throws {
        let moves = try KumoroGameManeuver.Move.parse([["up", 0, 2], ["right", 0.5, 0.25]] as [[Any]])
        let skill = KumoroGameManeuver(moves)
        #expect(skill.tick(now: 0).isEmpty)
        let start = [UInt32(0)].withUnsafeBytes {
            skill.process(KumoroFrame(width: 1, height: 1, bytesPerRow: 4, base: $0.baseAddress!, bgra: true), now: 1)
        }
        #expect(start == [.press("↑", hold: 2)])
        #expect(skill.tick(now: 1.5) == [.press("→", hold: 0.25)])
        #expect(skill.tick(now: 1.9).isEmpty)
        #expect(skill.tick(now: 3) == [.finish("Check the result on screen.")])
        let invalid: [[[Any]]] = [[["cmd+q",0,2]], [["up",0,7]], [["space",false,0.2]]]
        for rows in invalid {
            #expect(throws: (any Error).self) { try KumoroGameManeuver.Move.parse(rows) }
        }
    }

    @MainActor @Test func maneuverAlwaysRequestsANewFrame() async {
        let p = FakePlanner([#"{"steps":[{"op":"play","game":"maneuver","moves":[["up",0,2],["right",0.5,0.25]]}],"next":"continue"}"#,
                             #"{"next":"done","reply":"Finished."}"#])
        let s = await makeSession(p, actor: RecordingActor())
        var calls: [String] = []
        s.realtimePlayer = { calls.append($0); return "Maneuver completed" }
        s.submit("play the bike game")
        await waitUntil { s.goal == nil }
        #expect(calls == ["maneuver"])
        #expect(p.turns.count == 2 && p.turns.last?.results == ["Maneuver completed"])
        await s.end(reason: nil)
    }

    @Test func motionRequiresApproachingTargets() {
        func box(_ x: Double, _ y: Double) -> CGRect { CGRect(x: x-0.025, y: y-0.025, width: 0.05, height: 0.05) }
        let avatar = box(0.5,0.85)
        func run(_ kind: KumoroGamePlan.Kind, _ a: CGRect, _ b: CGRect) -> Character? {
            let g = KumoroGameMotion(kind: kind, player: .init(x: 0.5, y: 0.85), controls: kind == .jump ? "space" : "arrows")
            #expect(g.update(objects: [avatar,a], now: 0).isEmpty)
            switch g.update(objects: [avatar,b], now: 0.04).first {
            case .press(let key, _), .steer(let key?): return key
            default: return nil
            }
        }
        #expect(run(.follow, box(0.75,0.25), box(0.75,0.29)) == "→")
        #expect(run(.dodge, box(0.52,0.66), box(0.52,0.70)) == "←")
        #expect(run(.jump, box(0.7,0.85), box(0.66,0.85)) == " ")
        #expect(run(.jump, box(0.66,0.85), box(0.66,0.85)) == nil)
    }

    @Test func arbitraryVisualBindingsRequireNewSignalAndSafeKey() throws {
        let json = #"{"steps":[{"op":"play","game":"signals","area":[10,20,320,240],"signals":[{"zone":[0.1,0.1,0.4,0.4],"color":"red","key":"f"}]}],"next":"done"}"#
        let size = CGSize(width: 800, height: 600)
        let parsed = try KumoroParser.parse(json, ids: [], pictureSize: size)
        guard case .play(_, let plan) = parsed.steps.first else { Issue.record("Missing controller"); return }
        let g = KumoroGameSignals(plan.signals)
        func frame(_ red: Bool, _ time: Double) -> [KumoroRealtimeAction] {
            let pixels = Array(repeating: UInt32(red ? 0xffff0000 : 0xff000000), count: 400)
            return pixels.withUnsafeBytes {
                g.process(KumoroFrame(width: 20, height: 20, bytesPerRow: 80, base: $0.baseAddress!, bgra: true), now: time)
            }
        }
        #expect(frame(true, 0).isEmpty)
        #expect(frame(false, 0.1).isEmpty)
        #expect(frame(true, 0.2) == [.press("f", hold: 0.06)])
        #expect(frame(true, 0.5).isEmpty)
        #expect(frame(false, 0.6).isEmpty)
        #expect(frame(true, 0.7) == [.press("f", hold: 0.06)])
        for bad in [json.replacingOccurrences(of: #""f""#, with: #""cmd+q""#), json.replacingOccurrences(of: "0.4", with: "1.2")] {
            #expect(throws: (any Error).self) { try KumoroParser.parse(bad, ids: [], pictureSize: size) }
        }
    }
}
