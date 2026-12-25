import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

struct KumoroMicRouteTests {
    let builtIn = AudioInputDevice(id: 1, uid: "built-in", name: "MacBook Pro Microphone")
    let headset = AudioInputDevice(id: 2, uid: "headset", name: "Headset")

    @Test func chosenMicStillPresentIsKept() {
        #expect(KumoroMicRoute.decide(selected: "headset", available: [builtIn, headset], current: "Headset",
                                       fallbackName: "MacBook Pro Microphone", allowFallback: false) == .keep)
    }

    @Test func lostChosenMicFallsBackOnlyWhenAllowed() {
        #expect(KumoroMicRoute.decide(selected: "headset", available: [builtIn], current: "Headset",
                                       fallbackName: "MacBook Pro Microphone", allowFallback: true) == .switched("MacBook Pro Microphone"))
        #expect(KumoroMicRoute.decide(selected: "headset", available: [builtIn], current: "Headset",
                                       fallbackName: "MacBook Pro Microphone", allowFallback: false) == .none)
    }

    @Test func noMicrophoneLeftIsNone() {
        #expect(KumoroMicRoute.decide(selected: nil, available: [], current: "Headset",
                                       fallbackName: nil, allowFallback: true) == .none)
    }

    @Test func systemDefaultChangeIsAnnounced() {
        #expect(KumoroMicRoute.decide(selected: nil, available: [builtIn], current: "Headset",
                                       fallbackName: "MacBook Pro Microphone", allowFallback: false) == .switched("MacBook Pro Microphone"))
        #expect(KumoroMicRoute.decide(selected: "", available: [builtIn], current: "MacBook Pro Microphone",
                                       fallbackName: "MacBook Pro Microphone", allowFallback: false) == .keep)
    }

    @Test func deadMicWithNowhereElseToGoIsNone() {
        #expect(KumoroMicRoute.decide(selected: nil, available: [builtIn], current: "MacBook Pro Microphone",
                                       fallbackName: "MacBook Pro Microphone", allowFallback: true, dead: true) == .none)
        #expect(KumoroMicRoute.decide(selected: "headset", available: [builtIn, headset], current: "Headset",
                                       fallbackName: "MacBook Pro Microphone", allowFallback: true, dead: true) == .switched("MacBook Pro Microphone"))
    }
}

struct KumoroParakeetSetupTests {
    @Test func installErrorsNameTheFix() {
        #expect(KumoroParakeet.installProblem(code: 3, detail: "Missing package: mlx_audio").contains("mlx-audio==0.5.6"))
        #expect(KumoroParakeet.installProblem(code: 4, detail: nil).contains("network"))
        #expect(KumoroParakeet.installProblem(code: 5, detail: nil).contains("Apple Speech"))
        #expect(KumoroParakeet.installProblem(code: KumoroParakeet.missingPython, detail: nil).contains("voice environment"))
    }

    @Test func lastLineSkipsBlankProgressOutput() {
        #expect(KumoroParakeet.lastLine(Data("a\r\nDownload failed: timeout\n\n".utf8)) == "Download failed: timeout")
        #expect(KumoroParakeet.lastLine(Data()) == nil)
    }

    @Test func installedSnapshotFollowsTheCacheVariables() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let env = ["HF_HUB_CACHE": root.path]
        #expect(KumoroParakeet.installedSnapshot(environment: env) == nil)
        let folder = root.appendingPathComponent(KumoroParakeet.repo).appendingPathComponent("snapshots")
            .appendingPathComponent(KumoroParakeet.revision)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("config.json"))
        #expect(KumoroParakeet.installedSnapshot(environment: env) == nil, "the model itself is still missing")
        try Data().write(to: folder.appendingPathComponent("model.safetensors"))
        #expect(KumoroParakeet.installedSnapshot(environment: env) != nil)
    }

    @Test func swiftRevisionMatchesTheWorker() throws {
        let script = try String(contentsOf: KumoroParakeet.script, encoding: .utf8)
        #expect(script.contains("REVISION = \"\(KumoroParakeet.revision)\""))
    }
}

struct KumoroConciseTests {
    @Test func firstSentenceKeepsOnlyTheLead() {
        #expect(KumoroSession.firstSentence("I found two reports. Which month?") == "I found two reports.")
        #expect(KumoroSession.firstSentence("Volume is 3.5 now. Done.") == "Volume is 3.5 now.")
        #expect(KumoroSession.firstSentence("Listening") == "Listening")
    }
}

struct KumoroTolerantReplyTests {
    @Test func wrappedOrFencedJSONIsRead() throws {
        let fenced = "Sure, here you go:\n```json\n{\"reply\":\"Hi {there}\",\"next\":\"done\"}\n```\nLet me know."
        #expect(try KumoroParser.parse(fenced, ids: [], pictureSize: nil).reply == "Hi {there}")
        let twoObjects = "{\"next\":\"done\",\"reply\":\"one\"} and {\"next\":\"done\",\"reply\":\"two\"}"
        #expect(try KumoroParser.parse(twoObjects, ids: [], pictureSize: nil).reply == "one")
        let trailing = "{\"steps\":[{\"op\":\"wait\",},],\"next\":\"continue\",}"
        #expect(try KumoroParser.parse(trailing, ids: [], pictureSize: nil).next == .continue)
    }

    @Test func brokenJSONIsStillRejected() {
        #expect(throws: KumoroParseError.notJSON) { try KumoroParser.parse("{\"next\": \"done\"", ids: [], pictureSize: nil) }
        #expect(throws: KumoroParseError.unknownKey("shell")) { try KumoroParser.parse("{\"shell\":\"rm\"}", ids: [], pictureSize: nil) }
    }

    @Test func onlyPureProseCountsAsProse() {
        #expect(KumoroParser.prose("I suggest KUMORO.\nTagline: Make it happen.") == "I suggest KUMORO. Tagline: Make it happen.")
        #expect(KumoroParser.prose("Opening it.\nc e3\ndone") == nil)
        #expect(KumoroParser.prose("{\"next\":") == nil)
        #expect(KumoroParser.prose("  ") == nil)
    }

    @MainActor @Test func repeatedProseBecomesAReplyNotAnError() async {
        let p = FakePlanner(["Great name! I'd go with KUMORO.", "Great name! I'd go with KUMORO."])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("What do you think of this branding?")
        await waitUntil { s.goal == nil }
        #expect(a.ran.isEmpty)
        #expect(s.lastError == nil)
        #expect(s.reply?.contains("KUMORO") == true)
        await s.end(reason: nil)
    }
}

import AVFoundation

struct KumoroEchoChannelTests {
    /// Echo cancellation hands over 9 deinterleaved channels with the voice in channel 0. Before the fix the
    /// converter couldn't be built and the recognizer heard nothing.
    @Test func voiceProcessingChannelsReachTheRecognizer() throws {
        // The layout macOS reports for voice processing: discrete channels in order (tag 0x930000 | count).
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 9))
        let nine = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: nine, frameCapacity: 4800))
        b.frameLength = 4800
        for ch in 0..<9 { for i in 0..<4800 { b.floatChannelData![ch][i] = ch == 0 ? 0.5 * sin(Float(i) * 0.05) : 0.9 } }
        let mono = b.firstChannelOnly()
        #expect(mono.format.channelCount == 1)
        #expect(mono.floatChannelData![0][100] == b.floatChannelData![0][100])
        let capture = WhisperCapture(input: nine)
        capture.append(b)
        let out = capture.drain()
        #expect(out.count > 1000)
        #expect((out.map(abs).max() ?? 0) > 0.3)
        #expect((out.map(abs).max() ?? 0) < 0.7)   // channel 0 only, never mixed with the 0.9 reference channels
    }

    @Test func monoPassesThroughUnchanged() throws {
        let one = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let b = try #require(AVAudioPCMBuffer(pcmFormat: one, frameCapacity: 10))
        #expect(b.firstChannelOnly() === b)
    }
}

struct KumoroPlayRoutingTests {
    /// One loop: "play" is never routed by words; the model sees the screen and every tool.
    @MainActor @Test func barePlayGetsNoGameGuidance() async {
        let p = FakePlanner([#"{"say":"Playing it","steps":[],"next":"done"}"#])
        let s = await makeSession(p, actor: RecordingActor())
        s.anchorNow = { .init(pid: 21, app: "Safari", window: 9, title: "Despacito - YouTube", at: 0) }
        s.submit("play despacito")
        await waitUntil { s.goal == nil }
        #expect(p.turns.first.map { !$0.notes.contains(KumoroGamePlan.guidance) } == true)
        await s.end(reason: nil)
    }
}

struct KumoroInvokeWordTests {
    @Test func itsNameAddressesIt() {
        #expect(WakeWordListener.kumoroCommand("Kumo, open Finder.") == "open finder")
        #expect(WakeWordListener.kumoroCommand("Hey Kumo, turn the volume down") == "turn the volume down")
        #expect(WakeWordListener.kumoroCommand("Kumoro, open Finder.") == "open finder")
        #expect(WakeWordListener.kumoroCommand("Kumo") == "")
    }

    @Test func itsNameLaterInASentenceIsNotForIt() {
        #expect(WakeWordListener.kumoroCommand("the sky is blue") == nil)
        #expect(WakeWordListener.kumoroCommand("I watched Kumoro yesterday") == nil)
    }
}

struct KumoroNoiseGuardTests {
    final class Box: @unchecked Sendable { var decoded = 0; var replies: [(String?, Bool)] = [] }

    func sink(_ box: Box) -> KumoroParakeetSink {
        KumoroParakeetSink(pause: 0.5, allowQuick: false, decode: { samples, done in
            if samples != nil { box.decoded += 1 }
            done("Yeah.")
        }, reply: { text, final, _ in box.replies.append((text, final)) })
    }

    @Test func clicksAreNeverTranscribed() {
        let box = Box(), s = sink(box)
        let loud = [Float](repeating: 0.05, count: 320)   // 20 ms click
        let quiet = [Float](repeating: 0, count: 1600)    // 100 ms silence
        var t = 0.0
        for _ in 0..<6 { s.accept(loud, now: t); t += 0.02; s.accept(quiet, now: t); t += 0.1 }
        for _ in 0..<10 { s.accept(quiet, now: t); t += 0.1 }
        #expect(box.decoded == 0)
        #expect(box.replies.last.map { $0.0 == "" && $0.1 } == true)
    }

    @Test func realSpeechIsTranscribed() {
        let box = Box(), s = sink(box)
        let voice = [Float](repeating: 0.05, count: 1600)  // 100 ms of voice
        let quiet = [Float](repeating: 0, count: 1600)
        var t = 0.0
        for _ in 0..<4 { s.accept(voice, now: t); t += 0.1 }
        for _ in 0..<10 { s.accept(quiet, now: t); t += 0.1 }
        #expect(box.decoded >= 1)
        #expect(box.replies.contains { $0.1 && $0.0 == "Yeah." })
    }

    @MainActor @Test func aLoneYeahIsIgnoredUnlessItAnswers() async {
        let p = FakePlanner([#"{"next":"done","reply":"Ok."}"#])
        let s = await makeSession(p, actor: RecordingActor())
        s.heardFinal("Yeah.")
        try? await Task.sleep(for: .milliseconds(200))
        #expect(p.turns.isEmpty)
        #expect(s.goal == nil)
        await s.end(reason: nil)
    }
}

struct KumoroPassageFocusTests {
    @Test func focusPromptIsClickedThenTyped() {
        let p = KumoroTypingPassage()
        let region = CGRect(x: 0, y: 0, width: 1, height: 1)
        p.read([(text: "Click anywhere to focus the window", box: CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.04))], in: region, now: 0)
        guard case .click(let pt)? = p.tick(now: 0.01).first else { Issue.record("no click"); return }
        #expect(abs(pt.x - 0.5) < 0.001 && abs(pt.y - 0.52) < 0.001)
        #expect(p.tick(now: 0.02).isEmpty)
        #expect(KumoroTypingPassage.focusPrompt("Click here or press any key to focus"))
        #expect(!KumoroTypingPassage.focusPrompt("possible point before never"))
    }
}

struct KumoroPassageBlockTests {
    @Test func picksTheBiggestBlockNotTheTopOne() {
        let h: CGFloat = 0.03
        let lines: [(text: String, box: CGRect)] = [
            (text: "Indian Institute of Technology x | GoDaddy Domain", box: CGRect(x: 0.1, y: 0.02, width: 0.6, height: h)),
            (text: "Check out our merch store", box: CGRect(x: 0.3, y: 0.1, width: 0.4, height: h)),
            (text: "which one both still year we problem eye or you", box: CGRect(x: 0.1, y: 0.45, width: 0.8, height: h)),
            (text: "small fact own want small general than want course", box: CGRect(x: 0.1, y: 0.5, width: 0.8, height: h)),
            (text: "contact support github discord twitter", box: CGRect(x: 0.1, y: 0.95, width: 0.6, height: h)),
        ]
        #expect(KumoroTypingPassage.passage(lines)?.words.first == "which")
    }
}
