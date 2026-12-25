import ScreenCaptureKit
import AppKit
import Foundation
import Testing
@testable import Kumoro

/// A game-like frame: dark wall, lit floor from 58% down, a black gap or a bright crate at `x` (game widths).
private func scene(gapAt: Double? = nil, gapWidth: Double = 0.1, crateAt: Double? = nil,
                   drop: Double = 0, airborne: Bool = false, bridge: Bool = false, w: Int = 640, h: Int = 360) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func fill(_ gray: CGFloat, _ x: Double, _ y: Double, _ ww: Double, _ hh: Double) {
        ctx.setFillColor(CGColor(gray: gray, alpha: 1))
        // CGContext is bottom-left; our frames are top-left.
        ctx.fill(CGRect(x: x * Double(w), y: (1 - y - hh) * Double(h), width: ww * Double(w), height: hh * Double(h)))
    }
    fill(27 / 255, 0, 0, 1, 1)                         // wall
    fill(90 / 255, 0, 0.58, 1, 0.42)                   // floor
    fill(0.45, 0.48, 0.45, 0.06, 0.13)                 // the runner
    if let g = gapAt { fill(0, 0.555 + g, 0.58, gapWidth, 0.42) }
    if let g = gapAt, drop > 0 { fill(0, 0.555 + g + gapWidth, 0.58, 1, drop) }
    if bridge {
        ctx.setFillColor(red: 0.58, green: 0.43, blue: 0.26, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: Double(w), height: 0.42 * Double(h)))
    }
    if airborne { fill(0, 0.47, 0.58, 0.08, 0.18) }
    if let c = crateAt { fill(150 / 255, 0.555 + c, 0.43, 0.09, 0.15) }
    return ctx.makeImage()!
}

@Suite struct KumoroRealtimeTests {
    @Test func repeatedJumpsAcrossCountdownAndRestarts() throws {
        for fps in [24, 30, 60] {
            let runner = KumoroTypingRunner()
            let scheduler = KumoroKeyScheduler()
            scheduler.post = { _, _ in } // Never send test inputs to the Mac.
            let engine = KumoroRealtimeEngine(skill: runner, keys: scheduler)
            var time = 0.0
            var pressed = [Character]()
            func step(_ image: CGImage) throws {
                let moves = try #require(KumoroFrame.reading(image) { runner.process($0, now: time) })
                for case .press(let key, _) in moves { pressed.append(key) }
                engine.dispatch(moves)
                time += 1.0 / Double(fps)
            }
            for (index, key) in "ASDFGHJKL;".enumerated() {
                if index == 0 || index == 5 {
                    runner.read([("Wait...", .zero)], now: time)
                    let near = scene(gapAt: 0.015)
                    for _ in 0..<fps { try step(near) }
                    #expect(engine.inputCount == index)
                }
                let velocity = [0.28,0.41,0.55][index % 3]
                var distance = 0.32
                while distance > 0 {
                    runner.read([("Hit \(key) to jump", .zero)], now: time)
                    try step(scene(gapAt: distance, gapWidth: 0.06, w: 384, h: 216))
                    distance -= velocity / Double(fps)
                }
                scheduler.releaseAll()
                let flight = scene(airborne: true)
                for _ in 0..<(fps/2) { try step(flight) }
                #expect(engine.inputCount == index + 1)
            }
            #expect(String(pressed) == "asdfghjkl;")
            runner.read([("Level complete", .zero)], now: time)
            try step(scene(gapAt: 0))
            #expect(runner.completed && !scheduler.hasHeldKeys)
        }
    }

    @Test func levelMenuBlocksCachedKeysAndEndsOnlyWhenStable() {
        let r = KumoroTypingRunner()
        r.read([("Hit D to jump", .zero)], now: 0)
        let ctx = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 2560,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        ctx.setFillColor(gray: 0.25, alpha: 1)
        for x in [95, 214, 333, 452] {
            for y in [42, 194] { ctx.fill(CGRect(x: x, y: y, width: 94, height: 123)) }
        }
        let menu = ctx.makeImage()!
        func process(_ image: CGImage, _ t: Double) -> [KumoroRealtimeAction] {
            KumoroFrame.reading(image) { r.process($0, now: t) }!
        }
        #expect(process(menu, 0.01).isEmpty)
        _ = process(scene(), 0.15)
        #expect(process(menu, 0.35).isEmpty)
        #expect(process(menu, 0.62) == [.finish("Back at level selection.")])
        #expect(r.jumps == 0)
    }

    @Test func bridgeNeedsAJumpEvenBeforeADarkGapAppears() {
        let runner = KumoroTypingRunner()
        let planks = scene(bridge: true)
        let airborne = scene(airborne: true, bridge: true)
        runner.read([("Hit D to jump", .zero)], now: 0)
        var actions: [KumoroRealtimeAction] = []
        for i in 0...60 {
            let time = Double(i) / 60
            if i == 8 { runner.read([("Hit F to jump", .zero)], now: time) }
            let frame = i > 3 && i < 58 ? airborne : planks
            for case let .press(key, hold) in KumoroFrame.reading(frame, { runner.process($0, now: time) })! {
                actions.append(.press(key, hold: hold))
            }
        }
        #expect(actions == [.press("d", hold: 0.45), .press("f", hold: 0.45)])
        runner.read([("Watch out..", .zero)], now: 1.2)
        runner.read([("Wait...", .zero)], now: 4.3)
        #expect(runner.falls == 1 && runner.letter == nil)
    }

    @Test func playfieldAnchorsToTheWholePrompt() throws {
        let screen = CGRect(x: 0, y: 0, width: 1680, height: 1050)
        for h in [22.0, 30.0] {
            let prompt = CGRect(x: 594, y: 350 - h / 2, width: 148, height: h)
            let region = try #require(KumoroGameFinder.playfield(prompt: prompt, display: screen))
            #expect(abs(region.minX - 200) < 3)
            #expect(abs(region.minY - 200) < 3)
            #expect(abs(region.width - 846) < 3)
        }
    }

    @Test func recognizesLowerLandingsAndRejectsFreeFall() throws {
        let r = KumoroTypingRunner()
        let ledge = scene(gapAt: 0.12, gapWidth: 0.046, drop: 0.084)
        let edge = try #require(KumoroFrame.reading(ledge) { r.scan($0) }!)
        #expect(edge.kind == .gap && abs(edge.width - 0.046) < 0.01)
        #expect(KumoroFrame.reading(scene(gapAt: 0, gapWidth: 0.44)) { r.scan($0) }! == nil)
        #expect(KumoroFrame.reading(scene(gapAt: 0.03, airborne: true)) { r.scan($0) }! == nil)
        #expect(KumoroTypingRunner.promptLetter("Hit 5 to jump") == "s")
        #expect(KumoroTypingRunner.promptLetter("Hit \tD  to jump") == "d")
        #expect(KumoroTypingRunner.promptLetter("Hit X to exit") == nil)
    }

    @Test func wideJumpWaitsForEdgeAndDoesNotConsumeNextCueInFlight() {
        let runner = KumoroTypingRunner()
        var keys: [Character] = []
        var launch = 0.0
        for i in 0...85 {
            let t = Double(i) / 60
            let x = max(0, 0.2 - 0.30 * t)
            let inAir = !keys.isEmpty
            if i % 6 == 0 { runner.read([(inAir ? "Hit S to jump" : "Hit A to jump", .zero)], now: t) }
            let frame = scene(gapAt: x, gapWidth: 0.14, airborne: inAir)
            for case let .press(key, hold) in KumoroFrame.reading(frame, { runner.process($0, now: t) })! {
                launch = x
                keys.append(key)
                #expect(hold >= 0.26)
            }
        }
        #expect(keys == ["a"])
        #expect(launch <= 0.02 && launch > 0)
        #expect(runner.letter == "s")
    }

    @Test func seesGapsAndCratesAhead() {
        let r = KumoroTypingRunner()
        let gap = KumoroFrame.reading(scene(gapAt: 0.2)) { r.scan($0) }!
        #expect(gap?.kind == .gap && abs((gap?.distance ?? 0) - 0.2) < 0.02)
        let crate = KumoroFrame.reading(scene(crateAt: 0.3)) { r.scan($0) }!
        #expect(crate?.kind == .crate && abs((crate?.distance ?? 0) - 0.3) < 0.02)
        #expect(KumoroFrame.reading(scene()) { r.scan($0) }! == nil)
        #expect(KumoroTypingRunner.promptLetter("Hit A to jump") == "a")
        #expect(KumoroTypingRunner.promptLetter("Hit S to jum") == "s")
        #expect(KumoroTypingRunner.promptLetter("Watch out..") == nil)
    }

    @Test func jumpsWithTheShownLetterJustBeforeTheGap() {
        let r = KumoroTypingRunner()
        var presses: [(Character, TimeInterval, TimeInterval)] = []
        var t = 0.0
        r.read([(text: "Hit A to jump", box: .zero)], now: 0)
        // The gap comes at 0.5 game widths a second, from 0.4 away.
        var x = 0.4
        while x > -0.05 {
            for action in KumoroFrame.reading(scene(gapAt: max(0, x), gapWidth: 0.08)) { r.process($0, now: t) }! {
                if case .press(let k, let hold) = action { presses.append((k, hold, t)) }
            }
            t += 1.0 / 60; x -= 0.5 / 60
        }
        #expect(presses.count == 1)
        let (key, hold, at) = presses[0]
        let timeLeft = (0.4 - 0.5 * at) / 0.5
        #expect(key == "a" && hold == 0.12)
        #expect(timeLeft > 0.05 && timeLeft <= 0.17)         // pressed about 0.16 s before the edge
        #expect(r.letter == nil)                              // waits for the next letter
        #expect(abs((r.speed ?? 0) - 0.5) < 0.05)
        // Just after the jump the prompt still shows A: never press A again for that.
        r.read([(text: "Hit A to jump", box: .zero)], now: t)
        #expect(r.letter == nil)
        // The game took it (S now), but it fell anyway: next time it goes earlier and holds longer.
        r.read([(text: "Hit S to jump", box: .zero)], now: t + 0.1)
        #expect(r.letter == "s")
        r.read([(text: "Watch out..", box: .zero)], now: t + 0.5)
        #expect(r.falls == 1 && r.lead[.gap]! > 0.16 && r.hold[.gap]! > 0.12)
        #expect(r.fallCauses == ["jumped short": 1] && r.summary.contains("1 jumped short"))

        // A gap in reach with no letter read: that's the cause, and the timing isn't changed for it.
        let r2 = KumoroTypingRunner()
        var t2 = 0.0, x2 = 0.4, asked = 0
        while x2 > -0.02 {
            for a in KumoroFrame.reading(scene(gapAt: max(0, x2))) { r2.process($0, now: t2) }! {
                if case .read = a { asked += 1 }
                if case .press = a { Issue.record("pressed without a letter") }
            }
            t2 += 1.0 / 60; x2 -= 0.5 / 60
        }
        #expect(asked > 30)                                   // with no letter it asks on every frame
        r2.read([(text: "Watch out..", box: .zero)], now: t2 + 0.3)
        #expect(r2.fallCauses["no letter yet"] == 1 && r2.lead[.gap] == 0.16)
    }

    @Test func keysAreHeldForTheirTimeAndNeverTwice() async {
        let k = KumoroKeyScheduler()
        final class Log: @unchecked Sendable { var events: [(CGKeyCode, Bool, TimeInterval)] = []; let lock = NSLock() }
        let log = Log()
        k.post = { code, down in log.lock.withLock { log.events.append((code, down, ProcessInfo.processInfo.systemUptime)) } }
        #expect(k.press("a", hold: 0.1))
        #expect(!k.press("a", hold: 0.1))                    // still held
        #expect(!k.press("é", hold: 0.1))
        try? await Task.sleep(for: .milliseconds(200))
        let e = log.lock.withLock { log.events }
        #expect(e.count == 2 && e[0].1 && !e[1].1 && e[0].0 == CGKeyCode(0))
        #expect(e[1].2 - e[0].2 >= 0.09)
        #expect(k.press("a", hold: 5))
        k.releaseAll()
        #expect(log.lock.withLock { log.events.last?.1 } == false)
        #expect(k.press("s", hold: 0.05))
        k.releaseAll()
        #expect(k.press("s", hold: 2))
        try? await Task.sleep(for: .milliseconds(120))
        #expect(log.lock.withLock { log.events.last?.1 } == true)
        k.releaseAll()
        #expect(log.lock.withLock { log.events.count } == 8)
    }

    @MainActor @Test func aReflexIsAStepTheModelChooses() async throws {
        let reply = #"{"steps":[{"op":"play","game":"typing-runner"}],"next":"done"}"#
        let d = try KumoroParser.parse(reply, ids: [], pictureSize: nil)
        #expect(d.steps == [.play("typing-runner")])
        #expect(throws: (any Error).self) { try KumoroParser.parse(#"{"steps":[{"op":"play","game":"chess"}],"next":"done"}"#, ids: [], pictureSize: nil) }

        let p = FakePlanner([reply])
        let s = await makeSession(p, actor: RecordingActor())
        var played: [String] = []
        s.realtimePlayer = { game in played.append(game); return "Played the game: Stopped. 12 jumps, 1 falls." }
        s.submit("play the typing runner game")
        await waitUntil { s.goal == nil }
        #expect(played == ["typing-runner"] && p.turns.count == 1)   // the model chose it; the words didn't
        s.permission = .askEveryTime
        p.replies = [reply]
        s.submit("play the typing runner game")
        await waitUntil { s.approval != nil }
        #expect(s.approval?.step == .play("typing-runner"))
        s.decline()
        await waitUntil { s.goal == nil }
        #expect(played.count == 1)
        s.permission = .pauseOnRisk
        await s.end(reason: nil)
    }

    /// Runs only with KUMORO_GAME_FRAMES=<folder of game screenshots>: prints what the runner sees in each.
    @Test func readsRealGameFrames() throws {
        guard let dir = ProcessInfo.processInfo.environment["KUMORO_GAME_FRAMES"] else { return }
        for name in try FileManager.default.contentsOfDirectory(atPath: dir).sorted() where name.hasSuffix(".png") {
            let image = try #require(NSImage(contentsOfFile: dir + "/" + name)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let runner = KumoroTypingRunner()
            let t = Date()
            let (floor, ahead) = KumoroFrame.reading(image) { f in (runner.findFloor(f), runner.scan(f)) }!
            let ms = Date().timeIntervalSince(t) * 1000
            if ProcessInfo.processInfo.environment["KUMORO_GAME_PROFILE"] != nil, let fl = floor {
                KumoroFrame.reading(image) { f in
                    for (label, y0, y1) in [("band", fl + 0.015, fl + 0.09), ("above", fl - 0.13, fl - 0.045)] {
                        let p = f.columnProfile(x0: 0.555, x1: 0.99, y0: y0, y1: y1, columns: 44)
                        print("  \(label) " + p.map { String(format: "%3.0f", $0) }.joined(separator: ""))
                    }
                    let col = (0..<40).map { i in f.meanLuma(x0: 0.40, x1: 0.46, y0: 0.45 + Double(i) * 0.01, y1: 0.46 + Double(i) * 0.01, step: 1) }
                    print("  floor col (0.45…0.85) " + col.map { String(format: "%3.0f", $0) }.joined(separator: ""))
                }
            }
            print("FRAME \(name): floor \(floor.map { String(format: "%.3f", $0) } ?? "-") ahead \(ahead.map { "\($0.kind) at \(String(format: "%.3f", $0.distance)) w \(String(format: "%.3f", $0.width))" } ?? "none") (\(String(format: "%.1f", ms)) ms)")
        }
    }
}

/// Runs only with KUMORO_REALTIME_BENCH=1: captures a patch of the main display at 60 fps for 3 s through the real
/// engine (no keys pressed, nothing kept) and prints the timing.
@Suite struct KumoroRealtimeBench {
    final class Scanner: KumoroRealtimeSkill {
        let name = "bench"
        var summary: String { "\(lines) text reads" }
        var lines = 0
        var lastRead = 0.0
        func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
            _ = KumoroTypingRunner().scan(frame)
            if now - lastRead > 0.07 { lastRead = now; return [.read(CGRect(x: 0.25, y: 0, width: 0.6, height: 0.45))] }
            return []
        }
        func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval) { self.lines += 1 }
    }

    @Test func engineTiming() async throws {
        guard ProcessInfo.processInfo.environment["KUMORO_REALTIME_BENCH"] != nil else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = try #require(content.displays.first)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let engine = KumoroRealtimeEngine(skill: Scanner())
        Task { try? await Task.sleep(for: .seconds(3)); engine.stop("bench done") }
        let why = await engine.run(display: display, region: CGRect(x: 100, y: 100, width: 1024, height: 572), filter: filter)
        print("REALTIME BENCH: \(why) — \(engine.statsLine); \(engine.skill.summary)")
    }
}
