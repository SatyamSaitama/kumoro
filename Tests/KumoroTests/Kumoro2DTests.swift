import AppKit
import Testing
@testable import Kumoro

@Suite struct Kumoro2DTests {
    struct Screen {
        static let blue: UInt32 = 0xff0000ff, red: UInt32 = 0xffff0000, gold: UInt32 = 0xffffff00
        var pixels = [UInt32](repeating: 0xff141414, count: 128*80)

        mutating func fill(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ color: UInt32) {
            for row in y..<y+height {
                for col in x..<x+width { pixels[row*128+col] = color }
            }
        }

        func run(_ skill: KumoroGameScene, _ t: Double) -> [KumoroRealtimeAction] {
            pixels.withUnsafeBytes {
                skill.process(KumoroFrame(width: 128, height: 80, bytesPerRow: 512, base: $0.baseAddress!, bgra: true), now: t)
            }
        }
    }

    func scene(_ kind: KumoroGamePlan.Kind, _ x: Int, _ y: Int, controls: String = "arrows") throws -> KumoroGameScene {
        var fields = ["avatar":"#0000ff"]
        if kind != .hurdle && kind != .glide { fields["target"] = "yellow" }
        if kind != .alignX && kind != .alignY { fields["wall"] = "red" }
        return KumoroGameScene(kind: kind, player: CGPoint(x: Double(x)/128, y: Double(y)/80),
                                colors: try .init(fields, kind: kind), controls: controls)
    }

    @Test func navigatesAMazeAfterTheDirectPathCloses() throws {
        let g = try scene(.navigate, 16, 32)
        var x = 16, y = 32, crossed = false, arrived = false
        var elapsed = [Double]()
        for tick in 0..<200 {
            var screen = Screen()
            // First opening closes. The only remaining route is under the wall,
            // then back over the second wall to reach the item.
            screen.fill(52, 0, 4, tick < 12 ? 20 : 57, Screen.red)
            screen.fill(52, 41, 4, 16, Screen.red)
            screen.fill(79, 24, 4, 56, Screen.red)
            screen.fill(104, 30, 5, 5, Screen.gold)
            screen.fill(x-2, y-2, 4, 4, Screen.blue)
            let start = ProcessInfo.processInfo.systemUptime
            let action = screen.run(g, Double(tick)/60).first
            elapsed.append((ProcessInfo.processInfo.systemUptime-start)*1000)
            guard case .steer(let key?) = action else { Issue.record("No move at \(x),\(y)"); break }
            switch key {
            case "→": x += 1
            case "←": x -= 1
            case "↑": y -= 1
            case "↓": y += 1
            default: Issue.record("Unexpected move")
            }
            if x == 54 { crossed = y >= 59 }
            if (51...57).contains(x) && tick >= 12 { #expect(y >= 59) }
            if (78...84).contains(x) { #expect(y <= 22) }
            if x >= 103 && (29...36).contains(y) { arrived = true; break }
        }
        #expect(crossed && arrived)
        print("2D maze simulation: \(elapsed.count) frames, local map and move p95 \(elapsed.sorted()[elapsed.count*95/100]) ms")
    }

    @Test func rejectsNarrowGapsAndReleasesWhenGoalDisappears() throws {
        let g = try scene(.navigate, 16, 32)
        var s = Screen()
        s.fill(14,30,4,4,Screen.blue)
        s.fill(90,30,4,4,Screen.gold)
        s.fill(50,0,3,31,Screen.red)
        s.fill(50,33,3,47,Screen.red)
        #expect(s.run(g,0) == [.steer(nil)])
        s.fill(50,28,3,8,0xff141414)
        #expect(s.run(g,0.03) == [.steer("→")])
        s.fill(90,30,4,4,0xff141414)
        #expect(s.run(g,0.05) == [.steer(nil)])
    }

    @Test func tracksBothPaddleOrientationsAndReversesImmediately() throws {
        let horizontal = try scene(.alignX, 62, 70)
        let vertical = try scene(.alignY, 62, 70, controls: "wasd")
        var s = Screen()
        s.fill(57,68,10,4,Screen.blue)
        s.fill(88,40,4,4,Screen.gold)
        #expect(s.run(horizontal,0) == [.steer("→")])
        #expect(s.run(vertical,0) == [.steer("w")])
        s.fill(88,40,4,4,0xff141414)
        s.fill(24,75,4,4,Screen.gold)
        #expect(s.run(horizontal,0.016) == [.steer("←")])
        #expect(s.run(vertical,0.016) == [.steer("s")])
        s.fill(57,68,10,4,0xff141414)
        #expect(s.run(horizontal,0.032) == [.steer(nil)])
    }

    @Test func tapsToClimbAndAvoidsRepeatingWhileRising() throws {
        let g = try scene(.glide, 30, 36, controls: "space")
        var s = Screen()
        s.fill(28,34,4,4,Screen.blue)
        s.fill(52,0,8,12,Screen.red)
        s.fill(52,34,8,46,Screen.red)
        #expect(s.run(g,0) == [.press(" ", hold: 0.04)])
        #expect(s.run(g,0.12).isEmpty)
        s.fill(28,34,4,4,0xff141414)
        s.fill(28,31,4,4,Screen.blue)
        #expect(s.run(g,0.17).isEmpty)
    }

    @Test func jumpsOnceAsTerrainApproaches() throws {
        for gap in [false,true] {
            let g = try scene(.hurdle, 30, 48, controls: "up")
            var keys = [KumoroRealtimeAction]()
            for tick in 0..<20 {
                var s = Screen()
                s.fill(28,46,4,4,Screen.blue)
                s.fill(0,50,128,30,Screen.red)
                if gap { s.fill(52-tick,50,6,30,0xff141414) }
                else { s.fill(52-tick,44,4,6,Screen.red) }
                keys += s.run(g,Double(tick)/60)
            }
            #expect(keys == [.press("↑",hold: gap ? 0.23 : 0.16)])
        }
    }

    @Test func steeringCoalescesReleasesAndTimesOut() async throws {
        let keys = KumoroKeyScheduler()
        let lock = NSLock()
        var events = [String]()
        keys.post = { code, down in lock.withLock { events.append("\(code) \(down)") } }
        #expect(keys.steer("a"))
        #expect(!keys.steer("a"))
        #expect(keys.renewIfHeld("a"))
        #expect(!keys.renewIfHeld("d"))
        #expect(keys.steer("d"))
        #expect(lock.withLock { events == ["0 true","0 false","2 true"] })
        try await Task.sleep(for: .milliseconds(180))
        #expect(!keys.hasHeldKeys)
        #expect(!keys.renewIfHeld("d"))
        #expect(lock.withLock { events.last == "2 false" })
        keys.steer("a")
        keys.steer(nil)
        #expect(!keys.hasHeldKeys)
    }

    @Test func dropsStaleDecisionsAndReleasesHeldDirection() {
        let keys = KumoroKeyScheduler()
        keys.post = { _,_ in }
        let engine = KumoroRealtimeEngine(skill: KumoroTypingRunner(), keys: keys)
        engine.dispatch([.steer("a")])
        engine.dispatch([.steer("d")], shownAt: ProcessInfo.processInfo.systemUptime-0.18)
        #expect(engine.inputCount == 1 && engine.stats.staleFrames == 1 && !keys.hasHeldKeys)
        engine.stop()
    }

    @MainActor @Test func modelInspectsTheResultOfA2DController() async {
        let p = FakePlanner([#"{"steps":[{"op":"play","game":"align-y","area":[60,80,640,480],"player":[0.1,0.5],"controls":"arrows","avatar":"blue","target":"yellow"}],"next":"done"}"#,
                             #"{"next":"done","reply":"Round finished."}"#])
        var look = fakeLook()
        look.jpeg = Data([0,1,2])
        let s = await makeSession(p, actor: RecordingActor(), look: look)
        s.mode = .auto
        var games = [String]()
        s.realtimePlayer = { name in games.append(name); return "Check the result." }
        s.submit("Play this 2D game")
        await waitUntil { s.goal == nil }
        #expect(games == ["align-y"])
        #expect(p.turns.count == 2 && p.turns.last?.results == ["Check the result."])
        await s.end(reason: nil)
    }

    @Test func roundEndLabelsAreSpecific() {
        #expect(KumoroGameText.isRoundEnd(" GAME OVER! "))
        #expect(!KumoroGameText.isRoundEnd("Avoid a game over"))
    }

    @Test func sceneConfigurationIsBoundedAndRequiresVisualEvidence() throws {
        let size = CGSize(width: 800, height: 600)
        let raw = #"{"steps":[{"op":"play","game":"navigate","area":[60,80,640,480],"player":[0.25,0.38],"controls":"wasd","avatar":"blue","target":"yellow","wall":"red"}],"next":"continue"}"#
        let d = try KumoroParser.parse(raw, ids: [], pictureSize: size)
        guard case .play("navigate", let plan) = d.steps.first else { Issue.record("Missing play step"); return }
        #expect(plan.palette?.target == .named(.yellow))
        #expect(throws: (any Error).self) { try KumoroParser.parse(raw, ids: [], pictureSize: nil) }
        for bad in ["blue","#1122","hello"] {
            #expect(throws: (any Error).self) { try KumoroParser.parse(raw.replacingOccurrences(of:"yellow",with:bad), ids: [], pictureSize: size) }
        }
    }
}
