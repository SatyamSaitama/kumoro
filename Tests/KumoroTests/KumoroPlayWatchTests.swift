import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

/// A synthetic RGBA frame: a textured background shifted by `scroll` pixels, a red ball, and `hearts` red icons up top.
private func withFrame<T>(w: Int = 320, h: Int = 180, scroll: Int = 0, ball: (Int, Int)? = (100, 120), hearts: Int = 3,
                          _ body: (KumoroFrame) -> T) -> T {
    var px = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            let v = UInt8(60 + ((x + scroll) * 37 % 97) + (y > 120 ? 40 : 0))   // ground texture that scrolls
            px[i] = v / 2; px[i + 1] = v; px[i + 2] = v / 2; px[i + 3] = 255
            var red = false
            if let (bx, by) = ball, (x - bx) * (x - bx) + (y - by) * (y - by) <= 144 { red = true }
            for k in 0..<hearts where (x - (10 + k * 16)) * (x - (10 + k * 16)) + (y - 10) * (y - 10) <= 25 { red = true }
            if red { px[i] = 220; px[i + 1] = 30; px[i + 2] = 30 }
        }
    }
    return px.withUnsafeBytes { body(KumoroFrame(width: w, height: h, bytesPerRow: w * 4, base: $0.baseAddress!, bgra: false)) }
}

@Suite struct KumoroPlayWatchTests {
    @Test func findsThePlayerByColor() {
        let blobs = withFrame { KumoroBlob.find($0, paint: .named(.red), zone: CGRect(x: 0, y: 0.13, width: 1, height: 0.87)) }
        #expect(blobs.count == 1)
        #expect(abs(blobs[0].center.x - 100.0 / 320) < 0.02 && abs(blobs[0].center.y - 120.0 / 180) < 0.03)
    }

    @Test func measuresScrollFromTheBackground() {
        var meter = KumoroScrollMeter()
        for s in stride(from: 0, through: 40, by: 4) { withFrame(scroll: s, ball: nil) { meter.add($0) } }
        // 40 px of a 320 px view: 0.125 screens to the right.
        #expect(abs(meter.total - 0.125) < 0.02)
    }

    @Test func countsLivesAndReportsALoss() {
        var watch = KumoroPlayWatch(paint: .named(.red))
        var events: [KumoroPlayWatch.Event] = []
        for i in 0..<60 { withFrame(hearts: i < 30 ? 3 : 2) { if let e = watch.add($0, now: Double(i) / 50) { events.append(e) } } }
        #expect(watch.startLives == 3 && watch.lives == 2)
        #expect(events == [.lifeLost])
    }

    @Test func aWatchedPlanStopsWhenALifeIsLost() {
        let plan = KumoroGameManeuver([.init(key: "→", start: 0, hold: 3)], player: .named(.red))
        for i in 0..<60 { _ = withFrame(hearts: i < 30 ? 3 : 2) { plan.process($0, now: Double(i) / 50) } }
        guard case .finish(let why)? = plan.tick(now: 1.25).first else { Issue.record("no finish"); return }
        #expect(why.hasPrefix("Lost a life") && why.contains("move 1 (right)") && why.contains("Lives shown: 2"))
    }

    @Test func attemptsKeepTheRouteAndSaveItWhenTheLevelIsCleared() throws {
        var a = KumoroAttempts()
        let run = [KumoroGameManeuver.Move(key: "→", start: 0, hold: 1.5)]
        let jump = [KumoroGameManeuver.Move(key: "↑", start: 0, hold: 0.3)]
        #expect(a.record(run, outcome: "Plan done. Progress +0.80 screens (right is +). Screen text: LEVEL 01.") == nil)
        #expect(a.level == "1")
        #expect(a.record(jump, outcome: "Lost a life 0.4 s in, during move 1 (up). Progress +0.10 screens (right is +).") == nil)
        let done = a.record(run, outcome: "The level is complete. Progress +0.50 screens (right is +).")
        #expect(done?.level == "1" && done?.route.count == 2)   // the run twice; not the jump that lost a life
        #expect(a.note(saved: ["1"]).contains("replay"))

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("routes-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        KumoroRouteStore(url: file).save(game: "g", level: "1", route: done!.route)
        let back = KumoroRouteStore(url: file)
        #expect(back.levels(game: "g") == ["1"])
        #expect(back.route(game: "g", level: "1") == [run, run])
    }

    @Test func plansAcceptAPlayerColorAndReplayALevel() throws {
        let p = try KumoroGamePlan.parse(["avatar": "red", "moves": [["right", 0, 1.5], ["up", 1.1, 0.3]]], kind: .maneuver, pictureSize: nil)
        #expect(p.avatar == .named(.red) && p.moves.count == 2)
        #expect(try KumoroGamePlan.parse(["level": "01"], kind: .replay, pictureSize: nil).level == "1")
        #expect(throws: (any Error).self) { try KumoroGamePlan.parse([:], kind: .replay, pictureSize: nil) }
    }
}

@Suite struct KumoroWatchedPlanTests {
    @Test func stuckPlansGetToldToChangeApproach() {
        var a = KumoroAttempts()
        for _ in 0..<3 { _ = a.record([.init(key: "→", start: 0, hold: 1)], outcome: "Plan done. Progress +0.01 screens (right is +).") }
        #expect(a.note(saved: []).contains("STUCK") && a.note(saved: []).contains("box"))
    }
}

@Suite struct KumoroPlanMergeTests {
    @Test func backToBackHoldsOfOneKeyMerge() throws {
        let m = try KumoroGameManeuver.Move.parse([["right", 0, 1.5], ["up", 1.1, 0.3], ["right", 1.5, 1.2]])
        #expect(m == [.init(key: "→", start: 0, hold: 2.7), .init(key: "↑", start: 1.1, hold: 0.3)])
    }
}
