import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

/// A synthetic road: green grass, a grey road centred at `road`, and a red car at `car` near the bottom.
private func withRoad<T>(w: Int = 300, h: Int = 200, road: Int, car: Int, _ body: (KumoroFrame) -> T) -> T {
    var px = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            var c: (UInt8, UInt8, UInt8) = (0x3a, 0x7a, 0x3a)
            if abs(x - road) <= 60 { c = (0x55, 0x55, 0x55) }
            if abs(x - car) <= 8, (150...180).contains(y) { c = (0xdd, 0x22, 0x22) }
            px[i] = c.0; px[i + 1] = c.1; px[i + 2] = c.2; px[i + 3] = 255
        }
    }
    return px.withUnsafeBytes { body(KumoroFrame(width: w, height: h, bytesPerRow: w * 4, base: $0.baseAddress!, bgra: false)) }
}

private let driveJSON: [String: Any] = [
    "avatar": "red", "hold": ["w"], "for": 30,
    "rules": [
        ["when": ["align": "left", "on": "#555555"], "do": ["press": "d", "hold": 0.06], "every": 0.05],
        ["when": ["align": "right", "on": "#555555"], "do": ["press": "a", "hold": 0.06], "every": 0.05],
        ["when": ["text": "finished"], "do": ["stop": "finished"]],
    ],
]

@Suite struct KumoroGameRulesTests {
    @Test func rulesParseFromAPlayStep() throws {
        let plan = try KumoroGamePlan.parse(driveJSON, kind: .rules, pictureSize: nil)
        let rules = try #require(plan.rules)
        #expect(plan.avatar == .named(.red))
        #expect(rules.hold == ["w"])
        #expect(rules.duration == 30)
        #expect(rules.rules.count == 3)
        #expect(rules.rules[0].act == .press("d", 0.06))
        #expect(rules.rules[2].act == .stop("finished"))
    }

    @Test func badRulesAreRefused() {
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": []]) }
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["when": ["always": true], "do": ["press": "cmd"]]]]) }
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["when": ["run": "rm -rf"], "do": ["press": "w"]]]]) }
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["for": 600, "rules": [["when": ["always": true], "do": ["press": "w"]]]]) }
    }

    @Test func holdsTheThrottleAndSteersBackToTheRoad() throws {
        let setup = try KumoroGameRules.parse(driveJSON)
        let skill = KumoroGameRules(setup, player: .named(.red))
        // Car left of the road's middle: throttle down, then steer right (d).
        let first = withRoad(road: 160, car: 120) { skill.process($0, now: 0) }
        #expect(first.contains(.press("w", hold: 30)))
        #expect(first.contains(.press("d", hold: 0.06)))
        #expect(!first.contains(.press("a", hold: 0.06)))
        // Car right of it: steer left (a).
        let second = withRoad(road: 120, car: 170) { skill.process($0, now: 0.1) }
        #expect(second.contains(.press("a", hold: 0.06)))
        #expect(!second.contains(.press("d", hold: 0.06)))
        // Centred: no steering.
        let third = withRoad(road: 150, car: 150) { skill.process($0, now: 0.2) }
        #expect(third.filter { if case .press = $0 { true } else { false } }.isEmpty)
    }

    @Test func aStopRuleEndsTheRunWithWhatFired() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse(driveJSON), player: .named(.red))
        _ = withRoad(road: 160, car: 120) { skill.process($0, now: 0) }
        skill.read([(text: "Speed 30", box: .zero)], now: 0.2)     // what showed when the run began
        skill.read([(text: "Finished in 31 s", box: .zero)], now: 0.5)
        _ = withRoad(road: 160, car: 160) { skill.process($0, now: 0.6) }
        let end = skill.tick(now: 0.61)
        guard case .finish(let why)? = end.first else { Issue.record("no finish"); return }
        #expect(why.hasPrefix("Rule 3 stopped: finished."))
        #expect(why.contains("1×1"))
    }

    @Test func timeUpHandsBack() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse(["for": 2, "rules": [["when": ["always": true], "do": ["press": "space"], "every": 1]]]),
                                     player: nil)
        _ = withRoad(road: 150, car: 150) { skill.process($0, now: 0) }
        #expect(skill.tick(now: 1).isEmpty)
        guard case .finish(let why)? = skill.tick(now: 2.1).first else { Issue.record("no finish"); return }
        #expect(why.hasPrefix("Time up."))
    }

    @Test func heldKeyGuidanceOffersRules() {
        #expect(KumoroLines.holdGuidance.contains("\"game\":\"rules\""))
    }
}

@Suite struct KumoroRacingPlanTests {
    /// Plans a racing game sent in a live run: throttle held across steering taps.
    @Test func racingPlansWithAThrottleParse() throws {
        let json = ##"{"steps":[{"op":"play","game":"maneuver","avatar":"#FF8C00","moves":[["up",0,3],["left",1,0.6],["up",3,2],["right",3.5,0.8],["up",4.5,2.5]]}],"next":"continue"}"##
        let d = try KumoroParser.parse(json, ids: [], pictureSize: CGSize(width: 1000, height: 600))
        guard case .play(_, let plan)? = d.steps.first else { Issue.record("no play"); return }
        #expect(plan.moves.first?.key == "↑")
    }
}

@Suite struct KumoroGameHarnessTests {
    private func blob(_ x: Double, _ y: Double, _ cells: Int) -> KumoroBlob {
        KumoroBlob(center: CGPoint(x: x, y: y), box: CGRect(x: x, y: y, width: 0.02, height: 0.02), cells: cells)
    }

    @Test func onlyARowOfAlikeIconsCountsAsLives() {
        #expect(KumoroPlayWatch.lifeIcons([blob(0.1, 0.05, 6), blob(0.15, 0.05, 6), blob(0.2, 0.05, 7)]) == 3)
        // A big badge and small map dots aren't lives.
        #expect(KumoroPlayWatch.lifeIcons([blob(0.3, 0.05, 40), blob(0.1, 0.09, 4)]) == -1)
        #expect(KumoroPlayWatch.lifeIcons([blob(0.1, 0.02, 6), blob(0.15, 0.10, 6)]) == -1)
        #expect(KumoroPlayWatch.lifeIcons([]) == 0)
    }

    @Test func orangeIsAPlayerColor() throws {
        #expect(try KumoroGameScene.Paint("orange", "avatar") == .named(.orange))
        #expect(KumoroGameSignals.Color.orange.matches(240, 140, 30))
        #expect(!KumoroGameSignals.Color.orange.matches(90, 90, 90))
    }

    @Test func rulesFieldsPassTheStepParser() throws {
        let json = ##"{"steps":[{"op":"play","game":"rules","avatar":"red","hold":["w"],"for":20,"rules":[{"when":{"always":true},"do":{"press":"d"}}]}],"next":"continue"}"##
        let d = try KumoroParser.parse(json, ids: [], pictureSize: CGSize(width: 900, height: 500))
        guard case .play("rules", let plan)? = d.steps.first else { Issue.record("no play"); return }
        #expect(plan.rules?.hold == ["w"])
    }
}

@Suite struct KumoroColorMatchTests {
    @Test func aGreyDoesNotMatchAMutedGreen() throws {
        let grey = try KumoroGameScene.Paint("#555555", "on")
        #expect(grey.matches(0x55, 0x55, 0x55))
        #expect(grey.matches(0x60, 0x60, 0x5c))
        #expect(!grey.matches(0x3a, 0x7a, 0x3a))
    }

    @Test func theTimeLimitHoldsOnTheFramePath() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse(["for": 2, "rules": [["when": ["always": true], "do": ["press": "w"], "every": 5]]]),
                                     player: nil)
        _ = withRoadFrame { skill.process($0, now: 0) }
        let end = withRoadFrame { skill.process($0, now: 2.05) }
        guard case .finish(let why)? = end.first else { Issue.record("no finish"); return }
        #expect(why.hasPrefix("Time up."))
    }
}

private func withRoadFrame<T>(_ body: (KumoroFrame) -> T) -> T {
    let px = [UInt8](repeating: 90, count: 40 * 30 * 4)
    return px.withUnsafeBytes { body(KumoroFrame(width: 40, height: 30, bytesPerRow: 160, base: $0.baseAddress!, bgra: false)) }
}

@Suite struct KumoroRulesControlTests {
    @Test func aKeepRuleHoldsWhileTrueAndLetsGoAfter() throws {
        let setup = try KumoroGameRules.parse(["rules": [["when": ["align": "left", "on": "#555555"], "do": ["keep": "d"]]]])
        let skill = KumoroGameRules(setup, player: .named(.red))
        let a = withRoad(road: 160, car: 120) { skill.process($0, now: 0) }
        #expect(a.contains(.keep("d", for: 0.2)))
        let b = withRoad(road: 160, car: 125) { skill.process($0, now: 0.02) }
        #expect(b.contains(.keep("d", for: 0.2)))            // renewed every frame, no throttle
        let c = withRoad(road: 150, car: 150) { skill.process($0, now: 0.04) }
        #expect(c.contains(.release("d")))
        let d = withRoad(road: 150, car: 150) { skill.process($0, now: 0.06) }
        #expect(!d.contains(.release("d")))                  // released once
    }

    @Test func numbersAreReadNextToTheirLabel() {
        #expect(KumoroGameRules.number("km/h", in: "lap 1/2 195km/h ahead") == 195)
        #expect(KumoroGameRules.number("speed", in: "speed: 120 boost") == 120)
        #expect(KumoroGameRules.number("progress", in: "progress 45,5 %") == 45.5)
        #expect(KumoroGameRules.number("km/h", in: "no reading") == nil)
    }

    @Test func allOfNeedsEveryConditionAndNumbersGoStale() throws {
        let setup = try KumoroGameRules.parse(["rules": [["when": ["all": [["number": "km/h", "below": 150], ["align": "left", "on": "#555555"]]],
                                                            "do": ["keep": "space"]]]])
        let skill = KumoroGameRules(setup, player: .named(.red))
        skill.read([(text: "120 km/h", box: .zero)], now: 0)
        #expect(withRoad(road: 160, car: 120) { skill.process($0, now: 0.1) }.contains(.keep(" ", for: 0.2)))
        skill.read([(text: "180 km/h", box: .zero)], now: 0.2)
        #expect(withRoad(road: 160, car: 120) { skill.process($0, now: 0.3) }.contains(.release(" ")))
        skill.read([(text: "120 km/h", box: .zero)], now: 0.4)
        #expect(!withRoad(road: 160, car: 160) { skill.process($0, now: 0.5) }.contains(.keep(" ", for: 0.2)))
        // A number from 2 s ago doesn't count.
        #expect(!withRoad(road: 160, car: 120) { skill.process($0, now: 2.5) }.contains(.keep(" ", for: 0.2)))
    }

    @Test func clicksGoToAColorOrAPoint() throws {
        let setup = try KumoroGameRules.parse(["rules": [["when": ["color": "red", "zone": [0, 0.5, 1, 0.5]], "do": ["click": "red"]]]])
        let skill = KumoroGameRules(setup, player: nil)
        let out = withRoad(road: 150, car: 100) { skill.process($0, now: 0) }
        guard case .click(let p)? = out.first(where: { if case .click = $0 { true } else { false } }) else { Issue.record("no click"); return }
        #expect(abs(p.x - 0.33) < 0.03 && abs(p.y - 0.825) < 0.05)
        // Throttled to every 0.3 s by default.
        #expect(!withRoad(road: 150, car: 100) { skill.process($0, now: 0.1) }.contains { if case .click = $0 { true } else { false } })
        let point = try KumoroGameRules.parse(["rules": [["when": ["always": true], "do": ["click": [0.5, 0.8]]]]])
        #expect(point.rules[0].act == .click(CGPoint(x: 0.5, y: 0.8)))
    }

    @Test func unsafeOrUnboundedControlsAreRefused() {
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["when": ["always": true], "do": ["click": "red"], "every": 0.05]]]) }
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["when": ["all": [["always": true]]], "do": ["press": "w"]]]]) }
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["when": ["all": [["all": [["always": true], ["always": true]]], ["always": true]]], "do": ["press": "w"]]]]) }
        let four = (0..<4).map { _ in ["when": ["always": true], "do": ["keep": "w"]] as [String: Any] }
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": four]) }
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["when": ["number": "km/h"], "do": ["press": "w"]]]]) }
    }
}

@Suite struct KumoroRulesConflictTests {
    @Test func aKeptKeyIsNotAlsoHeldAllRun() throws {
        let setup = try KumoroGameRules.parse(["hold": ["w", "d"], "rules": [["when": ["number": "km/h", "below": 95], "do": ["keep": "w"]]]])
        #expect(setup.hold == ["d"])
    }
}

@Suite struct KumoroRulesFromLiveRunsTests {
    /// The rule set a live Drive+ run sent (rejected before: the color condition had no zone).
    @Test func aColorConditionWithoutAZoneMeansAnywhere() throws {
        let json = ##"{"steps":[{"op":"play","game":"rules","avatar":"red","for":40,"rules":[{"when":{"align":"left","on":"#555555"},"do":{"press":"d","hold":0.06},"every":0.05},{"when":{"align":"right","on":"#555555"},"do":{"press":"a","hold":0.06},"every":0.05},{"when":{"number":"km/h","below":105},"do":{"keep":"w"}},{"when":{"color":"yellow"},"do":{"click":"yellow"},"every":0.1},{"when":{"text":"finished"},"do":{"stop":"finished"}}]}],"next":"continue"}"##
        let d = try KumoroParser.parse(json, ids: [], pictureSize: CGSize(width: 900, height: 500))
        guard case .play("rules", let plan)? = d.steps.first, let rules = plan.rules else { Issue.record("no rules"); return }
        #expect(rules.rules[3].when == .color(.named(.yellow), CGRect(x: 0, y: 0, width: 1, height: 1), true))
        #expect(rules.rules[2].act == .keep("w"))
    }
}

@Suite struct KumoroRulesWithoutWhenTests {
    @Test func aRuleWithoutWhenAlwaysApplies() throws {
        let setup = try KumoroGameRules.parse(["rules": [["do": ["click": "#FFD700"], "every": 0.3]]])
        #expect(setup.rules[0].when == .always)
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["when": "now", "do": ["press": "w"]]]]) }
    }
}

@Suite struct KumoroNumberGlanceTests {
    @Test func aFoundNumberIsReReadInItsOwnBoxOften() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse(["rules": [["when": ["number": "km/h", "below": 100], "do": ["keep": "w"]]]]),
                                     player: nil)
        // The first frame asks for a full read.
        #expect(withRoad(road: 150, car: 150) { skill.process($0, now: 0) }.contains(.read(CGRect(x: 0, y: 0, width: 1, height: 1))))
        skill.read([(text: "Speed 95 km/h · speed limit 110", box: CGRect(x: 0.4, y: 0.02, width: 0.2, height: 0.03))],
                   in: CGRect(x: 0, y: 0, width: 1, height: 1), now: 0.05)
        // Then the number's own box, not the whole page.
        let next = withRoad(road: 150, car: 150) { skill.process($0, now: 0.12) }
        guard case .read(let box)? = next.first(where: { if case .read = $0 { true } else { false } }) else { Issue.record("no read"); return }
        #expect(box.width < 0.5 && box.contains(CGPoint(x: 0.5, y: 0.035)))
        #expect(next.contains(.keep("w", for: 0.2)))
        // A box read updates the value: over the limit now, so let go.
        skill.read([(text: "104 km/h", box: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5))], in: box, now: 0.15)
        #expect(withRoad(road: 150, car: 150) { skill.process($0, now: 0.2) }.contains(.release("w")))
    }
}

@Suite struct KumoroAlignCenterTests {
    @Test func alignCenterHoldsOnTheBandsMiddle() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse(["rules": [["when": ["align": "center", "on": "#555555", "margin": 0.05], "do": ["keep": "w"]]]]),
                                     player: .named(.red))
        #expect(withRoad(road: 150, car: 152) { skill.process($0, now: 0) }.contains(.keep("w", for: 0.2)))
        #expect(withRoad(road: 150, car: 100) { skill.process($0, now: 0.05) }.contains(.release("w")))
    }
}

@Suite struct KumoroNumberTrendTests {
    @Test func aRisingNumberLetsGoBeforeTheLimit() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse(["rules": [["when": ["number": "km/h", "below": 110], "do": ["keep": "w"]]]]),
                                     player: nil)
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        skill.read([(text: "90 km/h", box: .zero)], in: full, now: 0)
        #expect(withRoad(road: 150, car: 150) { skill.process($0, now: 0.05) }.contains(.keep("w", for: 0.2)))
        // 100 km/h and climbing 50 a second: 0.3 s from now it's past 110, so no more full hold, only a short pulse.
        skill.read([(text: "100 km/h", box: .zero)], in: full, now: 0.2)
        let near = withRoad(road: 150, car: 150) { skill.process($0, now: 0.25) }
        #expect(!near.contains(.keep("w", for: 0.2)))
        #expect(near.contains { if case .keep("w", let h) = $0 { h < KumoroGameRules.pulseBeat } else { false } })
        // At the limit: let go.
        skill.read([(text: "110 km/h", box: .zero)], in: full, now: 0.4)
        #expect(withRoad(road: 150, car: 150) { skill.process($0, now: 0.45) }.contains(.release("w")))
    }

    @Test func aStopRuleIgnoresTheLastRunsResult() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse(["rules": [["when": ["text": "finished"], "do": ["stop": "done"]]]]), player: nil)
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        _ = withRoad(road: 150, car: 150) { skill.process($0, now: 0) }
        skill.read([(text: "Failed: finished in 27 s", box: .zero)], in: full, now: 0.05)
        _ = withRoad(road: 150, car: 150) { skill.process($0, now: 0.1) }
        #expect(skill.tick(now: 0.11).isEmpty)
    }
}

@Suite struct KumoroRulesBriefTests {
    @Test func rulesReadBackInAFewWords() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse([
            "hold": ["a"],
            "rules": [["when": ["number": "km/h", "below": 100], "do": ["keep": "w"]],
                      ["when": ["align": "left", "on": "#555555"], "do": ["press": "d", "hold": 0.06]],
                      ["do": ["click": "yellow"]],
                      ["when": ["text": "finished"], "do": ["stop": "done"]]]]), player: .named(.red))
        #expect(skill.brief == "hold a all run; keep w while km/h < 100; tap d 0.06 s when left of #555555 (margin 0.03); click yellow when always; stop on text 'finished'")
    }
}

@Suite struct KumoroFollowTests {
    private func skill(_ extra: [String: Any] = [:]) throws -> KumoroGameRules {
        var d: [String: Any] = ["follow": "#555555", "keys": ["a", "d"]]
        d.merge(extra) { $1 }
        return KumoroGameRules(try KumoroGameRules.parse(["rules": [["do": d]]]), player: .named(.red))
    }

    private func steerHold(_ actions: [KumoroRealtimeAction], _ key: Character) -> TimeInterval? {
        for a in actions { if case .keep(let k, let h) = a, k == key { return h } }
        return nil
    }

    @Test func holdsLongerTheFurtherOff() throws {
        let near = try skill(["ahead": 0])
        let far = try skill(["ahead": 0])
        let a = withRoad(road: 160, car: 150) { near.process($0, now: 0) }   // 10 px of 300 off
        let b = withRoad(road: 160, car: 120) { far.process($0, now: 0) }    // 40 px off
        let ha = try #require(steerHold(a, "d")), hb = try #require(steerHold(b, "d"))
        #expect(ha < hb)
        #expect(steerHold(a, "a") == nil)
    }

    @Test func letsGoOnTheLineAndSwitchesSides() throws {
        let s = try skill(["ahead": 0])
        #expect(steerHold(withRoad(road: 160, car: 120) { s.process($0, now: 0) }, "d") != nil)
        let centred = withRoad(road: 150, car: 150) { s.process($0, now: 0.5) }
        #expect(centred.contains(.release("d")))
        let other = withRoad(road: 100, car: 150) { s.process($0, now: 1.0) }
        #expect(steerHold(other, "a") != nil)
    }

    @Test func parsesAndRejects() throws {
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["do": ["follow": "#555555", "keys": ["a", "a"]]]]]) }
        #expect(throws: (any Error).self) { try KumoroGameRules.parse(["rules": [["do": ["follow": "#555555"]], ["do": ["follow": "red"]]]]) }
        let s = try KumoroGameRules.parse(["rules": [["do": ["follow": "#555555"]]]])
        #expect(s.rules[0].act == .follow(.rgb(0x55, 0x55, 0x55), left: "←", right: "→", ahead: 0.2, gain: 1))
        #expect(s.rules[0].every == 0.06)
    }
}

@Suite struct KumoroHeldTrendTests {
    /// A throttle that adds 50 a second, a display that refreshes every 0.2 s: once the held trend is learned,
    /// pressing again after a coast-down looks ahead with it and doesn't wait for the number to cross the limit.
    @Test func lookAheadUsesHowTheNumberMovesWhileHeld() throws {
        let skill = KumoroGameRules(try KumoroGameRules.parse(["rules": [["when": ["number": "km/h", "below": 110], "do": ["keep": "w"]]]]),
                                     player: nil)
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        func frame(_ t: Double) -> [KumoroRealtimeAction] { withRoad(road: 150, car: 150) { skill.process($0, now: t) } }
        skill.read([(text: "50 km/h", box: .zero)], in: full, now: 0)
        #expect(frame(0.01).contains(.keep("w", for: 0.2)))
        // Same value read twice (display not refreshed yet): no flat trend learned from it.
        skill.read([(text: "50 km/h", box: .zero)], in: full, now: 0.1)
        skill.read([(text: "60 km/h", box: .zero)], in: full, now: 0.2)     // +50/s while held
        _ = frame(0.21)
        // Coasting down well below the limit: still pressing...
        skill.read([(text: "80 km/h", box: .zero)], in: full, now: 1.0)
        #expect(frame(1.01).contains(.keep("w", for: 0.2)))
        // ...but at 96 the held trend says 110 within the look-ahead, so it only feathers: a pulse of part of a beat.
        skill.read([(text: "96 km/h", box: .zero)], in: full, now: 1.2)
        let near = frame(1.21)
        #expect(!near.contains(.keep("w", for: 0.2)))
        #expect(near.contains { if case .keep("w", let h) = $0 { h > 0.03 && h < KumoroGameRules.pulseBeat } else { false } })
    }
}
