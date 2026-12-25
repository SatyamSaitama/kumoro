import AVFoundation
import Foundation
import Testing
@testable import Kumoro

private final class ParakeetProbe: @unchecked Sendable {
    let lock = NSLock()
    private var stages: [KumoroSpeechStage] = []
    var progress: [KumoroSpeechStage] { lock.withLock { stages } }
    func report(_ stage: KumoroSpeechStage) { lock.withLock { stages.append(stage) } }
    private var events: [(String?, Bool, TimeInterval?)] = []
    private var pending: (@Sendable (String?) -> Void)?

    func reply(_ text: String?, _ final: Bool, _ end: TimeInterval?) {
        lock.withLock { events.append((text, final, end)) }
    }

    func park(_ callback: @escaping @Sendable (String?) -> Void) { lock.withLock { pending = callback } }
    func release() { lock.withLock { pending }?("yes") }
    var recorded: [(String?, Bool, TimeInterval?)] { lock.withLock { events } }
}

@Suite struct KumoroParakeetTests {
    @Test func physicalFootprintIsReadableForMemoryGuard() throws {
        let bytes = try #require(KumoroParakeet.footprint(ProcessInfo.processInfo.processIdentifier))
        #expect(bytes > 0)
        #expect(KumoroParakeet.recycleBytes < KumoroParakeet.emergencyBytes)
        #expect(KumoroParakeet.idleSeconds <= 60)
    }

    @Test func progressSeparatesSpeechPauseBusyPreviewAndFinal() {
        let probe = ParakeetProbe()
        let sink = KumoroParakeetSink(pause: 1, allowQuick: false, decode: { pcm, reply in
            if pcm == nil { reply("") } else { probe.park(reply) }
        }, progress: { probe.report($0) }, reply: { probe.reply($0, $1, $2) })
        let voice = [Float](repeating: 0.08, count: 1600)
        let quiet = [Float](repeating: 0, count: 1600)
        sink.accept(quiet, now: 0.8)
        sink.accept(voice, now: 1)
        #expect(probe.progress.isEmpty)
        sink.accept(voice, now: 1.1)
        sink.accept(voice, now: 1.25)
        sink.accept(quiet, now: 1.5)
        sink.accept(voice, now: 1.6)
        sink.accept(quiet, now: 1.9)
        sink.accept(quiet, now: 2.7)
        #expect(probe.progress == [.hearing, .pause, .hearing, .pause, .waiting])
        #expect(probe.recorded.isEmpty)
        probe.release()
        sink.accept(quiet, now: 2.8)
        #expect(probe.progress.last == .transcribing)
        #expect(probe.recorded.allSatisfy { !$0.1 })
        probe.release()
        #expect(probe.recorded.filter { $0.1 }.count == 1)
    }

    /// A fan louder than the old limit: speech for a second, then only the fan.
    @Test func noiseAfterYouStopDoesNotKeepItListening() throws {
        final class Heard: @unchecked Sendable { var finals: [Int] = []; var previews = 0 }
        for (mode, voice) in [("voice", 1.5), ("noise only", -1), ("no detector", -2)] {
            let probe = ParakeetProbe(), heard = Heard()
            let sink = KumoroParakeetSink(pause: 0.8, allowQuick: false, decode: { pcm, reply in
                if let pcm { heard.previews += 1; heard.finals.append(pcm.count) }
                reply(pcm == nil ? "" : "open Finder")
            }, detect: { pcm, reply in
                // The test's clock starts at 0 and the window is at most 8 s, so it starts at 0 here too.
                reply(voice == -2 ? .unsupported : voice < 0 ? .none : .ended(min(voice, Double(pcm.count) / 16_000)))
            }, reply: { probe.reply($0, $1, $2) })
            var stopped: Double?
            for i in 1...60 where stopped == nil {
                sink.accept([Float](repeating: 0.01, count: 1600), now: Double(i) / 10)
                if probe.recorded.contains(where: { $0.1 }) { stopped = Double(i) / 10 }
            }
            switch mode {
            case "voice":
                #expect(try #require(stopped) <= 2.5)                     // 0.8 s after the voice, fan or not
                #expect(try #require(heard.finals.last) <= Int(1.8 * 16_000))   // and the fan after it isn't transcribed
            case "noise only": #expect(stopped == nil && heard.previews == 0)   // nothing to transcribe, so no ghost words
            default: #expect(stopped == nil && heard.previews > 0)              // as before: loudness decides
            }
        }
    }

    @Test func briefNoiseDoesNotClaimSpeech() {
        let probe = ParakeetProbe()
        let sink = KumoroParakeetSink(pause: 1, allowQuick: false, decode: { _, reply in reply("") },
            progress: { probe.report($0) }, reply: { probe.reply($0, $1, $2) })
        sink.accept([0.8], now: 1)
        sink.accept([0], now: 2.1)
        #expect(probe.progress.isEmpty)
    }

    @Test func onlyFinalAudioDispatchesAndQuickRequiresACompleteCommand() {
        let speech = [Float](repeating: 0.1, count: 1600)   // 100 ms: real words pass the noise guard
        let silence = [Float](repeating: 0, count: 320)
        for (phrase, quick) in [("open Finder", true), ("yes", false), ("open Finder and", false)] {
            let probe = ParakeetProbe()
            let sink = KumoroParakeetSink(pause: 1, allowQuick: true, decode: { pcm, reply in
                reply(pcm == nil ? "" : phrase)
            }, reply: { probe.reply($0, $1, $2) })
            sink.accept(silence, now: 1)
            sink.accept(speech, now: 2)
            sink.accept(speech, now: 2.25)
            #expect(probe.recorded.count == 1 && probe.recorded.first?.1 == false)
            sink.accept(silence, now: 2.60)
            #expect(probe.recorded.last?.1 == quick)
            sink.accept(silence, now: 3.3)
            sink.accept(silence, now: 4)
            let finals = probe.recorded.filter { $0.1 }
            #expect(finals.count == 1 && finals.first?.2 == 2.25 && finals.first?.0 == phrase)
        }
    }

    @Test func cancelledParakeetCallbackCannotApprove() {
        let probe = ParakeetProbe()
        let sink = KumoroParakeetSink(pause: 1, allowQuick: false, decode: { pcm, reply in
            if pcm == nil { reply("") } else { probe.park(reply) }
        }, reply: { probe.reply($0, $1, $2) })
        sink.accept([Float](repeating: 0.1, count: 2400), now: 1)
        sink.accept([0], now: 2.1)
        sink.end()
        probe.release()
        #expect(probe.recorded.isEmpty)
    }

    @Test func paragraphPauseAndNoSpeech() {
        let probe = ParakeetProbe()
        let sink = KumoroParakeetSink(pause: 1.8, allowQuick: false, decode: { _, reply in reply("open Finder") },
                                       reply: { probe.reply($0, $1, $2) })
        for i in 0..<500 { sink.accept([Float](repeating: 0, count: 320), now: Double(i) / 50) }
        #expect(probe.recorded.isEmpty)
        sink.accept([0.2], now: 11)
        sink.accept([0], now: 12.3)
        #expect(!probe.recorded.contains { $0.1 })
        sink.accept([0.2], now: 12.4)
        sink.accept([0], now: 14.3)
        #expect(probe.recorded.last?.1 == true)
    }

    /// Opt in with offline synthetic recordings (comma-separated), played at normal speed through the real worker.
    /// KUMORO_PARAKEET_LOUDNESS=1 leaves the voice detector out, to compare.
    @Test func parakeetRecordedCommand() async throws {
        let env = ProcessInfo.processInfo.environment
        for path in (env["KUMORO_PARAKEET_SAMPLE"] ?? "").split(separator: ",").map(String.init) { try await record(path, loudness: env["KUMORO_PARAKEET_LOUDNESS"] != nil) }
    }

    private func record(_ path: String, loudness: Bool) async throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let probe = ParakeetProbe()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in KumoroParakeet.shared.decode(nil) { _ in c.resume() } }
        let silero: KumoroParakeetSink.Detect = { KumoroParakeet.shared.voice($0, completion: $1) }
        let sink = KumoroParakeetSink(pause: 0.8, allowQuick: false, detect: loudness ? nil : silero,
                                       reply: { probe.reply($0, $1, $2) })
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024))
        let began = ProcessInfo.processInfo.systemUptime
        while file.framePosition < file.length, !probe.recorded.contains(where: { $0.1 }) {
            try file.read(into: buffer)
            sink.append(buffer)
            let due = began + Double(file.framePosition) / file.processingFormat.sampleRate - ProcessInfo.processInfo.systemUptime
            if due > 0 { try await Task.sleep(for: .seconds(due)) }
        }
        let took = String(format: "%.2f s", ProcessInfo.processInfo.systemUptime - began)
        let stopped = probe.recorded.contains(where: { $0.1 }) ? "answer at " + took : "still listening after " + took
        let text: String = probe.recorded.last?.0 ?? "-"
        print("LISTEN", (path as NSString).lastPathComponent, stopped, "previews", probe.recorded.count, text)
        for _ in 0..<600 {
            if probe.recorded.contains(where: { $0.1 }) { break }
            sink.accept([Float](repeating: 0, count: 800), now: ProcessInfo.processInfo.systemUptime)
            try await Task.sleep(for: .milliseconds(50))
        }
        let final = try #require(probe.recorded.last { $0.1 })
        let words = try #require(final.0)
        #expect(final.2 != nil)
        guard words.lowercased().contains("show numbers") else { return }   // the wake-word recording
        let command = try #require(WakeWordListener.kumoroCommand(words))
        #expect(command.contains("open finder") && command.contains("show numbers"))
        #expect(command.contains("click number three") || command.contains("click number 3"))
    }
}

extension KumoroParakeetTests {
    @Test func sustainedQuietSpeechIsRecognized() {
        let probe = ParakeetProbe()
        let sink = KumoroParakeetSink(pause: 0.5, allowQuick: false, decode: { samples, reply in
            if let samples { #expect(samples.map { abs($0) }.max() ?? 0 > 0.002) }
            reply(samples == nil ? "" : "open Chrome")
        }, reply: { probe.reply($0, $1, $2) })
        let voice = [Float](repeating: 0.002, count: 1600)
        let quiet = [Float](repeating: 0, count: 1600)
        for i in 0..<4 { sink.accept(voice, now: 1 + Double(i) / 10) }
        for i in 0..<8 { sink.accept(quiet, now: 1.4 + Double(i) / 10) }
        #expect(probe.recorded.contains { $0.1 && $0.0 == "open Chrome" })
    }
}
