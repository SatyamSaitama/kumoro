import AppKit
import AVFoundation
import Speech

/// Speech recognition revises the entire utterance, including audio picked up from the speakers.
/// Keep the reference through the last recognition result so a delayed final can't become a command.
struct KumoroEchoFilter {
    private var reference: [String] = []
    private var tailUntil: TimeInterval = 0
    private var heardEcho = false
    private var protectedUtterance = false
    private(set) var playing = false

    mutating func started(_ text: String) {
        reference = Self.tokens(text).map { $0.lowercased() }
        playing = true
        heardEcho = false
    }

    mutating func ended(now: TimeInterval) {
        playing = false
        tailUntil = now + 0.65
    }

    mutating func newUtterance() { heardEcho = false; protectedUtterance = false }

    func suppressSnaps(now: TimeInterval) -> Bool { playing || now < tailUntil }

    private static func tokens(_ text: String) -> [Substring] {
        text.split { !$0.isLetter && !$0.isNumber }
    }

    private static let controls: Set<String> = [
        "stop", "wait", "cancel", "pause", "quiet", "no", "yes", "actually", "hey", "instead"
    ]

    /// A partial can start mid-reply. Accept one added, dropped or substituted word
    /// when at least three other words match. Never skip an interruption as noise.
    private func match(_ words: ArraySlice<String>) -> Int {
        guard let first = words.first else { return 0 }
        var best = 0
        for start in reference.indices where reference[start] == first {
            var i = words.startIndex, j = start
            while i < words.endIndex, j < reference.count, words[i] == reference[j] {
                i += 1
                j += 1
            }
            let exact = i - words.startIndex
            best = max(best, exact)
            guard i < words.endIndex, j < reference.count, !Self.controls.contains(words[i]) else { continue }
            for (left, right) in [(i + 1, j), (i, j + 1), (i + 1, j + 1)] {
                var n = 0
                while left + n < words.endIndex, right + n < reference.count, words[left + n] == reference[right + n] {
                    n += 1
                }
                if n > 0, exact + n >= 3 { best = max(best, left + n - words.startIndex) }
            }
        }
        return best
    }

    mutating func userText(_ text: String, final: Bool, now: TimeInterval) -> String {
        guard !reference.isEmpty, playing || now < tailUntil || protectedUtterance else { return text }
        protectedUtterance = true
        let parts = Self.tokens(text)
        let words = parts.map { $0.lowercased() }
        guard !words.isEmpty else { return "" }
        let prefix = match(words[...])
        if prefix == words.count {
            heardEcho = true
            return ""
        }
        // A single shared word ("the", "open") can also start a genuine interruption.
        let start = prefix >= 2 || (heardEcho && prefix > 0 && words.count == 2) ? prefix : 0
        if start > 0 { heardEcho = true }
        var end = words.count
        // Trim trailing playback if the two speakers overlapped.
        for i in (start + 1)..<words.count where words.count - i >= 2 && (heardEcho || i == 1) {
            if match(words[i...]) == words.count - i { end = i; break }
        }
        let range = parts[start].startIndex..<(end == words.count ? text.endIndex : parts[end - 1].endIndex)
        let candidate = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        if end - start == 1 {
            if Self.controls.contains(words[start]) { return candidate }
            if !final || heardEcho || reference.contains(words[start]) { return "" }
        }
        return candidate
    }
}

/// The audio tap and recognition callbacks run on different threads.
private final class KumoroMicFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var sink: KumoroAudioSink?
    /// Since `resetHeard()`: the loudest sample, how many buffers arrived, and how many were dead silent. Proves real
    /// sound is arriving, not just "running".
    private var heardPeak: Float = 0
    private var buffers = 0
    private var silentBuffers = 0
    func resetHeard() { lock.withLock { heardPeak = 0; buffers = 0; silentBuffers = 0 } }
    var heard: Float { lock.withLock { heardPeak } }
    /// Reads and resets the counts.
    func takeHeard() -> (peak: Float, buffers: Int, silent: Int) {
        lock.withLock {
            defer { heardPeak = 0; buffers = 0; silentBuffers = 0 }
            return (heardPeak, buffers, silentBuffers)
        }
    }
    func noteLevel(_ buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var peak: Float = 0
        for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(ch[i])) }
        lock.withLock {
            heardPeak = max(heardPeak, peak)
            buffers += 1
            if peak < 0.00002 { silentBuffers += 1 }
        }
    }
    func replace(_ next: KumoroAudioSink?) {
        let old = lock.withLock { () -> KumoroAudioSink? in
            defer { sink = next }
            return sink
        }
        old?.end()
    }
    /// Every recognizer gets mono: echo cancellation's extra channels are dropped here.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let sink = lock.withLock({ sink }) else { return }
        sink.append(buffer.firstChannelOnly())
    }
    var current: KumoroAudioSink? { lock.withLock { sink } }
    /// Stops feeding the current utterance without ending it (its owner finishes it).
    func detach() { lock.withLock { sink = nil } }
}

/// What to do when the input device changes or goes silent mid-session.
enum KumoroMicRoute: Equatable {
    case keep
    /// Now listening on another device. Announce it; send no input until the user resumes.
    case switched(String)
    case none

    static let fallbackKey = "kumoro.micFallback"
    /// Opt-in: if the chosen microphone disappears, use the Mac's default input instead.
    static var fallbackAllowed: Bool { UserDefaults.standard.object(forKey: fallbackKey) as? Bool ?? true }

    /// - selected: the microphone chosen in settings (nil or empty follows the system default).
    /// - current: the device name in use before the change. - fallbackName: the system default input now.
    static func decide(selected: String?, available: [AudioInputDevice], current: String?,
                       fallbackName: String?, allowFallback: Bool, dead: Bool = false) -> KumoroMicRoute {
        guard !available.isEmpty else { return .none }
        if let selected, !selected.isEmpty {
            if let chosen = available.first(where: { $0.uid == selected }), !dead { return chosen.name == current || current == nil ? .keep : .switched(chosen.name) }
            guard allowFallback, let fallbackName, fallbackName != current else { return .none }
            return .switched(fallbackName)
        }
        guard let fallbackName else { return .none }
        if dead { return fallbackName == current ? .none : .switched(fallbackName) }
        return fallbackName == current ? .keep : .switched(fallbackName)
    }
}

/// Visual envelope only. Recognition and snap detection continue to use the original samples.
@MainActor @Observable
final class KumoroOrbMeter {
    private(set) var strength = 0.0
    var stage = KumoroSpeechStage.listening
    @ObservationIgnored private var last: TimeInterval?

    func update(_ level: Float, at time: TimeInterval) {
        let dt = min(0.25, max(0, time - (last ?? time - 0.022)))
        last = time
        // SnapDetector supplies 12 × RMS. Lift soft syllables, leaving a floor for room noise.
        let input = level.isFinite ? max(0, Double(level) - 0.006) : 0
        let target = min(1, log1p(input * 90) / log1p(0.45 * 90))
        let response = target > strength ? 0.022 : 0.115
        let next = strength + (target - strength) * (1 - exp(-dt / response))
        let value = next < 0.005 ? 0 : next
        if strength != value { strength = value }
    }

    func reset() {
        stage = .listening
        last = nil
        if strength != 0 { strength = 0 }
    }
}

/// One continuous microphone for dictation, interruptions and standing rules.
@MainActor
final class KumoroVoice {
    var onPartial: (String) -> Void = { _ in }
    var onFinal: (String, TimeInterval?) -> Void = { _, _ in }
    /// When the last utterance's silence was judged long enough (timing only; nil with Apple's recognizer).
    private(set) var endpointAt: TimeInterval?
    private var lastAudible: TimeInterval?
    var onSnap: () -> Void = {}
    var onLevel: (CGFloat) -> Void = { _ in }
    let orbMeter = KumoroOrbMeter()
    var onFallback: () -> Void = {}
    var onError: (String) -> Void = { _ in }
    /// The input device changed mid-session (disconnect or a new default). The pending task should hold.
    var onDeviceChange: (String) -> Void = { _ in }
    private var deviceName: String?
    private var deviceUID: String?
    private var configObserver: NSObjectProtocol?

    /// Replaced on every start and reconnect: a reused engine can keep "running" after a device or
    /// voice-processing change (Bluetooth headsets switching to call mode) while delivering no input at all.
    private var engine = AVAudioEngine()

    /// The chosen microphone, recorded directly (see KumoroMicCapture). Nil when following the system default.
    private var capture: KumoroMicCapture?
    /// A specific microphone chosen in settings, not "follow the system default".
    private var pinned: Bool { !(deviceUID ?? "").isEmpty }

    private func freshEngine() {
        capture?.stop()
        capture = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        observeDevices()   // the observer is bound to the engine object
    }
    private let feed = KumoroMicFeed()
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var transcript = ""
    private var partial = ""
    private var lastChange: TimeInterval = 0
    private var quickCommand = false
    var allowsQuickCommands = { false }
    private var endpoint: Task<Void, Never>?
    private var generation = 0
    static var permissions: [PermissionKind] { useParakeet ? [.microphone] : [.microphone, .speechRecognition] }
    /// Apple Speech stands in whenever Parakeet isn't fully here, so voice works from the first minute.
    static var useParakeet: Bool {
        guard KumoroParakeet.ready, !KumoroParakeet.struggling else { return false }
        return (UserDefaults.standard.string(forKey: "kumoro.transcription") ?? KumoroParakeet.defaultEngine(python: KumoroParakeet.python)) == "parakeet"
    }
    private var parakeet = false
    var localRecognition: Bool {
        if parakeet { return true }
        if #available(macOS 26.0, *), feed.current is KumoroModernSink { return true }
        return recognizer?.supportsOnDeviceRecognition == true
    }
    private(set) var running = false
    private var echo = KumoroEchoFilter()
    /// Silence that ends a request. Voices are told from noise now, so it can be shorter than the old 1 s; a 650 ms
    /// breath between two phrases still isn't the end.
    static let requestPause: TimeInterval = 0.8
    var pause = KumoroVoice.requestPause
    private let snaps = SnapDetector()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// While Kumoro speaks, accept only a stop from an on-device recognizer. No playback
    /// can become an approval or a new command. Space also ends playback immediately.
    private(set) var muted = false
    private var unmute: Task<Void, Never>?
    /// The speaker's tail: how long after playback the room still carries it.
    var playbackTail: Duration = .milliseconds(450)

    func playbackStarted(_ text: String) {
        echo.started(text)
        unmute?.cancel()
        guard running else { return }
        lastAudible = nil
        muted = true
        orbMeter.reset()
        generation &+= 1          // results still on their way belong to the muted audio
        task?.cancel(); task = nil
        feed.replace(nil)
        transcript = ""
        partial = ""
        if localRecognition { beginTask() }
    }

    /// Space: you're about to talk, so listen now (the voice was cut, there's no tail to wait out).
    func listenNow() {
        unmute?.cancel(); unmute = nil
        guard muted else { return }
        muted = false
        if running { beginTask() }
    }

    func playbackEnded() {
        echo.ended(now: now)
        guard muted else { return }
        generation &+= 1
        task?.cancel(); task = nil
        feed.replace(nil)
        unmute?.cancel()
        unmute = Task { [weak self, tail = playbackTail] in
            try? await Task.sleep(for: tail)
            guard let self, !Task.isCancelled, self.muted else { return }
            self.muted = false
            if self.running { self.beginTask() }
        }
    }

    /// Apple's voice processing (hardware echo cancellation). Off by default: on some speaker setups it faults on
    /// every buffer and recognition hears nothing. The transcript echo filter works either way.
    static let echoCancellationKey = "kumoro.echoCancellation"
    static var echoCancellation: Bool { UserDefaults.standard.bool(forKey: echoCancellationKey) }

    private func prepareApple() throws {
        let r = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let r, r.isAvailable else { throw SpeechError.unavailable }
        guard r.supportsOnDeviceRecognition || AppState.shared.settings.allowServerSpeechRecognition else { throw SpeechError.onDeviceUnavailable }
        recognizer = r
        if #available(macOS 26.0, *), !KumoroModernSpeech.resolved {
            Task {
                await KumoroModernSpeech.resolve()
                if self.running, !self.parakeet, self.transcript.isEmpty, !self.muted { self.restart() }
            }
        }
    }

    func start() throws {
        guard !running else { return }
        parakeet = Self.useParakeet
        if parakeet {
            guard FileManager.default.isExecutableFile(atPath: KumoroParakeet.python.path),
                  FileManager.default.fileExists(atPath: KumoroParakeet.script.path) else { throw KumoroParakeet.Problem.unavailable }
        } else {
            try prepareApple()
        }
        var selected = AppState.shared.settings.inputDeviceUID
        if let chosen = selected, !chosen.isEmpty, AudioDevices.device(uid: chosen) == nil {
            guard KumoroMicRoute.fallbackAllowed, Self.systemInputName() != nil else { throw SpeechError.noInput }
            selected = nil
        }
        freshEngine()
        guard AudioDevices.apply(uid: selected, to: engine) else { throw SpeechError.noInput }
        deviceUID = selected
        deviceName = AudioDevices.device(uid: selected)?.name ?? Self.systemInputName()
        observeDevices()
        let input = engine.inputNode
        var processing = false
        // Echo cancellation runs in the engine, which follows the default input: a chosen mic goes without it
        // (the transcript echo filter still runs).
        if Self.echoCancellation && !pinned {
            do {
                try input.setVoiceProcessingEnabled(true)
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                try startEngine()
                processing = true
            } catch {
                // Some audio interfaces don't support voice processing. Keep transcript filtering active.
                try? input.setVoiceProcessingEnabled(false)
                try startEngine()
            }
        } else {
            if input.isVoiceProcessingEnabled { try? input.setVoiceProcessingEnabled(false) }
            try startEngine()
        }
        running = true
        // Voice processing can start "fine" and then fault on every buffer (some output devices), delivering
        // silence: the pill says Listening but nothing is heard. If no real sound arrives soon, drop it.
        watchSound(processing: processing)
        beginTask()
        if parakeet { return }
        endpoint = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                guard let self else { return }
                guard !self.transcript.isEmpty, !self.muted else { continue }
                let now = self.now
                if KumoroSpokenCommand.endpoint(stable: now - self.lastChange,
                                                 silent: self.lastAudible.map { now - $0 },
                                                 quick: self.quickCommand && self.allowsQuickCommands(),
                                                 pause: self.pause) { self.finish() }
            }
        }
    }

    /// Is the mic really hearing? A room always has some noise; a faulted voice processor (echo cancellation) delivers
    /// stretches of exact zeros, or nothing at all, while still "running" — often only once playback starts.
    nonisolated static func soundIsDead(peak: Float, buffers: Int, silent: Int, seconds: Double) -> Bool {
        if Double(buffers) < 4 * seconds { return true }                  // ~45 buffers a second when healthy
        if peak < 0.0005 { return true }
        return Double(silent) / Double(buffers) > 0.5
    }

    private var watchdog: Task<Void, Never>?

    /// Checks the sound 2 s after the mic starts, then (while echo cancellation is on) every 4 s for as long as it runs.
    /// A failing processor is dropped for the plain mic; a plain mic delivering nothing is reported.
    private func watchSound(processing: Bool) {
        watchdog?.cancel()
        _ = feed.takeHeard()
        watchdog = Task { [weak self] in
            var first = true
            var withProcessing = processing
            var retriedSameMic = false
            while !Task.isCancelled {
                let wait = first ? 2.0 : 4.0
                try? await Task.sleep(for: .seconds(wait))
                guard let self, self.running, !Task.isCancelled else { return }
                let h = self.feed.takeHeard()
                let dead = Self.soundIsDead(peak: h.peak, buffers: h.buffers, silent: h.silent, seconds: wait)
                if first {
                    Log.app.notice("kumoro voice: mic \(self.deviceName ?? "unknown", privacy: .public) \(withProcessing ? "with" : "without", privacy: .public) echo cancellation, peak \(h.peak, format: .fixed(precision: 4)), \(h.buffers) buffers, \(h.silent) silent")
                }
                first = false
                if withProcessing, dead || !self.engine.inputNode.isVoiceProcessingEnabled {
                    Log.app.notice("kumoro voice: echo cancellation isn't delivering sound (peak \(h.peak, format: .fixed(precision: 4)), \(h.silent)/\(h.buffers) silent); using the plain mic")
                    self.engine.inputNode.removeTap(onBus: 0)
                    self.engine.stop()
                    try? self.engine.inputNode.setVoiceProcessingEnabled(false)
                    do { try self.startEngine() } catch {
                        self.onError("The microphone isn't delivering sound: \(error.localizedDescription)")
                        return
                    }
                    self.onFallback()
                    withProcessing = false
                    first = true
                    continue
                }
                if !withProcessing {
                    if h.buffers == 0 {
                        // Once per start: rebuild the engine on the same microphone before declaring it dead.
                        if !retriedSameMic {
                            retriedSameMic = true
                            Log.app.notice("kumoro voice: no buffers from \(self.deviceName ?? "unknown", privacy: .public); reconnecting on a fresh engine")
                            if self.reconnectSameMic() { first = true; continue }
                        }
                        if self.reroute(dead: true) { first = true; continue }
                        self.onError("The microphone isn’t delivering audio buffers.")
                        return
                    }
                }
            }
        }
    }

    private var tapID = UUID()
    private func startEngine() throws {
        let id = UUID()
        tapID = id
        let snaps = self.snaps, feed = self.feed
        let deliver: (AVAudioPCMBuffer) -> Void = { [weak self] buffer in
            feed.noteLevel(buffer)
            feed.append(buffer)
            let (level, snapped) = snaps.feed(buffer)
            let at = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                guard let self, self.running, self.tapID == id else { return }
                if level >= 0.06, !self.muted { self.lastAudible = at }
                if !self.muted, self.orbMeter.stage != .transcribing { self.orbMeter.update(level, at: at) }
                self.onLevel(CGFloat(level))
                if snapped, !self.echo.suppressSnaps(now: self.now) { self.onSnap() }
            }
        }
        if let uid = deviceUID, pinned {
            capture?.stop()
            guard let mic = KumoroMicCapture(uid: uid, onBuffer: deliver) else { throw SpeechError.noInput }
            capture = mic
            mic.start()
            return
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.noInput }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in deliver(buffer) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
    }

    func discardUtterance() {
        lastAudible = nil
        if running, !muted { restart() }
    }

    nonisolated static func systemInputName() -> String? {
        guard let id = AudioDevices.defaultInput else { return nil }
        return AudioDevices.inputs().first { $0.id == id }?.name
    }

    private func observeDevices() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // A main-actor job, not assumeIsolated: the executor check crashed during device changes.
            Task { @MainActor in
                guard let self, self.running else { return }
                // The engine stops itself on a route change. Restart it on whatever device is right now.
                if !self.reroute(dead: false) { self.onError("No working microphone is connected.") }
            }
        }
    }

    /// Rebuilds the engine on the microphone already in use (plain input, no voice processing).
    private func reconnectSameMic() -> Bool {
        freshEngine()
        guard AudioDevices.apply(uid: deviceUID, to: engine) else { return false }
        do { try startEngine() } catch { return false }
        feed.replace(nil)
        transcript = ""
        partial = ""
        beginTask()
        return true
    }

    /// Restarts capture after a device change. Returns false when no microphone can be used.
    @discardableResult
    private func reroute(dead: Bool) -> Bool {
        let selected = AppState.shared.settings.inputDeviceUID
        let route = KumoroMicRoute.decide(selected: selected, available: AudioDevices.inputs(), current: deviceName,
                                           fallbackName: Self.systemInputName(),
                                           allowFallback: KumoroMicRoute.fallbackAllowed, dead: dead)
        if route == .none { return false }
        if route == .keep, capture != nil || engine.isRunning { return true }
        freshEngine()
        let uid = AudioDevices.device(uid: selected) != nil && !dead ? selected : nil
        guard AudioDevices.apply(uid: uid, to: engine) else { return false }
        deviceUID = uid   // before starting: a chosen mic is recorded directly
        do { try startEngine() } catch { return false }
        // Drop the half-heard utterance: it may span two devices.
        feed.replace(nil)
        transcript = ""
        partial = ""
        beginTask()
        if case .switched(let name) = route {
            deviceName = name
            onDeviceChange(name)
        }
        return true
    }

    func stop() {
        orbMeter.reset()
        generation &+= 1
        if let configObserver { NotificationCenter.default.removeObserver(configObserver); self.configObserver = nil }
        watchdog?.cancel(); watchdog = nil
        unmute?.cancel(); unmute = nil
        muted = false
        endpoint?.cancel(); endpoint = nil
        task?.cancel(); task = nil
        feed.replace(nil)
        if running {
            capture?.stop()
            capture = nil
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        running = false
        lastAudible = nil
        transcript = ""
        partial = ""
        echo = KumoroEchoFilter()
    }

    private func beginTask() {
        finalizing = nil
        generation &+= 1
        let token = generation
        if parakeet {
            orbMeter.stage = .listening
            echo.newUtterance()
            transcript = ""
            partial = ""
            feed.replace(KumoroParakeetSink(pause: muted ? 0.4 : pause, allowQuick: !muted && allowsQuickCommands(),
                                             detect: { KumoroParakeet.shared.voice($0, completion: $1) }, progress: { [weak self] stage in
                DispatchQueue.main.async {
                    guard let self, self.running, !self.muted, self.generation == token else { return }
                    self.orbMeter.stage = stage
                }
            }, endpoint: { [weak self] at in
                DispatchQueue.main.async { if let self, token == self.generation { self.endpointAt = at } }
            }) { [weak self] text, final, end in
                DispatchQueue.main.async {
                    guard let self, self.running, token == self.generation else { return }
                    guard let text else {
                        KumoroParakeet.noteFailure()
                        if SFSpeechRecognizer.authorizationStatus() == .authorized, (try? self.prepareApple()) != nil {
                            self.parakeet = false
                            self.beginTask()
                            return
                        }
                        self.onError(KumoroParakeet.Problem.unavailable.localizedDescription)
                        return
                    }
                    let clean = self.echo.userText(text, final: final, now: self.now)
                    if self.muted {
                        if KumoroSpokenCommand.isStop(clean) || (KumoroGate.normalized(clean) == "quiet" || KumoroSpokenCommand.addressed(KumoroGate.normalized(clean)) == "stop") {
                            self.onPartial(clean)
                        }
                        if final, self.muted, token == self.generation { self.beginTask() }
                        return
                    }
                    if !final {
                        if clean != self.partial { self.partial = clean; self.onPartial(clean) }
                        return
                    }
                    let result = self.pause > 1 ? clean : Self.fixNames(clean)
                    self.beginTask()
                    if !result.isEmpty {
                        self.onFinal(result, end)
                    } else {
                        // A real final pass returned no words. Ignore discarded clicks and filtered echoes.
                        if end != nil, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.orbMeter.stage = .missed
                            let next = self.generation
                            Task { [weak self] in
                                try? await Task.sleep(for: .seconds(1.6))
                                guard let self, self.generation == next, self.orbMeter.stage == .missed else { return }
                                self.orbMeter.stage = .listening
                            }
                        }
                        self.onPartial("")
                    }
                }
            })
            return
        }
        guard let recognizer else { return }
        if #available(macOS 26.0, *), let locale = KumoroModernSpeech.locale, !KumoroModernSpeech.failed {
            echo.newUtterance()
            transcript = ""
            partial = ""
            task = nil
            feed.replace(KumoroModernSink(locale: locale, vocabulary: Self.vocabulary, onText: { [weak self] text in
                DispatchQueue.main.async { self?.heard(text, final: false, failed: false, token: token) }
            }, onFail: { [weak self] why in
                DispatchQueue.main.async {
                    guard let self, token == self.generation, !KumoroModernSpeech.failed else { return }
                    KumoroModernSpeech.failed = true
                    Log.app.error("kumoro voice: SpeechTranscriber failed, using the older recognizer: \(why, privacy: .public)")
                    if token == self.generation { self.restart() }
                }
            }))
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.taskHint = .dictation
        req.contextualStrings = Self.vocabulary
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        feed.replace(KumoroLegacySink(req))
        echo.newUtterance()
        transcript = ""
        partial = ""
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let failed = error != nil
            DispatchQueue.main.async { self?.heard(text, final: final, failed: failed, token: token) }
        }
    }

    private func heard(_ text: String?, final: Bool, failed: Bool, token: Int) {
        guard token == generation else { return }
        if muted {
            if let text {
                let clean = echo.userText(text, final: final, now: now)
                if KumoroSpokenCommand.isStop(clean) || (KumoroGate.normalized(clean) == "quiet" || KumoroSpokenCommand.addressed(KumoroGate.normalized(clean)) == "stop") {
                    onPartial(clean)
                }
            }
            return
        }
        if let text, text != transcript {
            transcript = text
            lastChange = now
            let clean = echo.userText(text, final: false, now: now)
            quickCommand = KumoroSpokenCommand.quick(clean)
            if clean != partial {
                partial = clean
                onPartial(clean)
            }
        }
        guard generation == token else { return }
        if failed { restart() }
        else if final, text != nil { finish(final: true) }
        else if final { restart() }
    }

    /// Words the recognizer otherwise gets wrong: Kumoro's own names and the apps that are running.
    static var vocabulary: [String] {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        return Array(Set(["Kumoro", "Excalidraw", "whiteboard", "Claude", "Chrome", "Safari"] + apps)).prefix(60).map { $0 }
    }

    /// Fixes names the recognizer keeps getting wrong ("Excalara", "Excel draw" → Excalidraw; plain "Excel" stays).
    nonisolated static func fixNames(_ text: String) -> String {
        let patterns = [#"(?i)\b(excal\w*|exc?al+i ?\w*draw|excel ?draw|ex ?cali ?draw|escali\w*)\b"#: "Excalidraw",
                        #"(?i)\bkumo ro\b"#: "Kumoro"]
        var out = text
        for (p, name) in patterns { out = out.replacingOccurrences(of: p, with: name, options: .regularExpression) }
        return out
    }

    private var finalizing: TimeInterval?

    private func finish(final: Bool = false) {
        if !final, let sink = feed.current as? KumoroLegacySink {
            if let started = finalizing {
                if now - started > 3 { restart() }
            } else {
                finalizing = now
                feed.detach()
                sink.end()
            }
            return
        }
        if !final, finalizing != nil {
            if now - (finalizing ?? now) > 3 { restart() }
            return
        }
        // Estimate the endpoint before recognizer finalization, including its silence timer in latency.
        let endpoint = lastAudible.flatMap { now - $0 <= pause + 2 ? $0 : nil }
        lastAudible = nil
        if #available(macOS 26.0, *), let sink = feed.current as? KumoroModernSink {
            // Take the finalized text of this sentence while the next one is already listening.
            let heard = transcript
            var filter = echo
            feed.detach()
            restart()
            let successor = generation
            guard !heard.trimmingCharacters(in: .whitespaces).isEmpty else { sink.end(); return }
            Task { [weak self] in
                let text = await sink.finish()
                // A stop, new utterance or playback while finalizing supersedes stale speech.
                guard let self, self.running, !self.muted, self.generation == successor, self.transcript.isEmpty else { return }
                let clean = Self.fixNames(filter.userText(text, final: true, now: self.now))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { self.onFinal(clean, endpoint) }
            }
            return
        }
        let text = Self.fixNames(echo.userText(transcript, final: true, now: now)).trimmingCharacters(in: .whitespacesAndNewlines)
        restart()
        if !text.isEmpty { onFinal(text, endpoint) }
    }

    private func restart() {
        task?.cancel(); task = nil
        guard running, !muted else { return }
        beginTask()
    }
}

/// A finger snap or clap: a sharp, very short peak well above the recent background level.
final class SnapDetector: @unchecked Sendable {
    private let lock = NSLock()
    private var background: Float = 0.01
    private var cooldownUntil: TimeInterval = 0

    /// Returns (smoothed level 0…1, snapped).
    func feed(_ buffer: AVAudioPCMBuffer) -> (Float, Bool) {
        guard let ch = buffer.floatChannelData?[0] else { return (0, false) }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return (0, false) }
        var peak: Float = 0, sum: Float = 0
        for i in 0..<n { let v = abs(ch[i]); peak = max(peak, v); sum += v * v }
        let rms = (sum / Float(n)).squareRoot()
        return lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            // Crest factor: a snap is a spike (high peak vs its own RMS) far above the room's level.
            let snapped = now > cooldownUntil && peak > 0.35 && peak > background * 14 && peak / max(rms, 0.0001) > 6
            if snapped { cooldownUntil = now + 0.8 }
            background = background * 0.97 + rms * 0.03
            return (min(1, rms * 12), snapped)
        }
    }
}

/// Presentation only. The input tap delivers a level even in a quiet room.
struct KumoroVoiceConnection {
    private(set) var request: ContinuousClock.Instant?
    var pending: Bool { request != nil }

    @discardableResult
    mutating func begin(at now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant {
        request = now
        return now
    }

    mutating func cancel() { request = nil }

    mutating func connected(at now: ContinuousClock.Instant = .now) -> UISound? {
        guard let start = request else { return nil }
        cancel()
        return start.duration(to: now) >= .milliseconds(450) ? .ready : .listenStart
    }
}
