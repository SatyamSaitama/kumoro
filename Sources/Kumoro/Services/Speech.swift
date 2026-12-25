import AVFoundation
import Observation
import Speech

enum SpeechError: LocalizedError {
    case unavailable, onDeviceUnavailable, noInput
    var errorDescription: String? {
        switch self {
        case .unavailable: "Speech recognition isn’t available for your language right now."
        case .onDeviceUnavailable: "On-device recognition isn’t available for your language. Audio was not sent anywhere. You can allow server recognition in Settings › Voice."
        case .noInput: "No microphone input device was found."
        }
    }
}

/// Push-to-talk capture + speech output. Records only between begin/end calls.
@MainActor @Observable
final class SpeechController: NSObject, AVSpeechSynthesizerDelegate {
    private(set) var state: VoiceState = .idle {
        didSet {
            if state != oldValue { AppState.shared.speechStateChanged(state) }
            if state != .speaking && state != .paused { finishPlayback() }
        }
    }
    private(set) var lastError: String?
    private(set) var liveTranscript = ""
    /// Smoothed microphone loudness (0…1) while listening; drives the cursor waveform.
    private(set) var inputLevel: CGFloat = 0

    // Captions: what's being said right now and how far along the voice is.
    private(set) var captionText = ""
    private(set) var captionStart: Date?
    private(set) var captionRate: Double = 13          // characters per second (refined once the audio length is known)
    private(set) var captionExact: Int?                // exact spoken position from the system voice

    /// Characters of `captionText` spoken so far.
    func captionProgress(at date: Date) -> Int {
        if let e = captionExact { return min(captionText.count, e) }
        guard let start = captionStart else { return 0 }
        return min(captionText.count, Int(date.timeIntervalSince(start) * captionRate))
    }

    private func beginCaption(_ text: String) {
        captionText = text
        captionExact = nil
        captionStart = nil
        captionRate = 13
    }

    @ObservationIgnored var onFinalTranscript: ((String) -> Void)?
    @ObservationIgnored private let mic = MicSource()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var currentUtterance: AVSpeechUtterance?
    @ObservationIgnored private var playbackCompletion: (() -> Void)?

    private func finishPlayback() {
        let completion = playbackCompletion
        playbackCompletion = nil
        completion?()
    }
    @ObservationIgnored private var finishTimer: Task<Void, Never>?
    @ObservationIgnored private let vibe = StreamingVoicePlayer()
    @ObservationIgnored private var usingVibe = false
    @ObservationIgnored private var whisperCapture: WhisperCapture?
    @ObservationIgnored private var whisperVocabulary: [String] = []

    override init() {
        super.init()
        synth.delegate = self
        vibe.onFinish = { [weak self] in
            guard let self, self.usingVibe else { return }
            self.usingVibe = false
            if self.speakNextQueued() { return }
            if self.state == .speaking || self.state == .paused { self.state = .idle }
        }
        vibe.onStart = { [weak self] in self?.captionStart = Date() }
        vibe.onDuration = { [weak self] secs in
            guard let self, secs > 0.3 else { return }
            self.captionRate = Double(self.captionText.count) / secs
        }
        vibe.onError = { [weak self] msg in
            // Fall back to the system voice rather than going silent.
            guard let self else { return }
            self.usingVibe = false
            AppState.shared.record("voice.vibevoice_error", "")
            if self.state == .speaking, let text = self.lastSpoken { self.speakSystem(text, voiceIdentifier: AppState.shared.settings.voiceIdentifier, rate: AppState.shared.settings.speechRate) }
            _ = msg
        }
    }

    @ObservationIgnored private var lastSpoken: String?
    @ObservationIgnored private var queue: [String] = []

    /// Speaks after whatever is currently being said (used to start talking before a reply is complete).
    func enqueue(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if state == .speaking || state == .paused { queue.append(t) } else { speak(t, voiceIdentifier: AppState.shared.settings.voiceIdentifier) }
    }

    private func speakNextQueued() -> Bool {
        guard !queue.isEmpty else { return false }
        let next = queue.removeFirst()
        speak(next, voiceIdentifier: AppState.shared.settings.voiceIdentifier, keepQueue: true)
        return true
    }

    var isRecording: Bool { state == .listening }

    func beginListening(allowServer: Bool, localeID: String? = nil, deviceUID: String? = nil, vocabulary: [String] = [],
                        whisper: Bool = false) throws {
        guard state != .listening, state != .transcribing else { return }
        if state == .speaking || state == .paused { stopSpeaking() }
        lastError = nil
        liveTranscript = ""

        if whisper {
            // Local faster-whisper: record 16 kHz mono while held, transcribe on release.
            guard let format = try? mic.prepare(uid: deviceUID) else { throw SpeechError.noInput }
            let capture = WhisperCapture(input: format)
            try mic.start(bufferSize: 2048) { [weak self] buffer in
                capture.append(buffer)
                let level = micLevel(buffer)
                DispatchQueue.main.async { self?.meter(level) }
            }
            whisperCapture = capture
            whisperVocabulary = vocabulary
            state = .listening
            UISound.listenStart.play()
            return
        }

        let locale = localeID.map { Locale(identifier: $0) } ?? .current
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else { throw SpeechError.unavailable }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if !vocabulary.isEmpty { req.contextualStrings = vocabulary }
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        } else if !allowServer {
            throw SpeechError.onDeviceUnavailable
        }

        guard (try? mic.prepare(uid: deviceUID)) != nil else { throw SpeechError.noInput }
        try mic.start(bufferSize: 1024) { [weak self] buffer in
            req.append(buffer)
            let level = micLevel(buffer)
            DispatchQueue.main.async { self?.meter(level) }
        }

        request = req
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let message = error?.localizedDescription
            DispatchQueue.main.async { self?.handle(text: text, isFinal: isFinal, error: message) }
        }
        state = .listening
        UISound.listenStart.play()
    }

    /// Push-to-talk released: stop capturing and wait for the final transcript.
    func endListening() {
        guard state == .listening else { return }
        UISound.listenEnd.play()
        if let capture = whisperCapture {
            stopEngine()
            whisperCapture = nil
            state = .transcribing
            let samples = capture.samples()
            let vocab = whisperVocabulary
            finishTimer = Task { [weak self] in
                do {
                    let text = try await VoiceServer.shared.transcribe(samples, vocabulary: vocab)
                    guard let self, self.state == .transcribing else { return }
                    self.deliver(text)
                } catch {
                    guard let self, self.state == .transcribing else { return }
                    self.lastError = "My local speech engine couldn't make that out. Try again, or switch to Apple speech in Settings › Voice."
                    self.state = .error
                }
            }
            return
        }
        stopEngine()
        request?.endAudio()
        state = .transcribing
        // On-device recognition has usually heard everything by now; don't wait long for its "final" flag.
        finishTimer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, self.state == .transcribing, !self.liveTranscript.isEmpty else {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.state == .transcribing else { return }
                self.deliver(self.liveTranscript)
                return
            }
            self.deliver(self.liveTranscript)
        }
    }

    func cancelListening() {
        whisperCapture = nil
        task?.cancel()
        stopEngine()
        finishTimer?.cancel()
        task = nil; request = nil
        liveTranscript = ""
        state = .idle
    }

    private func stopEngine() {
        mic.stop()
        inputLevel = 0
    }

    private func meter(_ level: Float) {
        guard state == .listening else { return }
        let v = CGFloat(level)
        // Fast attack, slower release, so the bars jump with the voice and settle gently.
        inputLevel = v > inputLevel ? inputLevel * 0.35 + v * 0.65 : inputLevel * 0.72 + v * 0.28
    }

    private func handle(text: String?, isFinal: Bool, error: String?) {
        guard state == .listening || state == .transcribing else { return }
        if let text { liveTranscript = text }
        if isFinal { deliver(liveTranscript); return }
        if let error {
            if !liveTranscript.isEmpty { deliver(liveTranscript); return }
            stopEngine()
            task = nil; request = nil
            lastError = error.contains("1110") || error.lowercased().contains("no speech") ? "I didn't catch anything. Hold the keys and try again." : "I couldn't make out what you said. Try again?"
            state = .error
        }
    }

    private func deliver(_ text: String) {
        finishTimer?.cancel()
        task = nil; request = nil
        state = .idle
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        liveTranscript = ""
        if t.isEmpty { lastError = "I didn't catch anything. Hold the keys and try again."; state = .error; return }
        onFinalTranscript?(t)
    }

    func fail(_ message: String) {
        cancelListening()
        lastError = message
        state = .error
    }

    func clearError() { if state == .error { state = .idle; lastError = nil } }

    // MARK: speech output

    func speak(_ text: String, voiceIdentifier: String?, rate: Double? = nil, keepQueue: Bool = false,
               completion: (() -> Void)? = nil) {
        let rate = rate ?? AppState.shared.settings.speechRate
        guard !text.isEmpty, state != .listening else { completion?(); return }
        finishPlayback()
        playbackCompletion = completion
        if !keepQueue { queue.removeAll() }
        lastSpoken = text
        let s = AppState.shared.settings
        beginCaption(text)
        if s.ttsEngine == .local && VoiceServer.shared.ttsReady {
            currentUtterance = nil
            synth.stopSpeaking(at: .immediate)
            usingVibe = true
            state = .speaking
            vibe.speak(text, voice: s.vibeVoice)
            return
        }
        speakSystem(text, voiceIdentifier: voiceIdentifier, rate: rate)
    }

    /// Speaks in a specific voice (calls): a VibeVoice speaker when local voices are on, else a matching system voice.
    func speakAs(_ text: String, vibeVoice: String?, systemVoice: String?) {
        let s = AppState.shared.settings
        guard let v = vibeVoice, s.ttsEngine == .local, VoiceServer.shared.ttsReady else {
            speak(text, voiceIdentifier: systemVoice ?? s.voiceIdentifier)
            return
        }
        guard !text.isEmpty, state != .listening else { return }
        finishPlayback()
        currentUtterance = nil
        queue.removeAll()
        lastSpoken = text
        beginCaption(text)
        synth.stopSpeaking(at: .immediate)
        usingVibe = true
        vibe.speak(text, voice: v)
        state = .speaking
    }

    /// Previews a VibeVoice voice regardless of the current engine choice.
    func previewLocal(_ text: String, voice: String) {
        guard VoiceServer.shared.ttsReady, state != .listening else { return }
        finishPlayback()
        currentUtterance = nil
        synth.stopSpeaking(at: .immediate)
        lastSpoken = text
        usingVibe = true
        vibe.speak(text, voice: voice)
        state = .speaking
    }

    private func speakSystem(_ text: String, voiceIdentifier: String?, rate: Double) {
        vibe.stop()
        usingVibe = false
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        if let id = voiceIdentifier, let v = AVSpeechSynthesisVoice(identifier: id) { u.voice = v }
        u.rate = Float(max(Double(AVSpeechUtteranceMinimumSpeechRate),
                           min(Double(AVSpeechUtteranceMaximumSpeechRate), Double(AVSpeechUtteranceDefaultSpeechRate) * rate)))
        currentUtterance = u
        synth.speak(u)
        state = .speaking
    }

    func pauseSpeaking() {
        if usingVibe, state == .speaking { vibe.pause(); state = .paused; return }
        if state == .speaking, synth.pauseSpeaking(at: .word) { state = .paused }
    }

    func resumeSpeaking() {
        if usingVibe, state == .paused { vibe.resume(); state = .speaking; return }
        if state == .paused, synth.continueSpeaking() { state = .speaking }
    }

    func stopSpeaking() {
        currentUtterance = nil
        queue.removeAll()
        vibe.stop()
        usingVibe = false
        synth.stopSpeaking(at: .immediate)
        if state == .speaking || state == .paused { state = .idle }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        Task { @MainActor in self.captionStart = Date() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        Task { @MainActor in self.captionExact = r.location + r.length }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === u else { return }
            self.currentUtterance = nil
            if self.speakNextQueued() { return }
            if self.state == .speaking { self.state = .idle }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === u else { return }
            self.currentUtterance = nil
            if self.state == .speaking || self.state == .paused { self.state = .idle }
        }
    }

    static var voices: [AVSpeechSynthesisVoice] {
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(lang) }
            .sorted { $0.name < $1.name }
    }
}


extension AVAudioPCMBuffer {
    /// macOS voice processing (echo cancellation) delivers several deinterleaved channels, with the cleaned voice
    /// in channel 0. AVAudioConverter can't map that layout to mono (it returns nil, so nothing is heard), and a
    /// mixdown would dilute the voice with the reference channels. Keep channel 0 only. Mono buffers pass through.
    func firstChannelOnly() -> AVAudioPCMBuffer {
        guard format.channelCount > 1, !format.isInterleaved, format.commonFormat == .pcmFormatFloat32,
              let src = floatChannelData,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: max(frameLength, 1)),
              let dst = out.floatChannelData else { return self }
        out.frameLength = frameLength
        dst[0].update(from: src[0], count: Int(frameLength))
        return out
    }

    static func monoFormat(_ format: AVAudioFormat) -> AVAudioFormat {
        guard format.channelCount > 1, !format.isInterleaved, format.commonFormat == .pcmFormatFloat32 else { return format }
        return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false) ?? format
    }
}

/// Collects microphone audio as 16 kHz mono float32 for Whisper. Called on the audio thread.
final class WhisperCapture: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var buffer: [Float] = []
    private let lock = NSLock()

    init(input: AVAudioFormat) {
        converter = AVAudioConverter(from: AVAudioPCMBuffer.monoFormat(input), to: out)
    }

    func append(_ input: AVAudioPCMBuffer) {
        guard let converter else { return }
        let b = input.firstChannelOnly()
        let ratio = out.sampleRate / b.format.sampleRate
        let cap = AVAudioFrameCount(Double(b.frameLength) * ratio + 32)
        guard let dst = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: dst, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return b
        }
        guard err == nil, let ch = dst.floatChannelData?[0] else { return }
        lock.lock()
        if buffer.count < 16_000 * 120 { buffer.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(dst.frameLength))) }
        lock.unlock()
    }

    /// Stream resampled PCM to local recognizers without retaining prior chunks.
    func drain() -> [Float] {
        lock.withLock {
            defer { buffer = [] }
            return buffer
        }
    }

    func samples() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return buffer
    }
}

/// RMS loudness of a tap buffer mapped to 0…1 (roughly −50 dB → 0, −10 dB → 1). Runs on the audio thread.
private func micLevel(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
    let n = Int(buffer.frameLength)
    var sum: Float = 0
    for i in 0..<n { sum += ch[i] * ch[i] }
    let db = 10 * log10(max(sum / Float(n), 1e-10))
    return max(0, min(1, (db + 50) / 40))
}
