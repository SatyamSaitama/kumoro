import AVFoundation
import Foundation

/// A single warm MLX process shared by standby and live recognition. The only
/// transport is a pair of anonymous pipes. All blocking IO runs off the UI thread.
final class KumoroParakeet: @unchecked Sendable {
    static let shared = KumoroParakeet()
    private let queue = DispatchQueue(label: "Kumoro.Parakeet", qos: .userInitiated)
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var idle: DispatchWorkItem?

    // Footprint counts compressed and GPU-backed memory that RSS can miss.
    static func footprint(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v0()
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        return status == 0 ? info.ri_phys_footprint : nil
    }

    static let recycleBytes: UInt64 = 2560 * 1024 * 1024
    static let emergencyBytes: UInt64 = 4096 * 1024 * 1024
    static let idleSeconds = 60

    /// Serialize with reads so a pressure notification cannot truncate a reply.
    func unload() {
        queue.async { [weak self] in self?.shutdown() }
    }

    enum Problem: LocalizedError {
        case unavailable
        var errorDescription: String? {
            "Parakeet couldn’t start. Install Parakeet in Kumoro settings or select Apple Speech."
        }
    }

    static var script: URL {
        Bundle.main.url(forResource: "parakeet", withExtension: "py") ??
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/parakeet.py")
    }

    /// The environment Kumoro makes itself.
    static var ownEnvironment: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kumoro/parakeet-env", isDirectory: true)
    }

    /// `voice-env` was made by hand on Macs that had Parakeet before Kumoro could install it.
    static var python: URL {
        let old = ownEnvironment.deletingLastPathComponent().appendingPathComponent("voice-env/bin/python")
        return FileManager.default.isExecutableFile(atPath: old.path) ? old : ownEnvironment.appendingPathComponent("bin/python")
    }

    /// Its Python and its model are both here, so it can be used right now.
    static var ready: Bool {
        guard FileManager.default.isExecutableFile(atPath: python.path), installedSnapshot() != nil else { return false }
        // Python arrives long before the packages do, so a half-made environment has to say it was finished.
        return !python.path.hasPrefix(ownEnvironment.path) || FileManager.default.fileExists(atPath: finishedMark.path)
    }
    /// It stopped answering a moment ago: Apple Speech takes over, and Parakeet gets another chance later.
    nonisolated(unsafe) private static var failedAt: Date?
    static var struggling: Bool { failedAt.map { Date().timeIntervalSince($0) < 600 } ?? false }
    static func noteFailure() {
        failedAt = Date()
        Log.app.notice("kumoro voice: Parakeet stopped answering; Apple Speech takes over")
    }
    static func forgetFailure() { failedAt = nil }
    static var speaksMark: URL { ownEnvironment.appendingPathComponent("kumoro-speaks") }
    /// Kokoro can be started from the same environment.
    static var speaks: Bool {
        FileManager.default.isExecutableFile(atPath: python.path)
            && (!python.path.hasPrefix(ownEnvironment.path) || FileManager.default.fileExists(atPath: speaksMark.path))
    }
    static var finishedMark: URL { ownEnvironment.appendingPathComponent("kumoro-ready") }

    /// Until someone chooses: Parakeet where its Python environment exists, Apple Speech on a Mac that never set it up.
    static func defaultEngine(python: URL) -> String {
        FileManager.default.isExecutableFile(atPath: python.path) ? "parakeet" : "apple"
    }

    static let missingPython: Int32 = -1
    static let repo = "models--mlx-community--parakeet-tdt-0.6b-v3"
    static let revision = "ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15"

    /// The pinned snapshot in the Hugging Face cache, if it has been downloaded.
    static func installedSnapshot(environment: [String: String] = ProcessInfo.processInfo.environment,
                                  home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let folder = modelFolder(environment: environment, home: home).appendingPathComponent("snapshots").appendingPathComponent(revision)
        let config = folder.appendingPathComponent("config.json"), weights = folder.appendingPathComponent("model.safetensors")
        return [config, weights].allSatisfy { FileManager.default.fileExists(atPath: $0.path) } ? folder : nil
    }

    /// How much of the model is on disk so far, unfinished files included.
    static func downloadedBytes() -> Int64 {
        let blobs = modelFolder().appendingPathComponent("blobs")
        let files = (try? FileManager.default.contentsOfDirectory(at: blobs, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private static func modelFolder(environment: [String: String] = ProcessInfo.processInfo.environment,
                                    home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let hub: URL
        if let cache = environment["HF_HUB_CACHE"], !cache.isEmpty { hub = URL(fileURLWithPath: cache) }
        else if let root = environment["HF_HOME"], !root.isEmpty { hub = URL(fileURLWithPath: root).appendingPathComponent("hub") }
        else { hub = home.appendingPathComponent(".cache/huggingface/hub") }
        return hub.appendingPathComponent(repo)
    }

    /// One plain sentence for the settings row. `detail` is the worker's last stderr line.
    static func installProblem(code: Int32, detail: String?) -> String {
        let extra = detail.map { " (\($0.prefix(160)))" } ?? ""
        switch code {
        case missingPython:
            return "No voice environment at \(python.deletingLastPathComponent().deletingLastPathComponent().path). Create it with Python 3.12 and install mlx-audio 0.5.6, then retry."
        case 3: return "The voice environment is missing MLX Audio. Run: \"\(python.path)\" -m pip install 'mlx-audio==0.5.6', then retry." + extra
        case 4: return "Parakeet couldn’t download. Check the network connection and free disk space (about 2.5 GB), then retry." + extra
        case 5: return "Parakeet downloaded but didn’t load. Update MLX Audio to 0.5.6 or select Apple Speech." + extra
        default: return "Parakeet setup failed with code \(code). Check the voice environment, then retry." + extra
        }
    }

    static func lastLine(_ data: Data) -> String? {
        String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last(where: { !$0.isEmpty })
    }

    private func read(_ count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let part = try output?.read(upToCount: count - result.count), !part.isEmpty else { throw Problem.unavailable }
            result.append(part)
        }
        return result
    }

    private func shutdown() {
        idle?.cancel()
        try? input?.close()
        try? output?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
        output = nil
    }

    private func start() throws {
        if process?.isRunning == true { return }
        shutdown()
        let p = Process(), request = Pipe(), reply = Pipe()
        p.executableURL = Self.python
        p.arguments = ["-I", Self.script.path]
        p.standardInput = request
        p.standardOutput = reply
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        input = request.fileHandleForWriting.survivingClosedReader()
        output = reply.fileHandleForReading
    }

    /// Stops a worker that hangs or runs away with memory, so a read can't block forever.
    private static func watch(_ process: Process, seconds: Int) -> DispatchSourceTimer {
        let deadline = DispatchTime.now() + .seconds(seconds)
        let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watchdog.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        watchdog.setEventHandler {
            guard process.isRunning else { return }
            if DispatchTime.now() >= deadline || (footprint(process.processIdentifier) ?? 0) >= emergencyBytes { process.terminate() }
        }
        watchdog.resume()
        return watchdog
    }

    private func send(_ samples: [Float], flag: UInt32 = 0) throws {
        guard !samples.isEmpty, samples.count <= 960_000 else { throw Problem.unavailable }
        var size = (UInt32(samples.count * 4) | flag).littleEndian
        try withUnsafeBytes(of: &size) { try input?.write(contentsOf: Data($0)) }
        try samples.withUnsafeBytes { try input?.write(contentsOf: Data($0)) }
    }

    private func scheduleIdle() {
        idle?.cancel()
        let cleanup = DispatchWorkItem { [weak self] in self?.shutdown() }
        idle = cleanup
        queue.asyncAfter(deadline: .now() + .seconds(Self.idleSeconds), execute: cleanup)
    }

    /// Where the last voice in `samples` ended, judged by Silero rather than loudness: a fan or typing isn't a voice.
    /// Asked about ten times a second and takes a few milliseconds. `.busy`: the worker isn't up yet.
    enum Voice: Equatable, Sendable { case ended(TimeInterval), none, busy, unsupported }

    func voice(_ samples: [Float], completion: @escaping @Sendable (Voice) -> Void) {
        queue.async { [self] in
            guard let process, process.isRunning else { return completion(.busy) }
            let watchdog = Self.watch(process, seconds: 5)
            defer { watchdog.cancel() }
            do {
                try send(samples, flag: 1 << 31)
                let at = try read(4).withUnsafeBytes { Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
                scheduleIdle()
                completion(at >= 0 ? .ended(TimeInterval(at)) : at == -2 ? .unsupported : .none)
            } catch {
                shutdown()
                completion(.busy)
            }
        }
    }

    /// nil is a warm-up, never a microphone sample.
    func decode(_ samples: [Float]?, completion: @escaping @Sendable (String?) -> Void) { decode(samples, again: true, completion: completion) }

    /// `again`: one more try on a fresh worker, when the running one was stopped for memory or time in the middle.
    private func decode(_ samples: [Float]?, again: Bool, completion: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            idle?.cancel()
            let cold = process?.isRunning != true
            do {
                try start()
                guard let process else { throw Problem.unavailable }
                let watchdog = Self.watch(process, seconds: cold ? 45 : 12)
                defer { watchdog.cancel() }
                if cold, try read(2) != Data("OK".utf8) { throw Problem.unavailable }
                var result = ""
                if let samples {
                    try send(samples)
                    let length = try read(4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
                    guard length <= 65_536, let text = String(data: try read(length), encoding: .utf8) else { throw Problem.unavailable }
                    result = text
                }
                if (Self.footprint(process.processIdentifier) ?? 0) >= Self.recycleBytes {
                    // Deliver this transcript normally, then start fresh on the next request.
                    shutdown()
                } else {
                    scheduleIdle()
                }
                completion(result)
            } catch {
                shutdown()
                if again, samples != nil, !cold { decode(samples, again: false, completion: completion) } else { completion(nil) }
            }
        }
    }
}

/// What the current utterance is doing, independently of microphone power.
enum KumoroSpeechStage: String, Sendable {
    case listening = "Listening"
    case hearing = "Hearing you"
    case pause = "Finishing…"
    case waiting = "Processing…"
    case transcribing = "Transcribing…"
    case missed = "Try again"
}

/// On-device voice activity endpoint. Decode short snapshots for interruption
/// and UI feedback. Only a separate pass after silence can become a final.
final class KumoroParakeetSink: KumoroAudioSink, @unchecked Sendable {
    typealias Reply = @Sendable (String?, Bool, TimeInterval?) -> Void
    private let reply: Reply
    private let progress: (@Sendable (KumoroSpeechStage) -> Void)?
    private var stage = KumoroSpeechStage.listening
    /// Called when the silence was long enough, just before the final decode (timing only).
    private let endpoint: (@Sendable (TimeInterval) -> Void)?
    private let lock = NSLock()
    private var converter: WhisperCapture?
    private var samples: [Float] = []
    private var lastSpeech: TimeInterval?
    private var lastPreview: TimeInterval = 0
    private var started: TimeInterval?
    private var busy = false
    private var ended = false
    private var cancelled = false
    private var quick = false
    private var noiseRMS: Float = 0.0004
    /// Continuous voice (16 kHz samples): a click or bump is a few milliseconds, a real word at least ~150 ms.
    private var run = 0, gap = 0, longest = 0
    static let minVoiced = 2400
    private let pause: TimeInterval
    private let allowQuick: Bool
    typealias Decode = @Sendable ([Float]?, @escaping @Sendable (String?) -> Void) -> Void
    private let decode: Decode
    /// Tells a voice from other sound. Nil: loudness alone decides, as when the detector isn't installed.
    typealias Detect = @Sendable ([Float], @escaping @Sendable (KumoroParakeet.Voice) -> Void) -> Void
    private var detect: Detect?
    private var detecting = false
    private var askedAt: TimeInterval = 0
    /// The newest audio the detector has judged, and when it last heard a voice in this utterance.
    private var judgedTo: TimeInterval?
    private var voiceEnd: TimeInterval?

    init(pause: TimeInterval, allowQuick: Bool,
         decode: @escaping Decode = { KumoroParakeet.shared.decode($0, completion: $1) },
         detect: Detect? = nil,
         progress: (@Sendable (KumoroSpeechStage) -> Void)? = nil,
         endpoint: (@Sendable (TimeInterval) -> Void)? = nil,
         reply: @escaping Reply) {
        self.progress = progress
        self.endpoint = endpoint
        self.decode = decode
        self.detect = detect
        self.pause = pause
        self.allowQuick = allowQuick
        self.reply = reply
        decode(nil) { [weak self] result in
            if result == nil { self?.finish(nil, final: true, at: nil) }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        if converter == nil { converter = WhisperCapture(input: buffer.format) }
        converter?.append(buffer)
        guard let chunk = converter?.drain(), !chunk.isEmpty else { return }
        accept(chunk, now: ProcessInfo.processInfo.systemUptime)
    }

    func accept(_ chunk: [Float], now: TimeInterval) {
        guard !chunk.isEmpty else { return }
        let energy = chunk.reduce(Float.zero) { $0 + $1 * $1 } / Float(chunk.count)
        var ask: (() -> Void)?
        defer { ask?() }   // after the lock is released, whichever way this returns
        lock.lock()
        guard !ended else { lock.unlock(); return }
        samples += chunk
        let rms = sqrt(energy)
        let threshold = max(0.0012, min(0.004, noiseRMS * 3))
        if rms >= threshold {
            lastSpeech = now
            if started == nil { started = now }
            run += chunk.count
            gap = 0
            longest = max(longest, run)
        } else {
            if started == nil { noiseRMS = noiseRMS * 0.95 + rms * 0.05 }
            gap += chunk.count
            if gap > 960 { run = 0 }   // more than 60 ms of quiet ends a voiced stretch
        }
        guard let started, let loud = lastSpeech else {
            if samples.count > 4800 { samples.removeFirst(samples.count - 3200) }
            lock.unlock()
            return
        }
        ask = detectorRequest(now)
        // The detector's word counts while it keeps up; until the worker is ready, or if it falls behind, loudness does.
        let judged = judgedTo.map { now - $0 < 0.6 } == true
        let spoke = judged ? voiceEnd != nil : longest >= Self.minVoiced
        let lastSpeech = judged ? voiceEnd ?? loud : loud
        let wait = quick ? 0.32 : pause
        // The most one request can hold is a minute. Someone still talking then gets that minute written down, not lost.
        let final = now - loud >= wait || spoke && now - lastSpeech >= wait || samples.count > 940_000
        if final, !spoke {
            // Only clicks, breaths or bumps: never transcribe them (Parakeet would guess a word like "yeah").
            ended = true
            samples = []
            lock.unlock()
            reply("", true, nil)
            return
        }
        // Report only transitions. The existing silence and decode decisions remain authoritative.
        var change: KumoroSpeechStage?
        if progress != nil, spoke {
            let next: KumoroSpeechStage = final ? (busy ? .waiting : .transcribing)
                : now - lastSpeech >= 0.16 ? .pause : .hearing
            if next != stage { stage = next; change = next }
        }
        // A preview taken after the last sound already heard all of it. Decoding the same words again during the
        // pause can only hold up the final pass.
        let covered = lastPreview - lastSpeech >= 0.06
        guard !busy, final || (!covered && spoke && now - started > 0.21 && now - lastPreview >= (now - started > 3 ? 0.65 : 0.18)) else {
            lock.unlock()
            if let change { progress?(change) }
            return
        }
        lastPreview = now
        busy = true
        // Noise after the last word is where a recognizer invents words: it never hears it.
        let tail = judged && voiceEnd != nil ? Int((now - lastSpeech - 0.25) * 16_000) : 0
        // Normalize a quiet but sustained utterance before inference. Transient noise never reaches this point.
        let audio = Self.normalized(tail > 0 && tail < samples.count ? Array(samples.dropLast(tail)) : samples)
        if final { ended = true; samples = [] }
        lock.unlock()
        if let change { progress?(change) }
        if final { endpoint?(now) }
        decode(audio) { [weak self] text in
            self?.finish(text, final: final, at: lastSpeech)
        }
    }

    private static func normalized(_ audio: [Float]) -> [Float] {
        let peak = audio.reduce(Float.zero) { max($0, abs($1)) }
        guard peak > 0, peak < 0.08 else { return audio }
        let gain = min(8, 0.08 / peak)
        return audio.map { $0 * gain }
    }

    /// Prepared with the lock held, sent without it.
    private func detectorRequest(_ now: TimeInterval) -> (() -> Void)? {
        guard let detect, !detecting, now - askedAt >= 0.1 else { return nil }
        detecting = true
        askedAt = now
        let window = Array(samples.suffix(8 * 16_000))
        let start = now - Double(window.count) / 16_000
        return { detect(Self.normalized(window)) { [weak self] voice in
            guard let self else { return }
            lock.withLock {
                self.detecting = false
                switch voice {
                case .ended(let at):
                    self.judgedTo = now
                    self.voiceEnd = max(self.voiceEnd ?? 0, start + at)
                case .none:
                    self.judgedTo = now
                    // Only noise so far: keep a moment for a word that's just starting, not a minute of fan.
                    if self.voiceEnd == nil, self.samples.count > 16_000 { self.samples.removeFirst(self.samples.count - 8000) }
                case .busy: break
                case .unsupported: self.detect = nil
                }
            }
        } }
    }

    private func finish(_ text: String?, final: Bool, at: TimeInterval?) {
        let short = allowQuick && text.map(KumoroSpokenCommand.quick) == true
        let active = lock.withLock {
            busy = false
            quick = short
            return !cancelled
        }
        if active { reply(text, final, at) }
    }

    func end() {
        lock.withLock { cancelled = true; ended = true; samples = [] }
    }
}
