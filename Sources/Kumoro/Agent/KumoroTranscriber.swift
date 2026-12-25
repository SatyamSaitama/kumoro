import AVFoundation
import Speech

/// Where the microphone's audio goes for one utterance.
protocol KumoroAudioSink: AnyObject, Sendable {
    func append(_ buffer: AVAudioPCMBuffer)
    /// No more audio for this utterance (its text has already been taken or isn't wanted).
    func end()
}

/// The older recognizer (`SFSpeechRecognizer`): the fallback where the newer model isn't available.
final class KumoroLegacySink: KumoroAudioSink, @unchecked Sendable {
    let request: SFSpeechAudioBufferRecognitionRequest
    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
    func end() { request.endAudio() }
}

#if compiler(>=6.2)   // the tools that know macOS 26
/// Apple's newer on-device speech model (`SpeechTranscriber`, macOS 26): the one behind transcription in Notes and
/// Voice Memos, much better on natural speech and accents than the old dictation recognizer. Audio stays on the Mac.
@available(macOS 26.0, *)
enum KumoroModernSpeech {
    /// The installed locale to use, nil when the model or its language isn't installed (then: the old recognizer).
    @MainActor private(set) static var locale: Locale?
    @MainActor private(set) static var resolved = false
    /// Set when the model fails at run time: the rest of this launch uses the old recognizer.
    @MainActor static var failed = false

    @MainActor static func resolve() async {
        guard !resolved else { return }
        defer { resolved = true }
        guard SpeechTranscriber.isAvailable else { return }
        var match = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        if match == nil { match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let wanted = match else { return }
        let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
        if installed.contains(wanted.identifier(.bcp47)) { locale = wanted }
        Log.app.notice("kumoro voice: SpeechTranscriber \(locale == nil ? "not installed" : "ready", privacy: .public) for \(wanted.identifier(.bcp47), privacy: .public)")
    }
}

/// One utterance through `SpeechAnalyzer` + `SpeechTranscriber`. Mic buffers are queued until the analyzer is ready,
/// converted to its format, and the text so far (finished segments plus the one still changing) is reported as it grows.
@available(macOS 26.0, *)
final class KumoroModernSink: KumoroAudioSink, @unchecked Sendable {
    private let raw: AsyncStream<AVAudioPCMBuffer>.Continuation
    private let lock = NSLock()
    private var work: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var ended = false
    private var finishing = false
    private var latest = ""
    private var complete = false
    private var finished: CheckedContinuation<String, Never>?

    /// `onText(text)` with everything heard so far; `onFail` if the model can't run.
    init(locale: Locale, vocabulary: [String],
         onText: @escaping @Sendable (String) -> Void, onFail: @escaping @Sendable (String) -> Void) {
        let (rawStream, raw) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        self.raw = raw
        work = Task.detached(priority: .userInitiated) { [weak self] in
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                                reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            let analyzer = SpeechAnalyzer(modules: [transcriber],
                                          options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            guard let self else { return }
            let cancelledEarly = self.lock.withLock { () -> Bool in self.analyzer = analyzer; return self.ended }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                onFail("no audio format"); return
            }
            do {
                if !vocabulary.isEmpty {
                    let context = AnalysisContext()
                    context.contextualStrings[.general] = vocabulary
                    try await analyzer.setContext(context)
                }
                try await analyzer.prepareToAnalyze(in: format)
            } catch {
                onFail(String(describing: error)); return
            }
            if cancelledEarly || Task.isCancelled { await analyzer.cancelAndFinishNow(); return }
            let (inputs, input) = AsyncStream<AnalyzerInput>.makeStream()
            let results = Task {
                var done = ""
                do {
                    for try await r in transcriber.results {
                        let piece = String(r.text.characters).trimmingCharacters(in: .whitespaces)
                        let now = [done, piece].filter { !$0.isEmpty }.joined(separator: " ")
                        if r.isFinal { done = now }
                        self.lock.withLock { self.latest = now; self.complete = r.isFinal }
                        onText(now)
                    }
                } catch is CancellationError {
                } catch {
                    onFail(String(describing: error))
                }
            }
            do { try await analyzer.start(inputSequence: inputs) } catch { onFail(String(describing: error)); results.cancel(); return }
            var converter: AVAudioConverter?
            for await buffer in rawStream {
                if Task.isCancelled { break }
                if converter == nil || converter?.inputFormat != buffer.format {
                    converter = AVAudioConverter(from: buffer.format, to: format)
                }
                guard let converted = Self.convert(buffer, with: converter, to: format) else { continue }
                input.yield(AnalyzerInput(buffer: converted))
            }
            input.finish()
            if self.lock.withLock({ self.finishing }) {
                // The sentence is over: have the model finalize its last words, then hand back the whole text.
                do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
                catch { results.cancel(); self.deliver(valid: false); return }
                _ = await results.result
            } else {
                await analyzer.cancelAndFinishNow()
                results.cancel()
            }
            self.deliver()
        }
    }

    /// Ends the utterance and returns its finalized text (or nothing, after `timeout`).
    func finish(timeout: Duration = .milliseconds(1500)) async -> String {
        let text = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            lock.withLock { finishing = true; ended = true; finished = c }
            raw.finish()
            if work == nil { deliver() }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.deliver(valid: false)
            }
        }
        return text
    }

    private func deliver(valid: Bool = true) {
        let (c, text) = lock.withLock { () -> (CheckedContinuation<String, Never>?, String) in
            defer { finished = nil }
            return (finished, valid && complete ? latest : "")
        }
        c?.resume(returning: text)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        // The tap reuses its buffers: keep a copy until the analyzer reads it.
        guard let copy = Self.copy(buffer) else { return }
        raw.yield(copy)
    }

    func end() {
        lock.withLock { ended = true }
        raw.finish()
    }

    private static func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let c = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength) else { return nil }
        c.frameLength = b.frameLength
        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: b.audioBufferList))
        let dst = UnsafeMutableAudioBufferListPointer(c.mutableAudioBufferList)
        for (s, d) in zip(src, dst) {
            guard let sp = s.mData, let dp = d.mData else { continue }
            memcpy(dp, sp, Int(min(s.mDataByteSize, d.mDataByteSize)))
        }
        return c
    }

    private static func convert(_ b: AVAudioPCMBuffer, with converter: AVAudioConverter?, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if b.format == format { return b }
        guard let converter else { return nil }
        let ratio = format.sampleRate / b.format.sampleRate
        let capacity = AVAudioFrameCount((Double(b.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if given { inputStatus.pointee = .noDataNow; return nil }
            given = true
            inputStatus.pointee = .haveData
            return b
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }
}
#else
/// Built with older tools: the newer model is never offered, so the older recognizer listens.
@available(macOS 26.0, *)
@MainActor enum KumoroModernSpeech {
    static let locale: Locale? = nil
    static let resolved = true
    static var failed = false
    static func resolve() async {}
}

@available(macOS 26.0, *)
final class KumoroModernSink: KumoroAudioSink, @unchecked Sendable {
    init(locale: Locale, vocabulary: [String], onText: @escaping @Sendable (String) -> Void, onFail: @escaping @Sendable (String) -> Void) {}
    func finish(timeout: Duration = .zero) async -> String { "" }
    func append(_ buffer: AVAudioPCMBuffer) {}
    func end() {}
}
#endif
