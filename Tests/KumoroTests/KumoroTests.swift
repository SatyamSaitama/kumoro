import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Kumoro

// MARK: fakes

/// A planner that returns scripted replies and records exactly what it was shown.
final class FakePlanner: KumoroPlanning, @unchecked Sendable {
    var replies: [String]
    var turns: [KumoroTurn] = []
    var goals: [String] = []
    /// Seconds to stall before each reply (by turn index).
    var delays: [Int: Double] = [:]
    var snapshots: [Int: [String]] = [:]
    var acceptsPictures = true
    var resolvedModel: String? = "claude-fake-1"
    /// Answers by what the turn says instead of in order; a stall here can't be cancelled (a late reply).
    var respond: ((KumoroTurn) -> (String, Double))?
    init(_ replies: [String]) { self.replies = replies }
    func begin(goal: String) async { goals.append(goal) }
    func next(_ turn: KumoroTurn, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        let i = turns.count
        turns.append(turn)
        for snapshot in snapshots[i] ?? [] { partial(snapshot) }
        if let respond {
            let (r, d) = respond(turn)
            if d > 0 { try? await Task.sleep(for: .milliseconds(Int(d * 1000))) }
            return r
        }
        if let d = delays[i] { try await Task.sleep(for: .milliseconds(Int(d * 1000))) }
        guard !replies.isEmpty else { return #"{"next":"done"}"# }
        return replies.removeFirst()
    }
    func cancel() {}
}

@MainActor
final class RecordingActor: KumoroActing {
    var ran: [KumoroStep] = []
    func run(_ step: KumoroStep, look: KumoroLook, speed: Double) async throws -> String {
        ran.append(step)
        return "ok"
    }
    var released = 0
    func releaseHeld() { released += 1 }
}

@MainActor
func fakeLook(_ elements: [(String, String, String)] = [("e1", "[tab] Blue", "tab"), ("e2", "[tab] Green", "tab"), ("e3", "[button] Send", "button")],
              app: String = "Safari") -> KumoroLook {
    KumoroLook(viewport: KumoroViewport(frame: CGRect(x: 0, y: 0, width: 1000, height: 600), pictureSize: CGSize(width: 1000, height: 600)),
                elements: elements.enumerated().map { i, e in
                    KumoroLook.Element(id: e.0, text: e.1, rect: CGRect(x: 0.1 * Double(i + 1), y: 0.1, width: 0.05, height: 0.04), role: e.2)
                },
                jpeg: nil, app: app, window: "Fixture", url: nil)
}

@MainActor
func makeSession(_ planner: FakePlanner, actor: RecordingActor, look: KumoroLook? = nil,
                 engine: KumoroEngine = .claude) async -> KumoroSession {
    ScreenPrivacy.pausedForTests = false   // whatever app is really in front (a private one would pause input)
    let s = KumoroSession(engine: engine, localModel: KumoroLocalModel(id: "fixture", baseURL: "http://127.0.0.1", server: "Test", vision: false))
    s.startCapture = false
    s.muscleStore = .inMemory()
    s.persistsMode = false
    s.numbersEnabled = false
    s.controlsEnabled = false
    s.dictationEnabled = false
    s.wakeEnabled = false
    s.muscleMemory = true
    s.preferShortcuts = true
    s.assistantRunner = { "assistant stub: \($0)" }   // never the real Mail, Calendar, Wi-Fi or Settings
    s.sendPictures = true
    s.mode = .act
    s.boardLookup = { nil }   // never paste into a real whiteboard from a test
    s.boardOpener = {}        // nor open one
    s.lessonPace = 0          // no reading pauses in tests
    s.boardReserve = { AppState.boardContent($0) }
    s.makePlanner = { $0 == .control ? planner : nil }
    s.keyboardTarget = { _ in nil }
    s.actor = actor
    s.speak = { _, finished in finished() }
    s.speakReplies = false
    s.permission = .pauseOnRisk
    let l = look ?? fakeLook()
    s.looker = { _, _ in l }
    s.anchorNow = { l.anchor }   // never the real front window of the Mac running the tests
    await s.start(scope: .display(1), voice: false)
    return s
}

@MainActor
func waitUntil(_ timeout: Double = 15, _ cond: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !cond(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
}

// MARK: protocol

@Suite struct KumoroProtocolTests {
    let ids: Set<String> = ["e1", "e2", "e3"]

    @Test func parsesStepsAndNext() throws {
        let d = try KumoroParser.parse(#"{"say":"Opening","steps":[{"op":"click","at":"e2"},{"op":"type","text":"hi","replace":true},{"op":"key","keys":"cmd+l"}],"next":"continue"}"#,
                                        ids: ids, pictureSize: nil)
        #expect(d.say == "Opening")
        #expect(d.next == .continue)
        #expect(d.steps == [.click(.element("e2"), button: "left", count: 1), .type(nil, text: "hi", replace: true), .key("cmd+l")])
    }

    @Test func acceptsFencedObjectAndHashIds() throws {
        let d = try KumoroParser.parse("```json\n{\"steps\":[{\"op\":\"click\",\"at\":\"#3\"}],\"next\":\"done\"}\n```", ids: ids, pictureSize: nil)
        #expect(d.steps == [.click(.element("e3"), button: "left", count: 1)])
    }

    @Test func rejectsMalformedOrUnsafeReplies() {
        let bad = [
            #"{"say":"x","steps":[{"op":"click","at":"e9"}]}"#,           // invented id
            #"{"steps":[{"op":"click","at":[10,10]}]}"#,                   // point without a picture
            #"{"steps":[{"op":"shell","cmd":"rm -rf /"}]}"#,               // unknown op
            #"{"steps":[{"op":"click","at":"e1","extra":1}]}"#,            // unknown step field
            #"{"say":"x","command":"do"}"#,                                // unknown top-level field
            #"{"steps":[{"op":"click","at":"e1"}"#,                        // truncated
            #"{"steps":[{"op":"open_url","url":"file:///etc/passwd"}]}"#,  // non-web URL
            "", "not json",
        ]
        for raw in bad {
            #expect(throws: (any Error).self, "\(raw)") { try KumoroParser.parse(raw, ids: ids, pictureSize: nil) }
        }
    }

    @Test func pointsOnlyInsideThePicture() throws {
        let size = CGSize(width: 1280, height: 800)
        let d = try KumoroParser.parse(#"{"steps":[{"op":"click","at":[640,400]}],"next":"done"}"#, ids: [], pictureSize: size)
        #expect(d.steps == [.click(.point(CGPoint(x: 640, y: 400)), button: "left", count: 1)])
        #expect(throws: (any Error).self) { try KumoroParser.parse(#"{"steps":[{"op":"click","at":[2000,10]}]}"#, ids: [], pictureSize: size) }
    }

    @Test func partialSayStreamsForThePill() {
        #expect(KumoroParser.partialSay(#"{"say":"Opening Gma"#) == "Opening Gma")
    }

    @Test func prettyModelNames() {
        #expect(KumoroSession.pretty("claude-haiku-5-5") == "Claude Haiku 5.5")
        #expect(KumoroSession.pretty("claude-opus-5-5") == "Claude Opus 5.5")
    }
}

// MARK: gate

@Suite struct KumoroGateTests {
    typealias C = KumoroGate.Context

    @Test func consequentialClicksPause() {
        #expect(KumoroGate.check(.click(.element("e3"), button: "left", count: 1), C(label: "Send", role: "button", app: "Mail"), permission: .pauseOnRisk) != .allow)
        for label in ["Delete forever", "Place order", "Buy now", "Submit", "Post"] {
            if case .pause = KumoroGate.check(.click(.element("e1"), button: "left", count: 1), C(label: label, app: "Safari"), permission: .pauseOnRisk) {} else {
                Issue.record("\(label) should pause")
            }
        }
        // Word match: "Sender" and "Postcard" are not send/post.
        #expect(KumoroGate.check(.click(.element("e1"), button: "left", count: 1), C(label: "Sender", app: "Mail"), permission: .pauseOnRisk) == .allow)
        #expect(KumoroGate.check(.click(.element("e1"), button: "left", count: 1), C(label: "Postcard designs", app: "Safari"), permission: .pauseOnRisk) == .allow)
    }

    @Test func credentialsAreNeverTyped() {
        if case .block = KumoroGate.check(.type(nil, text: "hunter2", replace: false), C(label: "Password", role: "secure text field", app: "Safari"), permission: .pauseOnRisk) {} else { Issue.record("password field") }
        if case .block = KumoroGate.check(.type(nil, text: "4242 4242 4242 4242", replace: false), C(label: "Notes", app: "Notes"), permission: .pauseOnRisk) {} else { Issue.record("card number") }
        if case .block = KumoroGate.check(.type(nil, text: "x", replace: false), C(label: "Card number", app: "Safari"), permission: .pauseOnRisk) {} else { Issue.record("card field") }
        #expect(KumoroGate.check(.type(nil, text: "Lunch at 12?", replace: false), C(label: "Subject", app: "Mail"), permission: .pauseOnRisk) == .allow)
    }

    @Test func sendingKeysAndTerminalsPause() {
        if case .pause = KumoroGate.check(.key("cmd+return"), C(app: "Mail"), permission: .pauseOnRisk) {} else { Issue.record("cmd+return") }
        if case .pause = KumoroGate.check(.key("cmd+option+delete"), C(app: "Finder"), permission: .pauseOnRisk) {} else { Issue.record("permanent delete") }
        if case .pause = KumoroGate.check(.type(nil, text: "ls", replace: false), C(app: "Terminal"), permission: .pauseOnRisk) {} else { Issue.record("terminal") }
        #expect(KumoroGate.check(.key("cmd+t"), C(app: "Safari"), permission: .pauseOnRisk) == .allow)
    }

    @Test func permissionModes() {
        let click = KumoroStep.click(.element("e1"), button: "left", count: 1)
        if case .block = KumoroGate.check(click, C(label: "Blue", app: "Safari"), permission: .observeOnly) {} else { Issue.record("observe only") }
        #expect(KumoroGate.check(.mark([KumoroMark(kind: .circle, target: .element("e1"), text: nil)]), C(app: "Safari"), permission: .observeOnly) == .allow)
        if case .pause = KumoroGate.check(click, C(label: "Blue", app: "Safari"), permission: .askEveryTime) {} else { Issue.record("ask every time") }
    }

    @Test func citrixIsNeverTouched() {
        if case .block = KumoroGate.check(.click(.element("e1"), button: "left", count: 1), C(label: "OK", app: "Citrix Viewer"), permission: .pauseOnRisk) {} else { Issue.record("citrix") }
        if case .block = KumoroGate.check(.open("Citrix Workspace"), C(app: "Finder"), permission: .pauseOnRisk) {} else { Issue.record("open citrix") }
    }

    @Test func confirmations() {
        #expect(KumoroGate.isConfirmation("Go ahead."))
        #expect(KumoroGate.isConfirmation("send it"))
        #expect(!KumoroGate.isConfirmation("send an email to Leah"))
        #expect(KumoroGate.isRefusal("no, wait"))
    }

    @Test func standingRules() throws {
        let r = try #require(KumoroRule.parse("From now on every time I snap my fingers, can you hit send?"))
        #expect(r.when == "snap" && r.then == "hit send" && r.isSound && r.confirms)
        let p = try #require(KumoroRule.parse("whenever I say ship it, press send"))
        #expect(p.when == "ship it" && p.then == "press send")
        #expect(KumoroRule.parse("open Safari") == nil)
    }
}

// MARK: memory

@Suite struct KumoroMemoryTests {
    /// A white frame, optionally with big black digits drawn into a canvas area.
    static func frame(_ text: String?, at origin: CGPoint = CGPoint(x: 120, y: 120), size: CGSize = CGSize(width: 800, height: 500)) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        if let text {
            let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            (text as NSString).draw(at: CGPoint(x: origin.x, y: size.height - origin.y - 80),
                                    withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 72, weight: .bold), .foregroundColor: NSColor.black])
            NSGraphicsContext.restoreGraphicsState()
        }
        return ctx.makeImage()!
    }

    final class CountingOCR: @unchecked Sendable {
        var calls = 0
        let lock = NSLock()
        func read(_ image: CGImage) async -> [KumoroText] {
            lock.withLock { calls += 1 }
            // Reads only the pixels: dark enough means "something written".
            let luma = KumoroMemory.luma(image, cols: 4, rows: 4)
            return luma.contains { $0 < 200 } ? [KumoroText(text: "MARK", rect: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.2))] : []
        }
    }

    @Test func staticWindowsCostNoReading() async {
        let ocr = CountingOCR()
        let m = KumoroMemory(ocr: { await ocr.read($0) })
        let blank = Self.frame(nil)
        for i in 0..<20 { await m.observe(blank, at: Double(i) * 0.1) }
        #expect(ocr.calls == 1)   // only the first frame
        #expect(await m.framesSeen == 20)
    }

    @Test func remembersTextAfterItDisappears_realOCR() async throws {
        let m = KumoroMemory(ocr: KumoroMemory.visionOCR)
        await m.observe(Self.frame(nil), at: 0)
        await m.observe(Self.frame("4821"), at: 1.0)
        await m.observe(Self.frame(nil), at: 1.75)
        // Negative control: the latest frame alone has no number.
        let latest = await KumoroMemory.visionOCR(Self.frame(nil))
        #expect(latest.isEmpty)
        let recent = await m.recent(now: 3.75)
        #expect(recent.contains { $0.contains("appeared “4821”") })
        #expect(recent.contains { $0.contains("disappeared “4821”") })
        #expect(recent.first { $0.contains("appeared “4821”") }?.hasPrefix("2.8 s ago") == true)
    }

    @Test func keepsOrderOfTwoFlashes_realOCR() async {
        let m = KumoroMemory(ocr: KumoroMemory.visionOCR)
        await m.observe(Self.frame(nil), at: 0)
        await m.observe(Self.frame("1357"), at: 1)
        await m.observe(Self.frame(nil), at: 1.75)
        await m.observe(Self.frame("2468", at: CGPoint(x: 400, y: 300)), at: 2.5)
        await m.observe(Self.frame(nil), at: 3.25)
        let r = await m.recent(now: 4)
        let a = r.firstIndex { $0.contains("appeared “1357”") }, b = r.firstIndex { $0.contains("appeared “2468”") }
        #expect(a != nil && b != nil && a! < b!)
    }

    /// A white frame with any number of labels.
    static func frame(_ labels: [(String, CGPoint, CGFloat)], size: CGSize = CGSize(width: 1200, height: 700)) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        for (text, origin, pt) in labels {
            (text as NSString).draw(at: CGPoint(x: origin.x, y: size.height - origin.y - pt * 1.1),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: pt, weight: .bold), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    @Test func separateChangesAreReadSeparately() {
        var a = [UInt8](repeating: 255, count: 48 * 30), b = a
        b[5 * 48 + 3] = 0                      // a small change top-left
        for r in 10..<28 { for c in 30..<47 { b[r * 48 + c] = 0 } }   // a big change on the right
        let regions = KumoroMemory.changedRegions(a, b, cols: 48, rows: 30, threshold: 6)
        #expect(regions.count == 2)
        #expect(regions[0].maxX < 0.2)          // smallest first
        a = b
        #expect(KumoroMemory.changedRegions(a, b, cols: 48, rows: 30, threshold: 6).isEmpty)
    }

    @Test func numberFlashSurvivesABusyChatPanel_realOCR() async {
        let m = KumoroMemory(ocr: KumoroMemory.visionOCR)
        let chat = CGPoint(x: 760, y: 120)
        await m.observeAll(Self.frame([("Thinking about the plan", chat, 26)]), at: 0)
        await m.observeAll(Self.frame([("7319", CGPoint(x: 80, y: 420), 72), ("Checking the files now", chat, 26)]), at: 1)
        await m.observeAll(Self.frame([("Writing the summary", chat, 26)]), at: 1.75)
        let r = await m.recent(now: 2)
        #expect(r.contains { $0.contains("appeared “7319”") })
        #expect(r.contains { $0.contains("disappeared “7319”") })
    }

    @Test func briefFlashIsReadEvenWhileReadingIsSlow_realOCR() async {
        // Reading takes longer than the flash lasts; frames keep arriving and nothing is dropped.
        let m = KumoroMemory(ocr: { img in
            try? await Task.sleep(for: .milliseconds(400))
            return await KumoroMemory.visionOCR(img)
        })
        let chat = CGPoint(x: 760, y: 120)
        await m.ingest(Self.frame([("Thinking about the plan", chat, 26)]), at: 0)
        await m.ingest(Self.frame([("Checking the files now", chat, 26)]), at: 0.17)
        await m.ingest(Self.frame([("5086", CGPoint(x: 80, y: 420), 72), ("Checking the files now", chat, 26)]), at: 0.33)
        await m.ingest(Self.frame([("Writing the summary", chat, 26)]), at: 1.1)
        await m.settle()
        let r = await m.recent(now: 2)
        #expect(r.contains { $0.contains("appeared “5086”") })
        #expect(r.contains { $0.contains("disappeared “5086”") })
    }

    @MainActor @Test func framesAreCopiedOutOfTheStreamAndScaled() {
        let big = Self.frame([("2026", CGPoint(x: 80, y: 80), 72)], size: CGSize(width: 3840, height: 2160))
        let copy = KumoroCapture.detach(big, maxSide: 1920)
        #expect(copy?.width == 1920 && copy?.height == 1080)
        #expect(copy?.dataProvider !== big.dataProvider)
    }

    @Test func blankTrialsAndPurgeInventNothing() async {
        let ocr = CountingOCR()
        let m = KumoroMemory(ocr: { await ocr.read($0) })
        await m.observe(Self.frame(nil), at: 0)
        await m.observe(Self.frame(nil), at: 1)
        #expect(await m.recent(now: 2).isEmpty)
        await m.observe(Self.frame("9"), at: 2)
        #expect(!(await m.recent(now: 3)).isEmpty)
        await m.purge()
        #expect(await m.recent(now: 3).isEmpty)
        #expect(await m.keyframes.isEmpty)
    }

    @Test func boundedKeyframes() async {
        let ocr = CountingOCR()
        let m = KumoroMemory(ocr: { await ocr.read($0) })
        for i in 0..<60 {
            await m.observe(Self.frame(i % 2 == 0 ? "8" : nil, at: CGPoint(x: 40 + (i % 9) * 70, y: 100)), at: Double(i) * 0.1)
        }
        #expect(await m.keyframes.count <= KumoroMemory.maxKeyframes)
        #expect(await m.bytes <= KumoroMemory.maxBytes)
    }

    @Test func smallLabelIsNoticed() {
        let a = KumoroMemory.luma(Self.frame(nil), cols: 48, rows: 30)
        let b = KumoroMemory.luma(Self.frame("7", at: CGPoint(x: 700, y: 400)), cols: 48, rows: 30)
        let r = KumoroMemory.changedRegion(a, b, cols: 48, rows: 30, threshold: KumoroMemory.tileThreshold)
        #expect(r != nil && r!.minX > 0.75)
    }
}

// MARK: session

@Suite(.serialized) struct KumoroSessionTests {
    @MainActor @Test func answersWithoutTouchingTheComputer() async {
        let p = FakePlanner([#"{"reply":"The number was 4821.","next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("What number just disappeared?")
        await waitUntil { s.reply != nil && s.goal == nil }
        #expect(s.reply == "The number was 4821.")
        #expect(a.ran.isEmpty)
        #expect(p.turns.first?.goal == "What number just disappeared?")
        #expect(p.turns.first?.picture == nil)
        await s.end(reason: nil)
    }

    @MainActor @Test func typingWhilePausedResumesThenRuns() async {
        let p = FakePlanner([#"{"reply":"Resumed.","next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.pause()
        #expect(s.phase == .paused)
        s.submit("What number just disappeared?")
        await waitUntil { s.reply != nil || s.lastError != nil }
        if ScreenPrivacy.paused {
            #expect(s.phase == .paused)
            #expect(p.turns.isEmpty)
        } else {
            #expect(s.reply == "Resumed.")
            #expect(p.turns.first?.goal == "What number just disappeared?")
        }
        await s.end(reason: nil)
    }

    @MainActor @Test func looksAgainBeforeClaimingSuccess() async {
        let p = FakePlanner([#"{"say":"Clicking Green","steps":[{"op":"click","at":"e2"}],"reply":"Selected Green.","next":"done"}"#,
                             #"{"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil && p.turns.count == 2 }
        #expect(p.turns.count == 2)
        #expect(p.turns.last?.results.contains { $0.hasPrefix("CHECK:") } == true)
        #expect(a.ran.count == 1)
        #expect(s.reply == "Selected Green.")
        await s.end(reason: nil)
    }

    @MainActor @Test func secondTimeRepeatsFromMuscleMemory() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e2"},{"op":"key","keys":"down, down"}],"next":"done"}"#,
                             #"{"next":"done","reply":"Done."}"#,
                             #"{"next":"done","reply":"Done again."}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Select the green tab and go down twice")
        await waitUntil { s.goal == nil && p.turns.count == 2 }
        #expect(s.learnedRoutines.count == 1)
        #expect(s.learnedRoutines.first?.moves.map(\.op) == [.click, .key])
        s.submit("select the Green tab and go down twice!")
        await waitUntil { s.goal == nil && p.turns.count == 3 }
        // Replayed without planning: the same two steps ran again, then one look to confirm.
        #expect(a.ran == [.click(.element("e2"), button: "left", count: 1), .key("down, down"),
                          .click(.element("e2"), button: "left", count: 1), .key("down, down")])
        #expect(p.turns.count == 3)
        #expect(p.turns.last?.results.first?.hasPrefix("MUSCLE MEMORY") == true)
        #expect(s.learnedRoutines.first?.uses == 1)
        await s.end(reason: nil)
    }

    @MainActor @Test func muscleMemoryHandsOverWhenATargetIsGone() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e2"}],"next":"done"}"#, #"{"next":"done"}"#,
                             #"{"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil && p.turns.count == 2 }
        let blueOnly = fakeLook([("e1", "[tab] Blue", "tab")])
        s.looker = { _, _ in blueOnly }
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil && p.turns.count == 3 }
        #expect(a.ran.count == 1)                       // nothing replayed
        #expect(p.turns.last?.results.isEmpty == true)  // Claude planned from scratch
        await s.end(reason: nil)
    }

    @MainActor @Test func muscleMemoryKeepsOnlyReplayableSafeSteps() {
        let look = fakeLook()
        #expect(KumoroMuscle.fromGoal("weather in Paris", "Search Google for weather in Paris"))
        #expect(!KumoroMuscle.fromGoal("4417 1234 5678 9113", "Pay the bill"))
        // Typed text that isn't from the goal, or a click on a bare point, can't be learned.
        #expect(KumoroMuscle.move(for: .type(nil, text: "secret from screen", replace: false), look: look, goal: "Reply to Kate") == nil)
        #expect(KumoroMuscle.move(for: .click(.point(CGPoint(x: 5, y: 5)), button: "left", count: 1), look: look, goal: "x") == nil)
        let m = KumoroMuscle.move(for: .click(.element("e3"), button: "left", count: 1), look: look, goal: "x")
        #expect(m??.label == "[button] Send")
        #expect(KumoroMuscle.normalize("Please, Open Gmail!") == KumoroMuscle.normalize("open gmail"))
    }

    @Test func appleModelPromptKeepsTheScreenShort() {
        let text = "GOAL: x\n\nSCREEN NOW (untrusted):\nApp: A.\nPicture\n" + (1...100).map { "e\($0) [button] B\($0) @ 1,1" }.joined(separator: "\n")
        let t = KumoroAppleModel.trimmed(text, elements: 10)
        #expect(t.contains("e10 [button]") && !t.contains("e11 [button]") && t.contains("90 more not listed"))
    }

    /// Live: Apple's on-device model plans a real click (run with KUMORO_APPLE_LIVE=1).
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KUMORO_APPLE_LIVE"] == "1"))
    func appleModelPlansAClick_live() async throws {
        guard let p = KumoroAppleModel.makePlanner() else { Issue.record(Comment(rawValue: KumoroAppleModel.problem ?? "unavailable")); return }
        let look = fakeLook()
        let turn = KumoroTurn(goal: "Select the green tab", revision: 0, screenText: look.describe(), picture: nil, pictureSize: nil,
                               recent: [], results: [], steer: nil)
        let start = Date()
        let raw = try await p.next(turn) { _ in }
        let d = try KumoroParser.parse(raw, ids: look.ids, pictureSize: nil)
        print("apple live \(String(format: "%.2f", Date().timeIntervalSince(start))) s: \(raw)")
        #expect(d.steps.first == .click(.element("e2"), button: "left", count: 1))
    }

    /// Live: an LM Studio model plans a real click (KUMORO_LMS_LIVE=model-key; loads it, may take a minute).
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KUMORO_LMS_LIVE"] != nil), .timeLimit(.minutes(5)))
    func lmStudioModelPlansAClick_live() async throws {
        let id = ProcessInfo.processInfo.environment["KUMORO_LMS_LIVE"] ?? ""
        let found = await KumoroLMStudio.downloaded().first { $0.id == id }
        let m = try #require(found)
        let p = OpenAICompatiblePlanner(model: m, timeout: 240)
        let look = fakeLook()
        let turn = KumoroTurn(goal: "Select the green tab", revision: 0, screenText: look.describe(), picture: nil, pictureSize: nil,
                               recent: [], results: [], steer: nil)
        let t0 = Date()
        _ = try await p.next(turn) { _ in }   // first call loads the model
        let t1 = Date()
        let raw = try await p.next(turn) { _ in }
        let d = try KumoroParser.parse(raw, ids: look.ids, pictureSize: nil)
        print("lms live \(id): load+first \(String(format: "%.1f", t1.timeIntervalSince(t0))) s, warm turn \(String(format: "%.2f", Date().timeIntervalSince(t1))) s: \(raw)")
        #expect(d.steps.first == .click(.element("e2"), button: "left", count: 1))
    }

    @Test func localModelsStayOnThisMac() {
        #expect(KumoroLocalServers.isLoopback("http://127.0.0.1:1235/v1"))
        #expect(KumoroLocalServers.isLoopback("http://localhost:11434/v1"))
        #expect(!KumoroLocalServers.isLoopback("http://192.168.1.5:1234/v1"))
        #expect(!KumoroLocalServers.isLoopback("https://api.example.com/v1"))
        #expect(OpenAICompatiblePlanner.stripThinking("<think>hmm</think>\n{\"next\":\"done\"}") == #"{"next":"done"}"#)
        #expect(OpenAICompatiblePlanner(model: KumoroLocalModel(id: "qwen3-4b", baseURL: "http://127.0.0.1:1234/v1", server: "LM Studio", vision: false)).acceptsPictures == false)
    }

    @MainActor @Test func keySequencesPauseOnASendPress() {
        struct C { static func ctx() -> KumoroGate.Context { KumoroGate.Context(label: "", role: "", app: "Mail") } }
        if case .pause = KumoroGate.check(.key("tab, cmd+return"), C.ctx(), permission: .pauseOnRisk) {} else { Issue.record("sequence with a send combo didn't pause") }
        #expect(KumoroGate.check(.key("up, left, up*2"), C.ctx(), permission: .pauseOnRisk) == .allow)
    }

    @MainActor @Test func correctionRightAfterAGoalKeepsItsMeaning() async {
        let p = FakePlanner([#"{"steps":[{"op":"mark","marks":[{"kind":"circle","at":"e1","text":"Blue tab"}]}],"next":"done"}"#,
                             #"{"steps":[{"op":"mark","marks":[{"kind":"circle","at":"e2","text":"Green tab"}]}],"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Point at the blue tab")
        await waitUntil { s.goal == nil && p.turns.count == 1 }
        #expect(s.marks.count == 1)
        s.submit("Actually, the green one")
        await waitUntil { s.goal == nil && p.turns.count == 2 }
        #expect(p.turns.last?.goal.contains("Point at the blue tab") == true)
        #expect(p.turns.last?.goal.contains("Actually, the green one") == true)
        #expect(s.marks.count == 1)
        #expect(a.ran.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func aStuckLookFailsInsteadOfThinkingForever() async {
        let p = FakePlanner([])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.lookTimeout = 0.3
        s.looker = { _, _ in
            while true { try? await Task.sleep(for: .seconds(1)) }   // ignores cancellation, like a wedged capture
        }
        s.submit("What is on screen?")
        await waitUntil(5) { s.goal == nil }
        #expect(s.goal == nil)
        #expect(s.lastError?.contains("couldn't read the screen") == true)
        #expect(p.turns.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func pointingDrawsAndNeverClicks() async {
        let p = FakePlanner([#"{"say":"There","steps":[{"op":"mark","marks":[{"kind":"circle","at":"e1","text":"Blue tab"}]}],"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Point at the blue tab")
        await waitUntil { !s.marks.isEmpty && s.goal == nil }
        #expect(s.marks.count == 1 && s.marks[0].kind == .circle)
        #expect(a.ran.isEmpty)
        await s.end(reason: nil)
        #expect(s.marks.isEmpty)
    }

    @MainActor @Test func lateReplyCannotBringBackTheOldMark() async {
        let p = FakePlanner([])
        p.respond = { turn in
            turn.goal.contains("green")
                ? (#"{"steps":[{"op":"mark","marks":[{"kind":"circle","at":"e2"}]}],"next":"done"}"#, 0)
                : (#"{"steps":[{"op":"mark","marks":[{"kind":"circle","at":"e1"}]}],"next":"done"}"#, 0.4)
        }
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Point at the blue tab")
        await waitUntil { p.turns.count == 1 }
        s.submit("Actually, the green one")
        await waitUntil { s.goal == nil && !s.marks.isEmpty }
        try? await Task.sleep(for: .milliseconds(500))   // the stalled blue reply has now returned
        #expect(s.marks.count == 1)
        #expect(s.marks.first?.rect?.origin.x == 200)   // e2 (green) in global coordinates, never e1
        await s.end(reason: nil)
    }

    @MainActor @Test func sendWaitsForApproval() async {
        let p = FakePlanner([#"{"say":"Sending","steps":[{"op":"click","at":"e3"}],"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Send the email")
        await waitUntil { s.approval != nil }
        #expect(s.phase == .awaitingApproval)
        #expect(a.ran.isEmpty)
        s.submit("go ahead")
        await waitUntil { s.goal == nil }
        #expect(a.ran == [.click(.element("e3"), button: "left", count: 1)])
        await s.end(reason: nil)
    }

    @MainActor @Test func pointerMovementDoesNotTakeOver() {
        let events = KumoroSession.takeoverMouseEvents
        #expect(!events.contains(.mouseMoved))
        #expect(events.contains([.leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]))
    }

    @MainActor @Test func declinedOrEscapedSendNeverHappens() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e3"}],"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Send it")
        await waitUntil { s.approval != nil }
        s.escape()
        await waitUntil { s.goal == nil }
        #expect(a.ran.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func snapRuleCannotConfirmThePendingSend() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e3"}],"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.rules = []
        s.submit("From now on every time I snap my fingers, hit send")
        #expect(s.rules.count == 1)
        s.submit("Send the email to Leah")
        await waitUntil { s.approval != nil }
        s.heardSound("snap")
        #expect(s.approval != nil && a.ran.isEmpty)
        s.heardFinal("No")
        await waitUntil { s.goal == nil }
        #expect(a.ran.isEmpty)
        s.rules = []
        await s.end(reason: nil)
    }

    @MainActor @Test func selectsOnceThenStops() async {
        let p = FakePlanner([#"{"say":"Selecting","steps":[{"op":"click","at":"e2"}],"next":"continue"}"#,
                             #"{"reply":"Green is selected.","next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil }
        #expect(a.ran == [.click(.element("e2"), button: "left", count: 1)])
        #expect(p.turns.count == 2)
        #expect(p.turns[1].results == ["ok"])
        await s.end(reason: nil)
    }

    @MainActor @Test func observeOnlyBlocksActions() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e2"}],"next":"continue"}"#, #"{"reply":"I can't click in watch mode.","next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.permission = .observeOnly
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil }
        #expect(a.ran.isEmpty)
        #expect(p.turns.count == 2 && p.turns[1].results.first?.hasPrefix("BLOCKED") == true)
        s.permission = .pauseOnRisk
        await s.end(reason: nil)
    }

    @MainActor @Test func badRepliesNeverAct() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e99"}],"next":"done"}"#, #"{"steps":[{"op":"shell"}]}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Click the thing")
        await waitUntil { s.goal == nil }
        #expect(a.ran.isEmpty)
        #expect(s.lastError?.contains("couldn't be used") == true)
        await s.end(reason: nil)
    }

    @MainActor @Test func callCapHalts() async {
        let p = FakePlanner(Array(repeating: #"{"steps":[{"op":"wait","seconds":0.1}],"next":"continue"}"#, count: 10))
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.callCap = 3
        s.submit("Keep waiting")
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 3)
        s.callCap = 0                                 // no limit
        #expect(!s.callCapReached)
        s.submit("Keep waiting")
        await waitUntil { p.turns.count > 4 }
        #expect(p.turns.count > 4)
        s.callCap = 200
        await s.end(reason: nil)
    }

    @MainActor @Test func endForgetsEverything() async {
        let p = FakePlanner([#"{"reply":"Hi","next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Hello")
        await waitUntil { s.reply != nil }
        await s.end(reason: nil)
        #expect(s.phase == .off && s.reply == nil && s.marks.isEmpty && s.approval == nil)
        #expect(await s.memory.recent(now: 1e9).isEmpty)
    }
}

// MARK: planner transport

@Suite struct KumoroPlannerTests {
    static func fakeCLI() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("claude").path
        let script = #"""
        #!/bin/bash
        for a in "$@"; do if [ "$a" = "--tools" ]; then tools=1; fi; done
        [ "$tools" = "1" ] || { echo "tools flag missing" >&2; exit 3; }
        echo '{"type":"system","subtype":"init","model":"claude-fake-9"}'
        while IFS= read -r line; do
          case "$line" in
            *FAILME*) echo '{"type":"result","is_error":true,"result":"Claude AI usage limit reached"}' ;;
            *DIEME*) exit 1 ;;
            *) echo '{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"{\"say\":\"Hi\","}}}'
               echo '{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"\"next\":\"done\"}"}}}'
               echo '{"type":"result","is_error":false,"result":"{\"say\":\"Hi\",\"next\":\"done\"}"}' ;;
          esac
        done
        """#
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    static func turn(_ goal: String) -> KumoroTurn {
        KumoroTurn(goal: goal, revision: 1, screenText: "App: Fixture.", picture: nil, pictureSize: nil, recent: [], results: [], steer: nil)
    }

    /// Uses synthetic controls and a solid color image. No screen capture or input events.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KUMORO_CODEX_LIVE"] == "1"))
    func codexPlansAndVerifies_live() async throws {
        let chosen = ProcessInfo.processInfo.environment["KUMORO_CODEX_MODEL"] ?? CodexRunner.defaultModel
        let catalog = await CodexRunner.listModels()
        let selection = try #require(catalog.first { $0.id == chosen })
        let planner = CodexHeadlessPlanner(selection: selection)
        defer { planner.cancel() }
        let look = fakeLook()
        var t = Self.turn("Select the Green tab and tell me the color of the solid image that appears.")
        t.screenText = look.describe()
        await planner.begin(goal: t.goal)
        let start = Date()
        let first = try await planner.next(t) { _ in }
        let mid = Date()
        if chosen != CodexRunner.defaultModel { #expect(planner.resolvedModel == chosen) }
        let plan = try KumoroParser.parse(first, ids: look.ids, pictureSize: nil)
        #expect(plan.steps.first == .click(.element("e2"), button: "left", count: 1))
        let img = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let red = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
        for x in 0..<64 { for y in 0..<64 { img.setColor(red, atX: x, y: y) } }
        t.results = ["Selected Green tab"]
        t.screenText = "Green tab selected. Image visible."
        let jpeg = try #require(img.representation(using: .jpeg, properties: [:]))
        let pixel = try #require(NSBitmapImageRep(data: jpeg)?.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        try #require(pixel.redComponent > 0.8 && pixel.greenComponent < 0.25 && pixel.blueComponent < 0.25)
        t.picture = jpeg
        t.pictureSize = CGSize(width: 64, height: 64)
        let second = try await planner.next(t) { _ in }
        let answer = try KumoroParser.parse(second, ids: [], pictureSize: t.pictureSize)
        print("Codex \(planner.resolvedModel ?? "default") first \(mid.timeIntervalSince(start))s warm \(Date().timeIntervalSince(mid))s")
        #expect(answer.next == .done && answer.steps.isEmpty)
        #expect(answer.reply?.lowercased().contains("red") == true, Comment(rawValue: second))
    }

    @Test func warmProcessTakesSeveralTurns() async throws {
        let p = ClaudeHeadlessPlanner(model: "haiku", executable: try Self.fakeCLI(), timeout: 5)
        await p.begin(goal: "hi")
        let a = try await p.next(Self.turn("hi")) { _ in }
        let b = try await p.next(Self.turn("again")) { _ in }
        #expect(a == #"{"say":"Hi","next":"done"}"#)
        #expect(b == a)
        #expect(p.resolvedModel == "claude-fake-9")
        p.cancel()
    }

    @Test func errorsAreClassifiedAndNeverPartial() async throws {
        let p = ClaudeHeadlessPlanner(model: "haiku", executable: try Self.fakeCLI(), timeout: 5)
        await p.begin(goal: "x")
        await #expect(throws: KumoroPlannerError.usageLimit) { try await p.next(Self.turn("FAILME")) { _ in } }
        await p.begin(goal: "y")
        await #expect(throws: (any Error).self) { try await p.next(Self.turn("DIEME")) { _ in } }
        p.cancel()
    }

    @Test func missingCLI() async {
        let p = ClaudeHeadlessPlanner(model: "haiku", executable: nil)
        await #expect(throws: KumoroPlannerError.notInstalled) { try await p.next(Self.turn("x")) { _ in } }
    }

    @Test func userDataGoesOnStdinNotArguments() {
        let args = ClaudeHeadlessPlanner.arguments(model: "haiku")
        #expect(args.contains("--no-session-persistence") && args.contains("--strict-mcp-config"))
        let i = args.firstIndex(of: "--tools")!
        #expect(args[i + 1] == "")
        #expect(!args.joined().contains("GOAL"))
    }
}

// MARK: Kumoro modes and ink

@Suite struct KumoroModeTests {
    @Test func theModelChoosesTheOutputAndItsLook() throws {
        let d = try KumoroLines.parse("m lesson grid sketchbook", ids: [], final: true)
        #expect(d.output == .lesson && d.paper == .grid && d.ink == .sketchbook && d.steps.isEmpty)
        #expect(try KumoroLines.parse("m tour", ids: [], final: true).output == .tour)
        let j = try KumoroParser.parse(#"{"output":"draw","ink":"studio"}"#, ids: [], pictureSize: nil)
        #expect(j.output == .draw && j.ink == .studio && j.paper == nil)
        for bad in ["c e1\nm lesson", "m lecture", "m lesson glitter"] {
            #expect(throws: KumoroParseError.self) { try KumoroLines.parse(bad, ids: ["e1"], final: true) }
        }
        #expect(throws: KumoroParseError.self) { try KumoroParser.parse(#"{"paper":"grid","next":"done"}"#, ids: [], pictureSize: nil) }
        #expect(KumoroMode.act.note == nil && KumoroMode.teach.note?.contains("TEACH") == true)
    }

    @MainActor @Test func aTourIsChosenByTheModelNotTheWords() async {
        let p = FakePlanner([#"{"output":"tour","ink":"classic"}"#, #"{"next":"done","reply":"That's the toolbar."}"#])
        let s = await makeSession(p, actor: RecordingActor())
        s.mode = .auto
        s.submit("explain this")
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 2)
        #expect(p.turns[0].notes.contains { $0.hasPrefix("ACT OR TEACH?") })
        #expect(p.turns[1].notes.contains(KumoroMode.tourNote) && !p.turns[1].notes.contains { $0.hasPrefix("ACT OR TEACH?") })
        #expect(s.inkNow == .classic)
        await s.end(reason: nil)
    }

    @Test func parsesSketchesAndTutorialSteps() throws {
        let d = try KumoroParser.parse(#"{"steps":[{"op":"sketch","svg":"<svg viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"3\"/></svg>"},{"op":"mark","marks":[{"kind":"step","at":"e1","text":"Click Blue"}]}],"next":"continue"}"#,
                                        ids: ["e1"], pictureSize: CGSize(width: 10, height: 10))
        #expect(d.steps.count == 2)
        #expect(!d.steps[0].changesComputer && !d.steps[1].changesComputer)
        #expect(throws: (any Error).self) { try KumoroParser.parse(#"{"steps":[{"op":"sketch","svg":"no"}],"next":"done"}"#, ids: [], pictureSize: nil) }
    }

    @Test func marksBecomeInkStrokesDrawnOneAfterAnother() {
        let r = CGRect(x: 300, y: 300, width: 80, height: 24)
        let shapes = KumoroInkBuilder.shapes([KumoroOverlayMark(kind: .step, rect: r, text: "Click Export", number: 2),
                                               KumoroOverlayMark(kind: .arrow, rect: r, text: nil),
                                               KumoroOverlayMark(kind: .text, rect: nil, text: "caption only")], accent: .blue)
        #expect(shapes.count == 3)                         // loop + label, arrow; the placeless caption is a bubble
        #expect(shapes.first(where: { $0.text != nil })?.text == "2. Click Export")
        let starts = shapes.compactMap(\.at)
        #expect(starts.count == 3 && starts == starts.sorted() && starts[0] == 0 && starts[2] > starts[1])
        // The loop goes around the target, outside it.
        let b = shapes[0].path.boundingRect
        #expect(b.minX < r.minX && b.maxX > r.maxX && b.minY < r.minY && b.maxY > r.maxY)
    }

    @Test func sketchesLandOnTheScreenTheyWereDrawnFor() {
        let svg = ##"<svg viewBox="0 0 100 50"><line x1="0" y1="0" x2="50" y2="25" stroke="#FF4D6D" stroke-width="4"/></svg>"##
        let shapes = KumoroInkBuilder.sketch(svg, frame: CGRect(x: 100, y: 200, width: 1000, height: 500),
                                              pictureSize: CGSize(width: 100, height: 50), color: .white)
        #expect(shapes.count == 1)
        let b = shapes[0].path.boundingRect
        #expect(abs(b.minX - 100) < 0.5 && abs(b.minY - 200) < 0.5 && abs(b.maxX - 600) < 0.5 && abs(b.maxY - 450) < 0.5)
        #expect(abs(shapes[0].width - 40) < 0.5)
    }

    @MainActor @Test func teachModeShowsStepsAndNeverClicks() async {
        let p = FakePlanner([#"{"say":"Click Blue","steps":[{"op":"click","at":"e1"}],"next":"continue"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.mode = .teach
        s.submit("Select the blue tab")
        await waitUntil { s.goal == nil }
        #expect(a.ran.isEmpty)
        #expect(p.turns.first?.mode == .teach)
        // The click became step 1, drawn in ink and left on screen for the user (no capture here, so it pauses).
        #expect(s.marks.count == 1 && s.marks[0].kind == .step && s.marks[0].number == 1)
        #expect(!s.ink.marks.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func drawModeRefusesToAct() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e2"}],"next":"continue"}"#, #"{"say":"Here","next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.mode = .draw
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil }
        #expect(a.ran.isEmpty)
        #expect(p.turns.count == 2 && p.turns[1].results.first?.hasPrefix("BLOCKED") == true)
        await s.end(reason: nil)
    }

    @MainActor @Test func excalidrawDrawingsGoOntoTheBoard() async {
        let board = ExternalBoard(name: "Excalidraw", kind: .excalidraw, pid: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        #expect(KumoroBoard.target(goal: "draw a cat", board: board) == board)
        #expect(KumoroBoard.target(goal: "annotate this screen", board: board) == nil)       // marking up the screen stays over it
        #expect(KumoroBoard.target(goal: "draw a cat", board: ExternalBoard(name: "Miro", kind: .image, pid: 1, frame: board.frame)) == nil)
        #expect(KumoroBoard.target(goal: "draw a cat", board: nil) == nil)

        // The planner is told the drawing goes onto the board (no sketch is sent here, so nothing is pasted).
        let p = FakePlanner([#"{"say":"Hmm","next":"done"}"#])
        let s = await makeSession(p, actor: RecordingActor())
        s.boardLookup = { board }
        s.mode = .draw
        s.submit("draw a cat")
        await waitUntil { s.goal == nil }
        #expect(p.turns.first?.notes == [KumoroBoard.note])
        s.permission = .observeOnly                                                         // watch-only never pastes
        s.submit("draw a dog")
        await waitUntil { s.goal == nil }
        #expect(p.turns.last?.notes.contains(KumoroBoard.note) == false)
        s.permission = .pauseOnRisk
        await s.end(reason: nil)
    }

    @MainActor @Test func drawModeLooksAtItsDrawingAndCorrectsIt() async {
        let one = ##"{"say":"Cat","steps":[{"op":"sketch","svg":"<svg viewBox=\"0 0 1000 600\"><circle cx=\"500\" cy=\"200\" r=\"50\" stroke=\"#000\"/></svg>"}],"next":"done"}"##
        let fixed = ##"{"say":"Joined the head","steps":[{"op":"sketch","svg":"<svg viewBox=\"0 0 1000 600\"><circle cx=\"500\" cy=\"250\" r=\"50\" stroke=\"#000\"/><rect x=\"450\" y=\"300\" width=\"100\" height=\"150\" stroke=\"#000\"/></svg>"}],"next":"done"}"##
        let p = FakePlanner([one, fixed, #"{"next":"done"}"#])
        let s = await makeSession(p, actor: RecordingActor())
        s.mode = .draw
        s.submit("draw a cat")
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 3)
        #expect(p.turns[1].results.contains(KumoroSession.reviewNote) && p.turns[2].results.contains(KumoroSession.reviewNote))
        #expect(s.ink.sketch.count == 2)                       // the corrected drawing replaced the first
        await s.end(reason: nil)
    }

    @MainActor @Test func theModelSeesKumorosOwnDrawing() throws {
        let size = CGSize(width: 200, height: 100)
        let blank = NSImage(size: size, flipped: false) { r in NSColor.white.setFill(); r.fill(); return true }
        let tiff = try #require(blank.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let jpeg = try #require(rep.representation(using: .jpeg, properties: [:]))
        let viewport = KumoroViewport(frame: CGRect(x: 0, y: 0, width: 200, height: 100), pictureSize: size)
        let shapes = KumoroInkBuilder.sketch(##"<svg viewBox="0 0 200 100"><line x1="20" y1="50" x2="180" y2="50" stroke="#FF0000" stroke-width="10"/></svg>"##,
                                              frame: viewport.frame, pictureSize: size, color: .red)
        let out = try #require(KumoroInkBuilder.composite(jpeg: jpeg, shapes: shapes, viewport: viewport, style: .studio))
        let img = try #require(NSBitmapImageRep(data: out))
        let c = try #require(img.colorAt(x: 100, y: 50)?.usingColorSpace(.sRGB))
        #expect(c.redComponent > 0.7 && c.greenComponent < 0.5)   // the red line is in the picture
    }

    @MainActor @Test func tutorialStepsAreSpokenWhenTheSpeakerIsOn() async {
        let p = FakePlanner([#"{"say":"Click Blue","steps":[{"op":"mark","marks":[{"kind":"step","at":"e1"}]}],"next":"continue"}"#])
        let s = await makeSession(p, actor: RecordingActor())
        var spoken: [String] = []
        s.speak = { t, finished in spoken.append(t); finished() }
        s.speakReplies = true
        s.mode = .teach
        s.submit("teach me how to pick the blue tab")
        await waitUntil { s.goal == nil }
        #expect(spoken.first == "Click Blue")
        s.speakReplies = false
        await s.end(reason: nil)
    }

    @MainActor @Test func drawModeDrawsLikeKumoroThenLooksAndCorrects() async {
        let first = ##"SAY: A cat sitting.\##n<svg viewBox="0 0 1000 600"><circle cx="500" cy="150" r="60" stroke="#222"/></svg>"##
        let fixed = ##"SAY: Joined the head to the body.\##n<svg viewBox="0 0 1000 600"><circle cx="500" cy="220" r="60" stroke="#222"/><ellipse cx="500" cy="360" rx="110" ry="90" stroke="#222"/></svg>"##
        let p = FakePlanner([first, fixed, "SAY: Done."])
        let s = await makeSession(p, actor: RecordingActor())
        s.makePlanner = { _ in p }
        s.mode = .draw
        s.submit("draw a cat")
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 3)
        #expect(p.turns[0].rawPrompt?.contains("Request: draw a cat") == true)
        #expect(p.turns[1].rawPrompt == KumoroArtist.reviewPrompt(board: false) && p.turns[2].rawPrompt == p.turns[1].rawPrompt)
        #expect(s.ink.sketch.count == 2)                     // the corrected drawing replaced the first
        #expect(s.ink.sketch.allSatisfy { $0.at != nil })    // drawn stroke by stroke
        #expect(s.reply == "Joined the head to the body.")
        #expect(KumoroArtist.system.contains("viewBox covers the whole screen") && KumoroArtist.system.contains("nothing floats"))
        await s.end(reason: nil)
    }

    @MainActor @Test func whiteboardDrawingsAreCheckedFirstThenPastedOnce() async {
        let first = ##"SAY: A portrait.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="200" r="80" stroke="#1e1e1e"/></svg>"##
        let fixed = ##"SAY: Joined the head to the neck.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="260" r="80" stroke="#1e1e1e"/><rect x="470" y="340" width="60" height="40" stroke="#1e1e1e"/></svg>"##
        let p = FakePlanner([first, fixed, "SAY: Done."])
        let s = await makeSession(p, actor: RecordingActor())
        let board = ExternalBoard(name: "Excalidraw", kind: .excalidraw, pid: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        var pasted: [String] = []
        s.makePlanner = { _ in p }
        s.boardLookup = { board }
        var liveStrokes = 0
        s.boardPaster = { svg, _, _ in pasted.append(svg); liveStrokes = s.ink.sketch.count; return "ok" }
        s.mode = .draw
        s.submit("draw a portrait")
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 3)
        #expect(p.turns[0].picture == nil)                                   // a fresh board: no screenshot needed
        #expect(p.turns[1].picture != nil && p.turns[1].rawPrompt == KumoroArtist.reviewPrompt(board: true))
        #expect(pasted.count == 1 && pasted[0].contains("<rect"))           // only the corrected drawing, once
        #expect(liveStrokes == 2)              // you watched it drawn, live, where it goes on the board
        #expect(s.ink.sketch.isEmpty)          // then the strokes made way for the pasted shapes
        // "Open Excalidraw and draw…" with no board on screen: Kumoro opens one, waits for it, then draws there.
        var opened = 0
        s.boardOpener = { opened += 1 }
        s.boardLookup = { opened > 0 ? board : nil }
        p.replies = [first, "SAY: Done."]
        s.submit("open excalidraw and draw a cat and dog")
        await waitUntil { s.goal == nil }
        #expect(opened == 1 && pasted.count == 2)
        s.submit("draw a cat on excalidraw")                // already open: nothing new is opened
        await waitUntil { s.goal == nil }
        #expect(opened == 1)
        await s.end(reason: nil)
    }

    @MainActor @Test func excalidrawSketchSkillMakesNativeShapes() async throws {
        let rules = try #require(KumoroExcalidrawSkill.rules)
        #expect(rules.contains("data-arrow") && rules.contains("#1e1e1e"))
        #expect(KumoroArtist.firstPrompt(goal: "draw a cat", board: true, size: .zero, elements: "").contains("excalidraw-sketch skill"))
        let svg = ##"<svg viewBox="0 0 1000 700"><ellipse cx="300" cy="300" rx="80" ry="60" stroke="#1e1e1e" fill="#ffec99" fill-opacity="0.8"/><rect x="500" y="250" width="120" height="80" rx="10"/><line x1="380" y1="300" x2="500" y2="290" data-arrow="end"/></svg>"##
        let json = try #require(await KumoroExcalidrawSkill.clipboard(svg: svg, scale: 1))
        let clip = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let types = (clip["elements"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String }
        #expect(types.contains("ellipse") && types.contains("rectangle") && types.contains("arrow"))
    }

    @Test func boardRequestsAreRecognized() {
        #expect(KumoroSession.asksForBoard("open excalidraw and teach me DNS") && !KumoroSession.asksForBoard("explain DNS"))
    }

    @MainActor @Test func lessonsAreDrawnAndSaidOneStepAtATime() async throws {
        let lesson = ##"""
        STEP: Your sentence is split into tokens.
        <svg viewBox="0 0 1000 700"><rect x="40" y="40" width="200" height="80" stroke="#1971c2"/><text x="60" y="90" font-size="24">Tokens</text></svg>
        STEP: Each token becomes a vector.
        <svg viewBox="0 0 1000 700"><rect x="320" y="40" width="200" height="80" stroke="#2f9e44"/><text x="340" y="90" font-size="24">Vectors</text></svg>
        STEP: Attention mixes in context from every word.
        <svg viewBox="0 0 1000 700"><circle cx="700" cy="80" r="40" stroke="#e03131"/><text x="680" y="90" font-size="24">Attention</text></svg>
        """##
        let p = FakePlanner([#"{"output":"lesson"}"#, lesson])   // the model chooses a lesson, then teaches it
        let s = await makeSession(p, actor: RecordingActor())
        var spoken: [String] = []
        s.speak = { t, finished in spoken.append(t); finished() }
        s.speakReplies = true
        s.makePlanner = { _ in p }
        s.mode = .auto
        s.submit("explain transformers")
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 2 && p.turns[1].rawPrompt?.contains("whiteboard lesson") == true)
        #expect(spoken == ["Your sentence is split into tokens.", "Each token becomes a vector.", "Attention mixes in context from every word."])
        #expect(s.ink.paper != nil)                                 // drawn on a sheet of paper, not over your apps
        #expect(s.ink.sketch.filter { $0.text != nil }.count == 3)
        #expect(s.reply == nil)                                     // no text wall: the lesson is said, with subtitles

        // Stop it mid-lesson with a question: answered on the same sheet (said, pointed at, sketched beside it),
        // then the lesson carries on. A step that talks about an earlier drawing points at it while it's said.
        let pointing = lesson.replacingOccurrences(of: "STEP: Attention mixes in context from every word.",
                                                   with: "STEP: Attention mixes in context from every word.\nPOINT: 40 40 200 80")
        let answer = ##"SAY: A token is a piece of a word.\##nPOINT: 40 40 200 80\##n<svg viewBox="0 0 1000 700"><text x="60" y="220" font-size="24" fill="#9c36b5">un-believ-able</text></svg>"##
        p.replies = [#"{"output":"lesson"}"#, pointing, answer]
        spoken = []
        var held = false
        var pointedWhileSaid: [CGRect] = []
        s.speak = { t, finished in
            spoken.append(t)
            if t.hasPrefix("Attention") { pointedWhileSaid = s.pointing }
            if t.hasPrefix("Your sentence") { held = true } else { finished() }   // the first step is still being said…
        }
        s.submit("explain transformers")
        await waitUntil { held }
        #expect(s.lessonLive != nil)
        s.heardPartial("what's a")                                 // talking over it holds the lesson; nothing's cancelled
        #expect(s.goal != nil && s.lessonLive?.listening == true)
        s.submit("what's a token?")                                // …when you ask
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 5 && p.turns[4].rawPrompt?.contains("stopped the lesson after step 1") == true)
        #expect(spoken == ["Your sentence is split into tokens.", "A token is a piece of a word.",
                           "Each token becomes a vector.", "Attention mixes in context from every word."])
        #expect(s.ink.sketch.contains { $0.text == "un-believ-able" })           // the aside is on the same sheet
        let sheet = try #require(s.ink.paper)
        #expect(pointedWhileSaid.count == 1 && sheet.contains(pointedWhileSaid[0].insetBy(dx: 6, dy: 6)))
        #expect(s.pointing.isEmpty && s.lessonLive == nil)       // the pointer goes when the line's done
        s.speakReplies = false
        await s.end(reason: nil)
    }

    @MainActor @Test func followUpsKnowWhatWasSaidBefore() async {
        let p = FakePlanner([#"{"next":"done","reply":"Two plus two is four."}"#, #"{"next":"done","reply":"Twelve."}"#])
        let s = await makeSession(p, actor: RecordingActor())
        s.submit("what is two plus two")
        await waitUntil { s.goal == nil }
        #expect(p.turns[0].notes.allSatisfy { !$0.contains("EARLIER IN THIS CONVERSATION") })   // nothing before it
        s.submit("and times three?")
        await waitUntil { s.goal == nil }
        let history = p.turns[1].notes.first ?? ""
        #expect(history.contains("EARLIER IN THIS CONVERSATION") && history.contains("what is two plus two") &&
                history.contains("Two plus two is four."))
        // Lessons and drawings get it too; a new session starts fresh.
        #expect(KumoroPrompt.text(p.turns[1]).contains("The user asked: what is two plus two"))
        await s.end(reason: nil)
        #expect(s.conversation.isEmpty)
    }

    @MainActor @Test func spaceStopsKumoroAndListens() async {
        // Any task: Space while it's talking stops the voice and the task, and listens.
        let p = FakePlanner([#"{"say":"Working on it","steps":[{"op":"wait","seconds":5}],"next":"continue"}"#])
        p.delays[0] = 3
        let s = await makeSession(p, actor: RecordingActor())
        var listened = 0
        s.listenHook = { listened += 1 }
        s.speak = { _, _ in }
        s.stopSpeaking = {}
        #expect(!s.spaceInterrupts)                       // idle: Space types as usual
        s.submit("tidy up this document")   // any model task (“check my email” is now answered locally)
        await waitUntil { !p.turns.isEmpty }
        s.speakNow("Let me look.")
        #expect(s.spaceInterrupts)
        s.spacePressed()
        #expect(!s.isSpeaking && s.goal == nil && listened == 1)
        await s.end(reason: nil)

        // A lesson: Space pauses it so you can ask; a question is answered and the lesson goes on; Space carries on.
        let lesson = ##"STEP: One.\##n<svg viewBox="0 0 1000 700"><rect x="40" y="40" width="100" height="80"/></svg>\##nSTEP: Two.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="80" r="40"/></svg>"##
        let q = FakePlanner([#"{"output":"lesson"}"#, lesson, "SAY: Because."])
        let t = await makeSession(q, actor: RecordingActor())
        t.makePlanner = { _ in q }
        t.listenHook = {}
        var spoken: [String] = []
        var held = false
        t.speak = { line, done in spoken.append(line); if line == "One." { held = true } else { done() } }
        t.stopSpeaking = {}
        t.speakReplies = true
        t.mode = .auto
        t.submit("explain how DNS works")
        await waitUntil { held }
        t.spacePressed()
        #expect(t.spaceHeld)
        t.spaceReleased()                                  // a tap pauses
        #expect(t.lessonLive?.paused == true && !t.isSpeaking && !t.spaceHeld)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(spoken == ["One."])                       // held while paused
        t.spacePressed()                                   // Space again: carry on
        t.spaceReleased()
        await waitUntil { t.goal == nil }
        #expect(spoken == ["One.", "Two."])
        t.speakReplies = false
        await t.end(reason: nil)
    }

    @MainActor @Test func holdingSpaceAsksTheTeacher() async {
        let lesson = ##"STEP: One.\##n<svg viewBox="0 0 1000 700"><rect x="40" y="40" width="100" height="80"/></svg>\##nSTEP: Two.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="80" r="40"/></svg>"##
        let q = FakePlanner([#"{"output":"lesson"}"#, lesson, "SAY: Because."])
        let t = await makeSession(q, actor: RecordingActor())
        t.makePlanner = { _ in q }
        t.listenHook = {}
        var time = 100.0
        t.clock = { time }
        var spoken: [String] = [], held = false
        t.speak = { line, done in spoken.append(line); if line == "One." { held = true } else { done() } }
        t.stopSpeaking = {}
        t.speakReplies = true
        t.mode = .auto
        t.submit("explain how DNS works")
        await waitUntil { held }
        t.spacePressed()
        #expect(t.lessonLive?.paused == true)
        time += 2
        t.heardFinal("the second box there")               // no question word: with Space held it is one anyway
        t.spaceReleased()
        await waitUntil { t.goal == nil }
        #expect(spoken == ["One.", "Because.", "Two."])
        t.speakReplies = false
        await t.end(reason: nil)
    }

    @Test func anyPlainWayOfLeavingEndsALesson() {
        for said in ["exit", "Exit tutorial mode.", "I'm done with this", "get me out of this lesson", "OK, stop teaching", "close the lesson",
                     "quit", "leave the tutorial please", "can you end this", "That's enough", "finish the lesson now", "stop"] {
            #expect(KumoroLessonCommand.parse(said) == .stop, "\(said)")
        }
        // Finishing a step isn't leaving, and neither is a request or a question.
        #expect(KumoroLessonCommand.parse("done") == .resume && KumoroLessonCommand.parse("I did it") == .resume)
        for said in ["close the window", "stop the music", "how do I exit vim", "end of the pipe", "leave a comment", "quit Safari"] {
            #expect(KumoroLessonCommand.parse(said) == nil, "\(said)")
        }
    }

    @MainActor @Test func escapeLeavesTheLessonButKeepsKumoro() async {
        let lesson = ##"STEP: One.\##n<svg viewBox="0 0 1000 700"><rect x="40" y="40" width="100" height="80"/></svg>\##nSTEP: Two.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="80" r="40"/></svg>"##
        for leave in ["esc", "Hey Kumo, exit the lesson", "after"] {
            let q = FakePlanner([#"{"output":"lesson"}"#, lesson])
            let t = await makeSession(q, actor: RecordingActor())
            t.makePlanner = { _ in q }
            var held = false
            t.speak = { line, done in if line == "One.", leave != "after" { held = true } else { done() } }
            t.stopSpeaking = {}
            t.speakReplies = true
            t.mode = .auto
            t.submit("explain how DNS works")
            if leave == "after" { await waitUntil { t.goal == nil } } else { await waitUntil { held } }
            #expect(t.ink.paper != nil && t.teachingUp)
            switch leave {
            case "esc": t.escape()
            case "after": t.submit("close it")             // it's over, but the sheet is still up
            default: t.heardFinal(leave)
            }
            #expect(t.isActive && t.lessonLive == nil && t.ink.paper == nil && t.ink.sketch.isEmpty && t.caption.isEmpty, "\(leave)")
            #expect(t.conversationNote()?.contains("1. One.") == true, "\(leave)")
            #expect(q.turns.count == 2, "\(leave)")
            t.speakReplies = false
            await t.end(reason: nil)
        }
    }

    @MainActor final class FakeEyes: KumoroLiveEyes {
        var isLive = false, watched = 0
        func open() async -> String? { isLive = true; return nil }
        func strip() -> Data? { isLive ? Data([UInt8(watched), 7]) : nil }
        func watch() async -> Bool { watched += 1; return true }
        var marked: [String] = []
        func point(at box: CGRect, _ label: String) -> Bool { marked.append("\(Int(box.minX)) \(label)"); return true }
        var worn: [CGRect] = []
        func draw(_ svg: String, at box: CGRect) -> Bool { worn.append(box); return true }
        var held = 0
        func countDown(_ seconds: Int) async { held = seconds }
        var aside = false
        func stepAside(_ on: Bool) { aside = on }
        func clearMarks(all: Bool) { marked = []; if all { worn = [] } }
        var moves: [String] = []
        func show(move: String) { moves.append(move) }
        func close() { isLive = false }
    }

    @MainActor @Test func theLiveCameraStaysOpenUntilYouSayStop() async throws {
        #expect(try KumoroLines.parse("camera live\ncontinue", ids: [], final: true).steps == [.camera(.live)])
        #expect(!KumoroLines.compact("camera live view is on"))
        #expect(try KumoroLines.parse("camera watch Show me your hand\ncontinue", ids: [], final: true).steps == [.camera(.watch, say: "Show me your hand")])
        for reply in ["camera", "camera\ncontinue", "camera live\ncamera watch Show me rock, paper or scissors on three\ncontinue"] { #expect(KumoroLines.compact(reply), "\(reply)") }
        // Word for word what Claude sent for this request, then the end of the round.
        let p = FakePlanner(["camera live\ncamera watch Show me rock, paper or scissors on three\ncontinue", "done Paper!", "done A mug."])
        let s = await makeSession(p, actor: RecordingActor())
        let eyes = FakeEyes()
        s.eyes = eyes
        s.submit("play rock paper scissors with me on camera")
        await waitUntil { s.goal == nil }
        #expect(p.turns.map { $0.notes.contains(KumoroTurn.liveNote) } == [false, true])
        #expect(eyes.watched == 1 && p.turns[1].picture == Data([1, 7]) && s.reply == "Paper!" && eyes.isLive)
        // Still open: the next request sees it straight away, name or not.
        s.heardFinal("and what am I holding now")
        await waitUntil { p.turns.count == 3 && s.goal == nil }
        #expect(p.turns.last?.notes.contains(KumoroTurn.liveNote) == true && s.reply == "A mug.")
        s.heardFinal("stop")
        #expect(!eyes.isLive)
        _ = await eyes.open()
        await s.end(reason: nil)
        #expect(!eyes.isLive)                               // ending Kumoro closes it too
        // "Is this a Diet Coke?" while it's listening: no name, no timer, and it's still on for the next question.
        let c = FakePlanner(["camera\ncontinue", "done Yes, a Diet Coke.", "done That one's a mug."])
        let v = await makeSession(c, actor: RecordingActor())
        v.eyes = eyes
        v.submitHeard("is this a diet coke")
        await waitUntil { v.goal == nil }
        #expect(v.reply == "Yes, a Diet Coke." && eyes.isLive && c.turns.last?.pictureSize == nil)
        v.submitHeard("and this")
        await waitUntil { c.turns.count == 3 && v.goal == nil }
        #expect(c.turns.last?.picture != nil && v.reply == "That one's a mug." && eyes.isLive)
        #expect(!KumoroLines.compact("camera is on the left"))
        await v.end(reason: nil)
        // A round can start with the watching: the camera opens for it.
        eyes.close()
        let g = FakePlanner(["camera watch Act it out\ncontinue", "done A penguin!"])
        let w = await makeSession(g, actor: RecordingActor())
        w.eyes = eyes
        w.submit("play charades with me")
        await waitUntil { w.goal == nil }
        #expect(w.reply == "A penguin!" && g.turns.last?.picture != nil && eyes.isLive)
        await w.end(reason: nil)
        // Talk that isn't for Kumoro never opens it.
        let q = FakePlanner(["ignore"])
        let t = await makeSession(q, actor: RecordingActor())
        t.eyes = eyes
        t.submitHeard("and he said, how do I look?")
        await waitUntil { t.goal == nil }
        #expect(!eyes.isLive)
        await t.end(reason: nil)
    }

    @MainActor @Test func sunglassesGoOnAndStayOn() async throws {
        let svg = ##"<svg viewBox="0 0 300 110"><rect x="10" y="20" width="120" height="70" rx="30" fill="#111"/><rect x="170" y="20" width="120" height="70" rx="30" fill="#111"/></svg>"##
        let line = "camera draw 480,380,300,110 " + svg, step = KumoroStep.cameraDraw(CGRect(x: 480, y: 380, width: 300, height: 110), svg: svg)
        #expect(KumoroLines.compact(line + "\ndone Cool."))
        #expect(try KumoroLines.parse(line + "\ndone Cool.", ids: [], final: true).steps == [step])
        // Over several lines it's one drawing, and nothing is drawn from half of one.
        let split = line.replacingOccurrences(of: "><rect", with: ">\n<rect")
        #expect(try KumoroLines.parse(split + "\ndone Cool.", ids: [], final: true).steps.count == 1)
        #expect(try KumoroLines.parse(String(split.dropLast(8)) + "\n", ids: [], final: false).steps.isEmpty)
        let p = FakePlanner(["camera\ncontinue", line + "\ndone Looking sharp.", "done Yes.", "camera clear\ndone Off."])
        let s = await makeSession(p, actor: RecordingActor()), eyes = FakeEyes()
        s.eyes = eyes
        for (asked, on) in [("draw sunglasses on me", 1), ("do they suit me", 1), ("take them off", 0)] {
            s.submit(asked)
            await waitUntil { s.goal == nil }
            #expect(eyes.worn.count == on, "\(asked)")
        }
        await s.end(reason: nil)
    }

    @MainActor @Test func aPortraitIsDrawnFromTheCamera() async {
        let svg = ##"SAY: Hold still.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="300" r="150" fill="none" stroke="#1e1e1e"/></svg>"##
        let p = FakePlanner(["camera\ncontinue", "m draw", svg, "SAY: Done."])
        let s = await makeSession(p, actor: RecordingActor()), eyes = FakeEyes()
        s.eyes = eyes
        s.makePlanner = { _ in p }
        s.mode = .auto
        s.submit("draw a portrait of me")
        await waitUntil { s.goal == nil }
        #expect(p.turns.count >= 3 && p.turns[1].notes.contains { $0.hasPrefix("ACT OR TEACH?") })
        let drawn = p.turns.first { $0.rawPrompt != nil }
        #expect(drawn?.picture == Data([0, 7]) && drawn?.rawPrompt?.hasPrefix(KumoroArtist.fromLife) == true)
        #expect(s.sheetPaper == .sketchpad && s.inkNow == .pencil && !s.ink.sketch.isEmpty && !eyes.isLive && eyes.held == 3)     // it looked, then closed
        await s.end(reason: nil)
    }

    /// On stage: ask for a portrait, talk to the audience while it draws, then show it to them.
    @MainActor @Test func talkingToPeopleNeverStopsOrWipesTheDrawing() async {
        let svg = ##"SAY: Hold still.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="300" r="150" fill="none" stroke="#1e1e1e"/></svg>"##
        let p = FakePlanner([])
        var turns = 0
        p.respond = { turn in
            if turn.rawPrompt != nil { return (turn.rawPrompt!.contains("Step back") ? "SAY: Done." : svg, 0.4) }
            if turn.notes.joined(separator: " ").contains("without your name") { return ("ignore", 0) }
            turns += 1
            return (turns == 1 ? "camera\ncontinue" : turns == 2 ? "m draw" : "done Hi.", 0)
        }
        let s = await makeSession(p, actor: RecordingActor()), eyes = FakeEyes()
        s.eyes = eyes
        s.makePlanner = { _ in p }
        s.mode = .auto
        s.heardFinal("Hey Kumo, draw a portrait of me")
        await waitUntil { p.turns.contains { $0.rawPrompt != nil } }
        s.heardFinal("by the way I can keep talking to all of you while it draws")
        #expect(s.goal != nil)
        await waitUntil { s.goal == nil && s.lastIgnored != nil }
        #expect(!s.ink.sketch.isEmpty && s.sheetPaper == .sketchpad && s.inkNow == .pencil && !eyes.isLive)
        // The reveal.
        s.heardFinal("so that is me and I think it looks great")
        await waitUntil { s.lastIgnored?.text == "so that is me and I think it looks great" && s.goal == nil }
        #expect(!s.ink.sketch.isEmpty && s.sheetPaper == .sketchpad && s.inkNow == .pencil)
        // Something for Kumoro starts with a clean screen.
        s.heardFinal("Hey Kumo, say hi")
        await waitUntil { s.reply == "Hi." && s.goal == nil }
        #expect(s.ink.sketch.isEmpty && s.ink.paper == nil && !eyes.aside)
        await s.end(reason: nil)
    }

    @Test func onlyWhatConcernsTheLessonReachesTheTeacher() {
        for said in ["go back", "why do we need hidden layers?", "Teach me how a compressor works in 3D", "open Excalidraw", "exit the tutorial", "explain that again"] {
            #expect(KumoroLessonCommand.concerns(said), "\(said)")
        }
        for said in ["I can go back, ask questions and learn at my own pace", "it can do the work for me, or it can teach me", "pretty cool, right"] {
            #expect(!KumoroLessonCommand.concerns(said), "\(said)")
        }
    }

    @Test func answersToItsName() {
        for name in ["hey kumoro", "kumoro", "hey kumo ro", "hey kumo", "kumo"] {
            #expect(KumoroSpokenCommand.addressed(name + " open chrome") == "open chrome", "\(name)")
        }
        #expect(KumoroSpokenCommand.joinedName("hey kumo ro open chrome") == "hey Kumoro open chrome")
    }

    @Test func whatYouWearMovesWithYourFace() {
        let aspect: CGFloat = 16 / 9, face = KumoroFace(center: CGPoint(x: 0.8, y: 0.5), width: 0.4, tilt: 0)
        let glasses = CGRect(x: 0.36, y: 0.38, width: 0.18, height: 0.12)
        #expect(KumoroFaceAnchor.face(for: glasses, among: [KumoroFace(center: CGPoint(x: 1.6, y: 0.5), width: 0.3, tilt: 0), face], aspect: aspect) == face)
        #expect(KumoroFaceAnchor.face(for: CGRect(x: 0.9, y: 0.8, width: 0.05, height: 0.05), among: [face], aspect: aspect) == nil)
        let worn = KumoroFaceAnchor(glasses, on: face, aspect: aspect)
        func close(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.midX - b.midX) < 0.001 && abs(a.midY - b.midY) < 0.001 && abs(a.width - b.width) < 0.001 }
        #expect(close(worn.spot(on: face).box, glasses))
        // To the side, and twice as close.
        #expect(close(worn.spot(on: KumoroFace(center: CGPoint(x: 0.8 + 0.1 * aspect, y: 0.5), width: 0.4, tilt: 0)).box, glasses.offsetBy(dx: 0.1, dy: 0)))
        #expect(abs(worn.spot(on: KumoroFace(center: face.center, width: 0.8, tilt: 0)).box.width - 0.36) < 0.001)
        // Head on its side, clockwise: what was above the middle of the face is now to the right of it.
        let side = worn.spot(on: KumoroFace(center: face.center, width: 0.4, tilt: .pi / 2))
        #expect(side.box.midX * aspect > 0.8 + 0.05 && abs(side.box.midY - 0.5) < 0.001 && side.tilt == .pi / 2)
        // Put on a tilted head, it comes level when the head does.
        let tilted = KumoroFace(center: face.center, width: 0.4, tilt: 0.3)
        #expect(close(KumoroFaceAnchor(worn.spot(on: tilted).box, on: tilted, aspect: aspect).spot(on: face).box, glasses))
    }

    @MainActor @Test func kumoroThrowsItsOwnHandEachRound() async {
        #expect(KumoroRound("Show me") == KumoroRound("Show me //") && KumoroRound("Show me").move == nil && KumoroRound(nil).line == nil)
        let hands = ["✊ Rock", "✋ Paper", "✌️ Scissors"], said = " // ✊ Rock | ✋ Paper | ✌️ Scissors"
        // Every hand turns up, so it can't be guessed (missing one in 200 goes is less likely than one in 10^34).
        #expect(Set((0..<200).compactMap { _ in KumoroRound("Go" + said).move }) == Set(hands))
        let p = FakePlanner(["camera watch Shoot!\(said)\ncontinue", "camera watch 1-0 to you. Again!\(said)\ncontinue", "done You win!"])
        let s = await makeSession(p, actor: RecordingActor()), eyes = FakeEyes()
        s.eyes = eyes
        s.submit("play rock paper scissors with me")
        await waitUntil { s.goal == nil }
        #expect(eyes.watched == 2 && eyes.moves.count == 2 && eyes.moves.allSatisfy(hands.contains) && s.reply == "You win!")
        // It's told what it showed, and never what it was going to show before they did.
        #expect(p.turns[1].results.contains { $0.contains("on their screen: \(eyes.moves[0])") } && p.turns[0].results.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func thingsInFrontOfTheCameraAreCircledAndFollowed() async throws {
        #expect(try KumoroLines.parse("camera mark 420,300,200,380 Diet Coke\ndone That one.", ids: [], final: true).steps ==
                [.cameraMark(CGRect(x: 420, y: 300, width: 200, height: 380), "Diet Coke")])
        #expect(KumoroLines.compact("camera mark 420, 300, 200, 380 Diet Coke\ndone") && !KumoroLines.compact("camera mark it please"))
        let p = FakePlanner(["camera\ncontinue", "camera mark 420,300,200,380 Diet Coke\ncamera mark 900,300,100,100 Phone\ndone On the left.", "done Bye."])
        let s = await makeSession(p, actor: RecordingActor()), eyes = FakeEyes()
        s.eyes = eyes
        s.submit("which one is the diet coke")
        await waitUntil { s.goal == nil }
        #expect(eyes.marked == ["420 Diet Coke", "900 Phone"] && s.reply == "On the left.")
        s.submit("thanks")
        await waitUntil { p.turns.count == 3 && s.goal == nil }
        #expect(eyes.marked.isEmpty)                       // a new question starts with a clean view
        await s.end(reason: nil)

        let screen = CGRect(x: 100, y: 50, width: 1400, height: 800), middle = KumoroCamera.frame(in: screen, aside: false)
        #expect(middle.midX == screen.midX && middle.midY == screen.midY && screen.contains(KumoroCamera.frame(in: screen, aside: true)))
        // The newest moment is the large one along the bottom; the view shows it mirrored.
        let picture = CGSize(width: 1280, height: 864)     // a 144-high row of small ones over 1280×720
        let box = try #require(KumoroCameraMarks.frameBox(CGRect(x: 0, y: 144, width: 640, height: 360), picture: picture, aspect: 16 / 9))
        #expect(abs(box.minX) < 0.001 && abs(box.minY) < 0.001 && abs(box.width - 0.5) < 0.001 && abs(box.height - 0.5) < 0.001)
        #expect(KumoroCameraMarks.frameBox(CGRect(x: 0, y: 0, width: 90, height: 90), picture: picture, aspect: 16 / 9) == nil)
        let shown = KumoroCameraMarks.place(box, aspect: 16 / 9, in: CGSize(width: 320, height: 180))
        #expect(abs(shown.minX - 160) < 0.5 && abs(shown.minY) < 0.5 && abs(shown.width - 160) < 0.5)
    }

    @Test func aMarkFollowsWhatItsAbout() throws {
        func frame(_ x: Int) throws -> CGImage {
            let ctx = try #require(CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            for i in 0..<32 { for j in 0..<18 { ctx.setFillColor(CGColor(gray: 0.45 + 0.1 * CGFloat((i * 7 + j * 13) % 5) / 5, alpha: 1)); ctx.fill(CGRect(x: i * 20, y: j * 20, width: 20, height: 20)) } }
            ctx.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: x, y: 130, width: 90, height: 120))
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: x + 15, y: 170, width: 60, height: 30))
            return try #require(ctx.makeImage())
        }
        let tracker = KumoroCameraTracker(box: CGRect(x: 100.0 / 640, y: 110.0 / 360, width: 90.0 / 640, height: 120.0 / 360))
        var at: KumoroSpot?
        for i in 0...30 { at = tracker.follow(try frame(100 + i * 8)) }
        let end = try #require(at).box
        #expect(abs(end.midX - (340 + 45) / 640.0) < 0.08 && abs(end.midY - 170 / 360.0) < 0.08, "\(end)")
    }

    @Test func aRoundIsReadyWhenTheHandStops() {
        var s = KumoroStillness(), t = 0.0
        func see(_ change: Double) -> Bool { t += 1.0 / 6; return s.see(change: change, at: t) }
        for _ in 0..<30 { #expect(!see(1.2)) }              // sitting still isn't a move
        for _ in 0..<6 { #expect(!see(14)) }                // shaking a fist
        #expect(!see(1) && !see(1))                         // a pause between shakes is too short
        #expect(!see(12))
        #expect((0..<6).map { _ in see(1) }.last == true)
    }

    @MainActor @Test func aListIsWrittenOnTheAppAndStays() async throws {
        let line = #"l - Brownies\n1 cup sugar\n2 eggs"#
        let d = try KumoroLines.parse(line + "\ndone It's up.", ids: [], final: true)
        guard case .mark(let marks)? = d.steps.first else { Issue.record("no mark"); return }
        #expect(marks == [KumoroMark(kind: .write, target: nil, text: "Brownies\n1 cup sugar\n2 eggs")])
        // The same on real lines, blank ones and all, and nothing shown until the list is complete.
        let real = "l - Brownies\n1 cup sugar\n\n2 eggs"
        #expect(try KumoroLines.parse(real + "\ndone It's up.", ids: [], final: true).steps == d.steps)
        #expect(try KumoroLines.parse(real + "\n", ids: [], final: false).steps.isEmpty)
        #expect(try KumoroLines.parse(real + "\nk cmd+s\ndone Up.", ids: [], final: true).steps == d.steps + [.key("cmd+s")])
        #expect(try KumoroLines.parse("camera\n\ncontinue", ids: [], final: true).steps == [.camera(.live)])
        let blind = try KumoroLines.parse("l 900,600 Milk\ndone Up.", ids: [], final: true)
        #expect(blind.steps == [.mark([KumoroMark(kind: .write, target: nil, text: "Milk")])])
        #expect(!KumoroLines.compact("l think so") && KumoroLines.compact("l e7 Milk"))
        let p = FakePlanner([#"{"steps":[{"op":"mark","marks":[{"kind":"write","text":"Brownies\n1 cup sugar"}]}],"next":"done","reply":"It's up."}"#])
        let s = await makeSession(p, actor: RecordingActor())
        s.submit("put a brownie recipe on my screen")
        await waitUntil { s.goal == nil }
        #expect(s.notes.map(\.written) == [true] && s.notes[0].text == "Brownies\n1 cup sugar")
        #expect(s.ink.marks.isEmpty && s.ink.onDark.isEmpty)     // type, not ink
        s.escape()
        #expect(s.notes.isEmpty && s.isActive)
        await s.end(reason: nil)
        // Kept on screen, wherever it was asked for.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let f = KumoroNoteLayout.written("Brownies\n1 cup sugar", at: CGPoint(x: 1430, y: 890), screens: [screen])
        #expect(screen.contains(f))
    }

    @MainActor @Test func circlingWithSpaceHeldAsksAboutThatPart() async {
        let lesson = ##"STEP: One.\##n<svg viewBox="0 0 1000 700"><rect x="40" y="40" width="100" height="80"/></svg>\##nSTEP: Two.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="80" r="40"/></svg>"##
        let q = FakePlanner([#"{"output":"lesson"}"#, lesson, "SAY: A box."])
        let t = await makeSession(q, actor: RecordingActor())
        t.makePlanner = { _ in q }
        t.listenHook = {}
        var held = false, circling = [Bool]()
        t.speak = { line, done in if line == "One." { held = true } else { done() } }
        t.stopSpeaking = {}
        t.speakReplies = true
        t.mode = .auto
        t.submit("explain how DNS works")
        await waitUntil { held }
        let sheet = t.ink.paper ?? .zero
        // A tenth of the sheet, from its top left corner.
        t.spaceCircle = { on in circling.append(on); return on ? nil : CGRect(x: sheet.minX, y: sheet.minY, width: sheet.width / 10, height: sheet.height / 10) }
        t.spacePressed()
        t.spaceReleased()                                  // quick, and nothing said: the circle is the question
        await waitUntil { q.turns.count == 3 }
        #expect(circling == [true, false])
        let asked = q.turns.last?.rawPrompt ?? ""
        #expect(asked.contains("What is this? (They circled the part of the drawing at x 0 y 0 width 100 height 70"))
        await waitUntil { t.goal == nil }
        t.speakReplies = false
        await t.end(reason: nil)
    }

    @MainActor @Test func lessonsTakeStopsQuestionsAndPointers() {
        #expect(KumoroLessonCommand.parse("Step 2") == .step(2) && KumoroLessonCommand.parse("go back to step two") == .step(2))
        #expect(KumoroLessonCommand.parse("repeat step 3") == .step(3) && KumoroLessonCommand.parse("repeat step") == .again)
        #expect(KumoroLessonCommand.parse("explain step 2") == nil && KumoroLessonCommand.isQuestion("explain step 2"))
        #expect(KumoroLessonCommand.parse("Wait.") == .pause && KumoroLessonCommand.parse("hold on") == .pause)
        #expect(KumoroLessonCommand.parse("OK, continue.") == .resume && KumoroLessonCommand.parse("That's enough!") == .stop)
        #expect(KumoroLessonCommand.parse("say that again") == .again && KumoroLessonCommand.parse("go back") == .back)
        #expect(KumoroLessonCommand.parse("slow down") == .slower && KumoroLessonCommand.parse("stop") == .stop)
        #expect(KumoroLessonCommand.isQuestion("what's a token?") && KumoroLessonCommand.isQuestion("why does attention need queries"))
        #expect(KumoroLessonCommand.isQuestion("I don't get the softmax part") && KumoroLessonCommand.isQuestion("explain that again"))
        #expect(!KumoroLessonCommand.isQuestion("draw a cat") && !KumoroLessonCommand.isQuestion("open safari"))
        #expect(!KumoroLessonCommand.isQuestion("explain photosynthesis"))   // a new lesson, not a question about this one
        #expect(KumoroArtist.pointLines(in: "POINT: 40 40 200 80\nPOINT: 900, 600, 300, 300\nPOINT: 1 2") ==
                [CGRect(x: 40, y: 40, width: 200, height: 80), CGRect(x: 900, y: 600, width: 100, height: 100)])
        let steps = KumoroArtist.lessonSteps(in: ##"STEP: Look back here.\##nPOINT: 10 20 100 50\##n<svg viewBox="0 0 1000 700"><circle cx="5" cy="5" r="4"/></svg>"##)
        #expect(steps.first?.line == "Look back here." && steps.first?.points == [CGRect(x: 10, y: 20, width: 100, height: 50)])
        let a = KumoroArtist.answer(in: ##"SAY: Because order matters.\##nPOINT: 0 0 50 50\##n<svg viewBox="0 0 1000 700"><rect x="1" y="1" width="9" height="9"/></svg>"##)
        #expect(a.say == "Because order matters." && a.points.count == 1 && a.svg?.contains("<rect") == true)
        #expect(KumoroArtist.answer(in: "SAY: Just words.").svg == nil)
    }

    @MainActor @Test func whiteboardLessonsPasteEachStepInOrder() async {
        let lesson = ##"STEP: First.\##n<svg viewBox="0 0 1000 700"><rect x="40" y="40" width="200" height="80"/></svg>\##nSTEP: Then.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="80" r="40"/></svg>"##
        let p = FakePlanner([#"{"output":"lesson"}"#, lesson])
        let s = await makeSession(p, actor: RecordingActor())
        let board = ExternalBoard(name: "Excalidraw", kind: .excalidraw, pid: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        var started = 0
        var pasted: [String] = []
        s.makePlanner = { _ in p }
        s.boardLookup = { board }
        s.boardLessonStart = { _, _ in started += 1 }
        s.boardLessonStep = { pasted.append($0); return true }
        s.mode = .auto
        // A board on screen doesn't take the lesson: it opens on Kumoro's own teaching sheet…
        s.submit("explain how DNS works")
        await waitUntil { s.goal == nil }
        #expect(started == 0 && pasted.isEmpty && s.ink.paper != nil)
        // …unless you ask for the board, even phrased as "open Excalidraw and teach me…".
        p.replies = [#"{"output":"lesson"}"#, lesson]
        s.submit("open excalidraw and teach me how DNS works")
        await waitUntil { s.goal == nil }
        #expect(started == 1 && pasted.count == 2 && pasted[0].contains("<rect") && pasted[1].contains("<circle"))
        #expect(s.ink.paper == nil && s.ink.sketch.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func explainThisAnnotatesTheScreenPartByPart() async {
        let p = FakePlanner([
            #"{"output":"tour"}"#,
            #"{"say":"This tab is the blue one.","steps":[{"op":"mark","marks":[{"kind":"step","at":"e1","text":"Blue tab"}]}],"next":"continue"}"#,
            #"{"say":"This one is green.","steps":[{"op":"mark","marks":[{"kind":"step","at":"e2","text":"Green tab"}]}],"next":"continue"}"#,
            #"{"next":"done","reply":"Two tabs, two colours."}"#,
        ])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.mode = .auto
        s.submit("explain this")
        await waitUntil { s.goal == nil }
        #expect(a.ran.isEmpty)
        #expect(p.turns.count == 4 && p.turns[1].notes.contains(KumoroMode.tourNote) && p.turns[1].mode == .auto)
        // Annotations build up, numbered, and stay on screen when it's finished, like Kumoro.
        #expect(s.marks.map(\.number) == [1, 2])
        await s.end(reason: nil)
    }

    /// Lessons can be read out while every other reply stays silent, for all of them or just the one that's up.
    @MainActor @Test func lessonsCanSpeakOnTheirOwn() async {
        #expect(KumoroPrefsIndex.search("lesson").contains { $0.id == "appearance.lessonAudio" })
        let lesson = ##"STEP: One.\##n<svg viewBox="0 0 1000 700"><rect x="40" y="40" width="100" height="80"/></svg>\##nSTEP: Two.\##n<svg viewBox="0 0 1000 700"><circle cx="500" cy="80" r="40"/></svg>"##
        for (setting, button, expected) in [(false, false, [String]()), (true, false, ["One.", "Two."]), (false, true, ["One.", "Two."])] {
            let q = FakePlanner([#"{"output":"lesson"}"#, lesson, #"{"reply":"Four.","next":"done"}"#])
            let s = await makeSession(q, actor: RecordingActor())
            s.makePlanner = { _ in q }
            var spoken: [String] = []
            s.speak = { line, done in spoken.append(line); done() }
            s.stopSpeaking = {}
            s.speakLessons = setting
            if button { s.lessonPace = 0.3 }     // slow enough to press it during the first step
            s.mode = .auto
            s.submit("explain how DNS works")
            if button { await waitUntil { s.caption == "One." }; s.toggleLessonAudio() }     // reads the step that's up, then goes on
            await waitUntil { s.goal == nil }
            #expect(spoken == expected, "\(setting) \(button) \(spoken)")
            s.submit("what is two plus two")
            await waitUntil { s.goal == nil && s.reply == "Four." }
            #expect(spoken == expected && s.lessonAudio == nil)      // the button was for that lesson; replies are still silent
            await s.end(reason: nil)
        }
    }

    @MainActor @Test func spokenRepliesShowInABubble() async {
        #expect(KumoroSession.captionChunks("Short one. And another!") == ["Short one.", "And another!"])
        let long = (1...30).map { "w\($0)" }.joined(separator: " ")
        #expect(KumoroSession.captionChunks(long).count == 3)
        let p = FakePlanner([#"{"next":"done","reply":"Two plus two is four."}"#])
        let s = await makeSession(p, actor: RecordingActor())
        var spoken: [String] = []
        s.speak = { text, _ in spoken.append(text) }
        s.speakReplies = true
        s.submit("what is two plus two")
        await waitUntil { s.goal == nil && !s.bubbles.isEmpty }
        // Spoken and shown in a bubble, with no subtitle repeating it.
        #expect(s.bubbles.last?.text == "Two plus two is four." && s.caption.isEmpty && !s.replyAsCaptions)
        #expect(spoken.last == "Two plus two is four.")
        s.speakReplies = false
        await s.end(reason: nil)
    }

    @MainActor @Test func labelsAreNudgedApartSoNotesNeverPileUp() {
        func label(_ t: String, y: CGFloat) -> DrawShape {
            var d = DrawShape(path: Path(), stroke: nil, width: 2, fill: nil)
            d.text = t; d.textPoint = CGPoint(x: 100, y: y); d.fontSize = 24
            return d
        }
        let first = label("Query: what am I looking for?", y: 100)
        let moved = KumoroInkBuilder.spaced([label("Key: what do I contain?", y: 120)], among: [first])
        #expect(!AppState.bounds(of: moved[0]).insetBy(dx: -14, dy: -11).intersects(AppState.bounds(of: first).insetBy(dx: -14, dy: -11)))
    }

    @MainActor @Test func newDrawingsGoInEmptyBoardSpace() throws {
        // A white board with someone's drawing filling the left half.
        let size = CGSize(width: 1400, height: 800)
        let ctx = try #require(CGContext(data: nil, width: 1400, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setStrokeColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)); ctx.setLineWidth(3)
        ctx.stroke(CGRect(x: 60, y: 80, width: 520, height: 640)); ctx.strokeEllipse(in: CGRect(x: 200, y: 300, width: 200, height: 200))
        let image = try #require(ctx.makeImage())
        let jpeg = try #require(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]))
        let look = KumoroLook(viewport: KumoroViewport(frame: CGRect(origin: .zero, size: size), pictureSize: size),
                               elements: [], jpeg: jpeg, app: "Chrome", window: "Excalidraw", url: nil)
        let content = CGRect(origin: .zero, size: size)
        let free = try #require(KumoroBoard.freeArea(in: look, content: content))
        #expect(free.minX >= 580)                                   // right of the existing drawing (CG's y is flipped, x isn't)
        #expect(free.width >= 500 && free.height >= 300)
        // A board with no room left: nothing fits.
        ctx.fill(CGRect(origin: .zero, size: size))
        for x in stride(from: 40, to: 1400, by: 180) { ctx.stroke(CGRect(x: x, y: 40, width: 100, height: 720)) }
        let crowdedImage = try #require(ctx.makeImage())
        let full = try #require(NSBitmapImageRep(cgImage: crowdedImage).representation(using: .jpeg, properties: [:]))
        var crowded = look; crowded.jpeg = full
        #expect(KumoroBoard.freeArea(in: crowded, content: content) == nil)
    }

    @MainActor @Test func notesAssetsAreRealArtworkTheArtistCanPlace() throws {
        // Fonts: bundled handwriting, registered for this app only.
        #expect(KumoroAssets.handwriting(.note) == "CaveatRoman-Bold")
        #expect(KumoroAssets.handwriting(.heading) == "CaveatBrush-Regular")
        // Finding: the words of a request lead to matching artwork.
        let found = KumoroAssets.search("explain how a web server talks to a database")
        #expect(found.prefix(4).contains { $0.hasSuffix(":server") } && found.prefix(4).contains { $0.hasSuffix(":database") }, "\(found)")
        #expect(KumoroAssets.catalog(for: "explain the heart", lesson: true).contains("<asset name="))
        // Placing: an <asset/> becomes the icon itself, positioned, sized and recoloured.
        let svg = ##"<svg viewBox="0 0 1000 700"><asset name="lucide:server" x="100" y="50" size="96" color="#1971c2"/><text x="100" y="180">Server</text></svg>"##
        let expanded = KumoroAssets.expand(svg)
        #expect(!expanded.contains("<asset") && expanded.contains("translate(100.00 50.00) scale(4.00000)") && expanded.contains("#1971c2"))
        let parsed = SVGDrawing.parse(expanded, defaultColor: .black)
        #expect(parsed.shapes.count >= 5)
        let art = parsed.shapes.filter { $0.text == nil }.reduce(CGRect.null) { $0.union($1.path.boundingRect) }
        #expect(art.minX >= 100 && art.maxX <= 196.5 && art.minY >= 50 && art.maxY <= 146.5)
        // A name that doesn't exist falls back to the closest real one; filled and science artwork paint solid.
        #expect(KumoroAssets.resolve("lucide:servers")?.name.contains("server") == true)
        let heart = SVGDrawing.parse(KumoroAssets.expand(##"<svg viewBox="0 0 100 100"><asset name="healthicons:heart-organ" x="0" y="0" size="100" color="#e03131"/></svg>"##), defaultColor: .black)
        #expect(!heart.shapes.isEmpty && heart.shapes.allSatisfy(\.solidFill) && heart.shapes.contains(where: \.evenOdd))
        let cell = try #require(KumoroAssets.items("bioicons").keys.sorted().first)
        #expect(!SVGDrawing.parse(KumoroAssets.expand(##"<svg viewBox="0 0 300 300"><asset name="bioicons:"## + cell + ##"" x="0" y="0" size="300"/></svg>"##), defaultColor: .black).shapes.isEmpty)
        // A lesson step's assets are expanded too.
        let steps = KumoroArtist.lessonSteps(in: "STEP: A server.\n" + svg)
        #expect(steps.count == 1 && !steps[0].svg.contains("<asset"))
    }

    @MainActor @Test func everyIconSetParses() {
        for set in KumoroAssets.sets {
            let items = KumoroAssets.items(set.id)
            #expect(items.count > 300, "\(set.id)")
            var empty: [String] = []
            for (name, _) in items.prefix(400) {
                let svg = KumoroAssets.expand(##"<svg viewBox="0 0 100 100"><asset name=""## + set.id + ":" + name + ##"" x="0" y="0" size="100"/></svg>"##)
                if SVGDrawing.parse(svg, defaultColor: .black).shapes.isEmpty { empty.append(name) }
            }
            #expect(empty.count <= 4, "\(set.id): \(empty.count) of 400 drew nothing: \(empty.prefix(6))")
        }
    }

    @MainActor @Test func assetsBecomeNativeExcalidrawShapes() async throws {
        let svg = KumoroAssets.expand(##"<svg viewBox="0 0 1000 700"><asset name="lucide:database" x="100" y="100" size="120"/><rect x="300" y="100" width="200" height="100"/></svg>"##)
        let json = try #require(await KumoroExcalidrawSkill.clipboard(svg: svg, scale: 1))
        let clip = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let elements = clip["elements"] as? [[String: Any]] ?? []
        #expect(elements.count >= 4)
        let xs = elements.compactMap { $0["x"] as? Double }
        #expect(xs.contains { $0 >= 95 && $0 <= 230 })   // the icon sits where it was placed
    }

    @Test func parserReadsMatrixTransformsAndEvenOddFills() {
        let d = SVGDrawing.parse(##"<svg viewBox="0 0 100 100"><g transform="matrix(2 0 0 2 10 20)"><path fill="#000" fill-rule="evenodd" d="M0 0h10v10h-10z"/></g></svg>"##, defaultColor: .black)
        #expect(d.shapes.count == 1 && d.shapes[0].evenOdd)
        let b = d.shapes[0].path.boundingRect
        #expect(abs(b.minX - 10) < 0.01 && abs(b.minY - 20) < 0.01 && abs(b.width - 20) < 0.01)
    }
}
