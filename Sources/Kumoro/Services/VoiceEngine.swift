import AVFoundation
import Foundation
import Observation

/// Runs the local voice sidecar (VibeVoice TTS + faster-whisper STT from the PersonalAI project)
/// on 127.0.0.1 with a per-launch token, and talks to it.
@MainActor @Observable
final class VoiceServer {
    static let shared = VoiceServer()

    enum Status: Equatable { case stopped, starting(String), ready, failed(String) }
    private(set) var status: Status = .stopped
    private(set) var ttsReady = false
    private(set) var sttReady = false
    private(set) var voices: [String] = []

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private(set) var port = 8767
    @ObservationIgnored let token = UUID().uuidString
    @ObservationIgnored private var logTail = ""
    /// Unexpected exits in a row; reset once it's been ready for a while. Drives the restart backoff.
    @ObservationIgnored private var crashes = 0
    @ObservationIgnored private var restart: Task<Void, Never>?
    @ObservationIgnored private var liveness: Task<Void, Never>?
    /// Seconds to wait before restart attempt n (1-based); nil = give up and leave it to the health strip.
    nonisolated static func restartDelay(attempt: Int) -> Double? {
        let delays: [Double] = [2, 5, 15, 30, 60]
        return attempt >= 1 && attempt <= delays.count ? delays[attempt - 1] : nil
    }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// The natural voice (Kokoro on MLX), when installed: ~1 GB instead of ~6.5 GB for VibeVoice.
    static var kokoroEnv: URL { KumoroParakeet.python }
    var usesKokoro: Bool { KumoroParakeet.speaks }

    var pythonURL: URL {
        if usesKokoro { return Self.kokoroEnv }
        let root = (AppState.shared.settings.personalAIPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: root).appendingPathComponent("core/.venv/bin/python")
    }

    var scriptURL: URL? {
        let name = usesKokoro ? "kokoro_server" : "voice_server"
        if let u = Bundle.main.url(forResource: name, withExtension: "py") { return u }
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/\(name).py")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }

    var isNeeded: Bool {
        let s = AppState.shared.settings
        // Kumoro's Light profile kept the voice sidecar off beside its own models. Kumoro loads none, so the choice in Voice counts.
        return (Edition.kumoroOnly || !s.memoryProfile.isLight) && (s.ttsEngine == .local || wantsWhisper)
    }

    /// Whisper serves Kumoro's push-to-talk only, which never starts in Kumoro mode (Kumoro has Parakeet).
    var wantsWhisper: Bool { AppState.shared.settings.sttEngine == .local && !Edition.kumoroOnly }

    func ensureRunning() {
        guard isNeeded else { stop(); return }
        if process?.isRunning == true { return }
        start()
    }

    func start(force: Bool = false) {
        if !force, process?.isRunning == true { return }   // already starting or running
        stop()
        let s = AppState.shared.settings
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            status = .failed("Couldn’t find the PersonalAI Python environment at \(pythonURL.path). Check the path in Settings › Voice.")
            return
        }
        guard let script = scriptURL else { status = .failed("voice_server.py is missing from the app bundle."); return }
        port = Self.freePort(from: 8767)
        let p = Process()
        p.executableURL = pythonURL
        let root = (s.personalAIPath as NSString).expandingTildeInPath
        p.arguments = usesKokoro
            ? [script.path, "--port", "\(port)", "--token", token, "--voice", s.vibeVoice, "--whisper", s.whisperModel]
                + (wantsWhisper ? [] : ["--no-stt"])
            : [script.path, "--port", "\(port)", "--token", token, "--personalai", root,
               "--voice", s.vibeVoice, "--whisper", s.whisperModel, "--steps", "\(s.vibeSteps)"]
        var env = ProcessInfo.processInfo.environment
        env["TOKENIZERS_PARALLELISM"] = "false"
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            Task { @MainActor in VoiceServer.shared.logTail = String((VoiceServer.shared.logTail + text).suffix(2_000)) }
        }
        p.terminationHandler = { proc in
            Task { @MainActor in
                let me = VoiceServer.shared
                guard me.process === proc else { return }
                me.ttsReady = false; me.sttReady = false
                if case .stopped = me.status { return }
                let last = me.logTail.split(separator: "\n").last.map(String.init) ?? ""
                me.status = .failed("Voice engine exited (\(proc.terminationStatus)). \(last)")
                AppState.shared.record("voice.sidecar_exit", "code=\(proc.terminationStatus) crashes=\(me.crashes + 1)")
                me.scheduleRestart()
            }
        }
        do {
            try p.run()
            process = p
            status = .starting("Loading VibeVoice and Whisper… (about 10–20 s)")
            AppState.shared.record("voice.sidecar_start", "port=\(port)")
            pollHealth()
        } catch {
            status = .failed("Couldn’t start the voice engine: \(error.localizedDescription)")
        }
    }

    /// Watchdog: an engine that died comes back on its own, waiting longer each time; speech uses the macOS voice
    /// meanwhile (Speech checks `ttsReady`), so it never goes silent.
    private func scheduleRestart() {
        guard isNeeded else { return }
        crashes += 1
        guard let delay = Self.restartDelay(attempt: crashes) else {
            AppState.shared.record("voice.sidecar_gave_up", "crashes=\(crashes)")
            return
        }
        restart?.cancel()
        restart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.isNeeded, self.process?.isRunning != true else { return }
            self.start(force: true)
        }
    }

    /// From the health strip: try again now and start the backoff over.
    func restartNow() {
        crashes = 0
        restart?.cancel()
        start(force: true)
    }

    /// Once ready: every 20 s make sure it still answers (a hung engine is as silent as a dead one).
    private func watchLiveness() {
        liveness?.cancel()
        liveness = Task { [weak self] in
            var misses = 0, healthyFor = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled, self.status == .ready else { return }
                if await self.health() == nil { misses += 1; healthyFor = 0 } else { misses = 0; healthyFor += 20 }
                if healthyFor >= 120 { self.crashes = 0 }   // stable again: the next crash starts the backoff over
                if misses >= 2 {
                    AppState.shared.record("voice.sidecar_hung", "")
                    self.status = .failed("The voice engine stopped answering.")
                    let hung = self.process
                    self.process = nil   // so its exit handler doesn't count this crash a second time
                    hung?.terminate()
                    self.ttsReady = false; self.sttReady = false
                    self.scheduleRestart()
                    return
                }
            }
        }
    }

    func stop() {
        restart?.cancel()
        liveness?.cancel()
        poll?.cancel()
        if let p = process, p.isRunning {
            status = .stopped
            p.terminate()
        }
        process = nil
        ttsReady = false; sttReady = false
        status = .stopped
    }

    private func pollHealth() {
        poll?.cancel()
        poll = Task { [weak self] in
            let end = Date().addingTimeInterval(180)
            while !Task.isCancelled, Date() < end {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let h = await self.health() else { continue }
                self.ttsReady = h.tts == "ready"
                self.sttReady = h.stt == "ready"
                self.voices = h.voices
                if (h.tts != "loading") && (h.stt != "loading") {
                    self.status = (self.ttsReady || self.sttReady) ? .ready : .failed(h.error ?? "Voice engines failed to load.")
                    if self.status == .ready { self.watchLiveness() }
                    return
                }
            }
            if let self, case .starting = self.status { self.status = .failed("Timed out loading the voice engines.") }
        }
    }

    struct Health: Decodable { var tts: String; var stt: String; var error: String?; var voices: [String] }

    func health() async -> Health? {
        var req = URLRequest(url: baseURL.appendingPathComponent("health"), timeoutInterval: 2)
        req.setValue(token, forHTTPHeaderField: "X-Companion-Token")
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return try? JSONDecoder().decode(Health.self, from: data)
    }

    func request(_ path: String) -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "X-Companion-Token")
        return req
    }

    /// Transcribes 16 kHz mono float32 PCM.
    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String {
        var req = request("stt")
        if !vocabulary.isEmpty { req.setValue(vocabulary.joined(separator: ", "), forHTTPHeaderField: "X-Vocabulary") }
        req.httpBody = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GatewayError.runtime("Whisper couldn’t transcribe that.")
        }
        return (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func freePort(from start: Int) -> Int {
        for p in start..<(start + 20) {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(p).bigEndian)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if ok == 0 { return p }
        }
        return start
    }
}

/// Streams VibeVoice PCM into an AVAudioPlayerNode with a jitter buffer.
/// Network reads and buffer scheduling happen off the main thread, so UI work can't starve the audio.
/// Playback starts once ~0.35 s is queued; if generation falls behind it pauses and resumes at ~0.3 s
/// instead of stuttering, with short fades so there are no clicks.
final class StreamingVoicePlayer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private let queue = DispatchQueue(label: "voice.player")
    private var session: URLSession?
    private var task: URLSessionDataTask?

    // State below is only touched on `queue`.
    private weak var activeStream: URLSession?
    private var carry = Data()
    private var queuedFrames = 0
    private var started = false
    private var streamDone = true
    private var rebuffering = false
    private var generation = 0
    private var fadeInNext = true

    private let startThreshold = 24_000 * 35 / 100   // 0.35 s
    private let resumeThreshold = 24_000 * 3 / 10    // 0.3 s
    private let chunkFrames = 2_400                  // 100 ms

    @MainActor var onFinish: (() -> Void)?
    @MainActor var onStart: (() -> Void)?
    @MainActor var onDuration: ((Double) -> Void)?
    private var totalFrames = 0
    @MainActor var onError: ((String) -> Void)?

    override init() {
        super.init()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    @MainActor var isPlaying: Bool { task != nil }

    @MainActor func speak(_ text: String, voice: String) {
        stop()
        do { if !engine.isRunning { try engine.start() } } catch { onError?(error.localizedDescription); return }
        var req = VoiceServer.shared.request("tts")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text, "voice": voice])
        queue.sync {
            generation += 1
            carry.removeAll(keepingCapacity: true)
            queuedFrames = 0
            totalFrames = 0
            started = false
            rebuffering = false
            streamDone = false
            fadeInNext = true
        }
        let ops = OperationQueue()
        ops.underlyingQueue = queue
        ops.maxConcurrentOperationCount = 1
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: ops)
        session = s
        queue.sync { activeStream = s }
        let t = s.dataTask(with: req)
        task = t
        t.resume()
    }

    @MainActor func pause() { node.pause() }
    @MainActor func resume() { node.play() }

    @MainActor func stop() {
        task?.cancel()          // closing the connection makes the sidecar abort generation
        task = nil
        session?.invalidateAndCancel()
        session = nil
        queue.sync {
            generation += 1
            activeStream = nil
            streamDone = true
            queuedFrames = 0
            started = false
        }
        node.stop()
    }

    // MARK: URLSessionDataDelegate (runs on `queue`)

    // URLSession and audio callbacks may still arrive after an interruption or a new reply.
    private func notify(_ callback: @escaping @MainActor (StreamingVoicePlayer) -> Void) {
        guard let stream = activeStream else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.session === stream else { return }
            callback(self)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard session === activeStream else { completionHandler(.cancel); return }
        if (response as? HTTPURLResponse)?.statusCode == 200 { completionHandler(.allow) }
        else {
            completionHandler(.cancel)
            notify { $0.onError?("VibeVoice isn’t ready.") }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard session === activeStream else { return }
        carry.append(data)
        let bytesPerChunk = chunkFrames * 4
        while carry.count >= bytesPerChunk {
            schedule(carry.prefix(bytesPerChunk))
            carry.removeFirst(bytesPerChunk)
        }
        maybeStart()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === activeStream else { return }
        if let e = error as? URLError, e.code == .cancelled { return }
        if let error {
            notify { $0.onError?(error.localizedDescription) }
            return
        }
        let usable = carry.count - carry.count % 4
        if usable > 0 { schedule(carry.prefix(usable), fadeOut: true) }
        carry.removeAll()
        streamDone = true
        let secs = Double(totalFrames) / 24_000
        notify { $0.onDuration?(secs) }
        maybeStart()
        checkDone()
    }

    // MARK: buffering

    private func schedule(_ data: Data, fadeOut: Bool = false) {
        let frames = data.count / 4
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        let dst = buf.floatChannelData![0]
        data.withUnsafeBytes { raw in
            dst.update(from: raw.bindMemory(to: Float.self).baseAddress!, count: frames)
        }
        let ramp = min(frames, 120)   // 5 ms
        if fadeInNext {
            for i in 0..<ramp { dst[i] *= Float(i) / Float(ramp) }
            fadeInNext = false
        }
        if fadeOut {
            for i in 0..<ramp { dst[frames - 1 - i] *= Float(i) / Float(ramp) }
        }
        queuedFrames += frames
        totalFrames += frames
        let gen = generation
        node.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.queue.async {
                guard let self, gen == self.generation else { return }
                self.queuedFrames -= frames
                if self.queuedFrames <= 0 && !self.streamDone {
                    // Generation fell behind: pause instead of playing gaps, resume when enough is buffered.
                    self.node.pause()
                    self.rebuffering = true
                    self.fadeInNext = true
                }
                self.checkDone()
            }
        }
    }

    private func maybeStart() {
        if !started {
            if queuedFrames >= startThreshold || (streamDone && queuedFrames > 0) {
                started = true
                node.play()
                notify { $0.onStart?() }
            }
        } else if rebuffering, queuedFrames >= resumeThreshold || streamDone {
            rebuffering = false
            node.play()
        }
    }

    private func checkDone() {
        guard streamDone, queuedFrames <= 0 else { return }
        notify {
            $0.task = nil
            $0.onFinish?()
        }
    }
}
