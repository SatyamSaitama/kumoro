import AVFoundation
import Foundation
import ScreenCaptureKit
import Speech

/// Live, on-device transcription of one audio source. Recognition restarts every ~50 s (long sessions slow down and
/// can stop), and each finished stretch is handed over with the time it started.
final class LiveTranscriber: @unchecked Sendable {
    private final class Segment { var text = ""; var emitted = false; let start: Date; init(_ s: Date) { start = s } }
    private let lock = NSLock()
    private let recognizer: SFSpeechRecognizer
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var segment: Segment?
    private var tasks: [SFSpeechRecognitionTask] = []
    private let onText: @Sendable (String, Date) -> Void

    init?(locale: Locale?, onText: @escaping @Sendable (String, Date) -> Void) {
        guard let r = SFSpeechRecognizer(locale: locale ?? .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              r.isAvailable, r.supportsOnDeviceRecognition else { return nil }
        recognizer = r
        self.onText = onText
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        if request == nil || Date().timeIntervalSince(segment?.start ?? .distantPast) > 50 { rotate() }
        request?.append(buffer)
    }

    /// Ends the current stretch (its final text still arrives) and starts a new one. Call with the lock held.
    private func rotate() {
        request?.endAudio()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        req.addsPunctuation = true
        let seg = Segment(Date())
        let emit = onText
        let task = recognizer.recognitionTask(with: req) { result, error in
            if let result {
                seg.text = result.bestTranscription.formattedString
                if result.isFinal, !seg.emitted {
                    seg.emitted = true
                    if !seg.text.isEmpty { emit(seg.text, seg.start) }
                }
            }
            if error != nil, !seg.emitted {   // ended without a final result: keep what was heard
                seg.emitted = true
                if !seg.text.isEmpty { emit(seg.text, seg.start) }
            }
        }
        request = req
        segment = seg
        tasks = tasks.filter { $0.state == .running || $0.state == .finishing } + [task]
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        request?.endAudio()
        request = nil
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        tasks.forEach { $0.cancel() }
        tasks = []
        request = nil
    }

    /// A mono copy of channel 0 (recognition is happiest with one channel).
    static func mono(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard b.format.channelCount > 1, b.format.commonFormat == .pcmFormatFloat32, !b.format.isInterleaved,
              let src = b.floatChannelData,
              let fmt = AVAudioFormat(standardFormatWithSampleRate: b.format.sampleRate, channels: 1),
              let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: b.frameLength),
              let dst = out.floatChannelData else { return b }
        out.frameLength = b.frameLength
        dst[0].update(from: src[0], count: Int(b.frameLength))
        return out
    }
}

/// Meeting notes: transcribes the meeting on this Mac — other people through the Mac's sound output (ScreenCaptureKit
/// audio), you through the mic — with nothing sent anywhere. Audio isn't saved, only the text.
/// (System-audio capture follows OpenClicky's Meeting Notes.)
@MainActor
final class MeetingRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Line: Codable, Equatable { var at: Date; var who: String; var text: String }

    private(set) var running = false
    private(set) var startedAt = Date()
    private(set) var lastHeard = Date()
    private(set) var lines: [Line] = []
    private(set) var capturingSystemAudio = false
    private var stream: SCStream?
    private var them: LiveTranscriber?
    private var me: LiveTranscriber?
    private let mic = MicSource()
    private let audioQueue = DispatchQueue(label: "meeting.system-audio", qos: .userInitiated)

    /// Starts transcribing. Throws with a plain reason if nothing could be captured.
    func start(includeMic: Bool, systemAudio: Bool, locale: Locale?) async throws {
        guard !running else { return }
        lines = []
        startedAt = Date()
        lastHeard = Date()
        let add: @Sendable (String, String, Date) -> Void = { who, text, at in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.heard(who, text, at) } }
        }
        if systemAudio, let t = LiveTranscriber(locale: locale, onText: { add("Them", $0, $1) }) {
            do {
                themBox.value = t   // before capture starts, so the first buffers aren't lost
                try await startSystemAudio()
                them = t
                capturingSystemAudio = true
            } catch {
                themBox.value = nil
                capturingSystemAudio = false
                if !includeMic { throw error }
            }
        }
        if includeMic, let t = LiveTranscriber(locale: locale, onText: { add("Me", $0, $1) }) {
            if (try? mic.prepare(uid: AppState.shared.settings.inputDeviceUID)) != nil {
                if (try? mic.start(bufferSize: 4096) { buf in t.append(LiveTranscriber.mono(buf)) }) != nil { me = t } else { mic.stop() }
            }
        }
        guard them != nil || me != nil else {
            throw NSError(domain: "MeetingRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "On-device speech recognition isn't available for this language, so I can't take notes without sending audio away."])
        }
        running = true
    }

    private func startSystemAudio() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw NSError(domain: "MeetingRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "No display to capture the Mac's sound from."])
        }
        let config = SCStreamConfiguration()
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true   // not our own voice replies
        config.sampleRate = 48_000
        config.channelCount = 2
        let s = SCStream(filter: try ScreenPrivacy.displayFilter(display, content: content), configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        try await s.startCapture()
        stream = s
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, CMSampleBufferDataIsReady(sampleBuffer), let pcm = Self.pcm(from: sampleBuffer) else { return }
        themBox.value?.append(LiveTranscriber.mono(pcm))
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.capturingSystemAudio = false } }
    }

    /// The system-audio transcriber, readable from the capture queue.
    private nonisolated let themBox = Box<LiveTranscriber>()
    final class Box<T: AnyObject>: @unchecked Sendable {
        private let lock = NSLock()
        private var v: T?
        var value: T? {
            get { lock.lock(); defer { lock.unlock() }; return v }
            set { lock.lock(); v = newValue; lock.unlock() }
        }
    }

    private func heard(_ who: String, _ text: String, _ at: Date) {
        guard running || !lines.isEmpty || them != nil || me != nil else { return }
        lines.append(Line(at: at, who: who, text: text))
        lines.sort { $0.at < $1.at }
        lastHeard = Date()
    }

    /// Stops capturing and waits a moment for the last words to be recognized.
    func stop() async -> [Line] {
        guard running else { return lines }
        running = false
        if let s = stream { try? await s.stopCapture() }
        stream = nil
        themBox.value = nil
        mic.stop()
        them?.finish(); me?.finish()
        try? await Task.sleep(for: .seconds(2))
        them?.cancel(); me?.cancel()
        them = nil; me = nil
        capturingSystemAudio = false
        return Self.dedupe(lines)
    }

    /// The transcript so far, "[12:04] Them: …".
    func transcript(_ ls: [Line]? = nil) -> String {
        (ls ?? lines).map { l in
            let s = Int(l.at.timeIntervalSince(startedAt))
            return "[\(s / 60):\(String(format: "%02d", s % 60))] \(l.who): \(l.text)"
        }.joined(separator: "\n")
    }

    /// Without headphones the mic hears the other people too: drop "Me" lines that mostly repeat a nearby "Them" line.
    nonisolated static func dedupe(_ lines: [Line]) -> [Line] {
        func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }) }
        let theirs = lines.filter { $0.who == "Them" }
        return lines.filter { l in
            guard l.who == "Me" else { return true }
            let w = words(l.text)
            guard w.count >= 3 else { return true }
            return !theirs.contains { t in
                abs(t.at.timeIntervalSince(l.at)) < 60 && Double(w.intersection(words(t.text)).count) / Double(w.count) > 0.6
            }
        }
    }

    nonisolated private static func pcm(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return nil }
        var sd = asbd.pointee
        guard let format = AVAudioFormat(streamDescription: &sd) else { return nil }
        let n = CMSampleBufferGetNumSamples(sampleBuffer)
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(n), into: buf.mutableAudioBufferList)
        return status == noErr ? buf : nil
    }
}
