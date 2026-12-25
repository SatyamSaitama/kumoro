import AVFoundation
import Foundation
import Speech

/// "Hey Companion": listens on-device for the wake phrase, then hands over whatever you said after it
/// ("hey kumoro, turn the volume down") — or, if you only said the phrase, opens the mic for your request.
/// Audio never leaves the Mac: it only runs with on-device recognition. (Idea from OpenClicky's wake-word gate.)
@MainActor
final class WakeWordListener {
    private let mic = MicSource()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var running = false
    /// The phrase was heard and it's now catching the rest of the sentence.
    private(set) var heard = false
    private var startedAt = Date()
    private var heardAt = Date()
    private var lastChange = Date()
    private var text = ""
    private var localSink: KumoroParakeetSink?
    private var strict = false
    private var finishing: Date?
    private var phrase = "hey kumoro"
    private var session = UUID()
    var onWake: ((String) -> Void)?

    static var permitted: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Lowercase letters and digits only, single spaces.
    nonisolated static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Ways recognition tends to hear the phrase ("hey kumoro" → "hey kumoros", "a companion", "okay companion").
    nonisolated static func variants(of phrase: String) -> [String] {
        let p = normalize(phrase)
        let words = p.split(separator: " ").map(String.init)
        guard let last = words.last else { return [] }
        var out = [p, p + "s"]
        if words.count >= 2, ["hey", "hi", "ok", "okay"].contains(words[0]) {
            let rest = words.dropFirst().joined(separator: " ")
            out += ["hey \(rest)", "hay \(rest)", "hi \(rest)", "ok \(rest)", "okay \(rest)", "a \(rest)"]
        } else if words.count == 1 {
            out.append("hey \(last)")
        }
        return Array(Set(out))
    }

    /// What was said after the wake phrase, or nil if the phrase isn't there.
    nonisolated static func command(after phrase: String, in transcript: String) -> String? {
        if let exact = exactCommand(after: phrase, in: transcript) { return exact }
        return fuzzyCommand(after: phrase, in: transcript)
    }

    /// Recognition mangles unusual names ("clicky" → "quickie", "click e", "clique"). Accept a greeting word followed by
    /// something that sounds close to the name (edit distance, letters only), also when it was split into two words.
    nonisolated static func fuzzyCommand(after phrase: String, in transcript: String) -> String? {
        let p = normalize(phrase).split(separator: " ").map(String.init)
        let greetings: Set<String> = ["hey", "hi", "hay", "ok", "okay", "a", "hei", "yo"]
        guard let name = p.last, name.count >= 4 else { return nil }
        let needsGreeting = p.count >= 2 && greetings.contains(p[0])
        let w = normalize(transcript).split(separator: " ").map(String.init)
        guard !w.isEmpty else { return nil }
        for i in 0..<w.count {
            if needsGreeting { guard i > 0, greetings.contains(w[i - 1]) else { continue } }
            for span in [2, 1] where i + span <= w.count {   // "click e" before "click"
                let heard = w[i..<(i + span)].joined()
                if soundsLike(heard, name) {
                    return w[(i + span)...].joined(separator: " ")
                }
            }
        }
        return nil
    }

    /// A rough sound key: c/k/q/ck → k, "qu" → kw, "ph" → f, final y/ie/ey/ee/e-ending sounds → i, doubled letters collapsed.
    nonisolated static func soundKey(_ w: String) -> String {
        var s = w.lowercased()
        for (a, b) in [("que", "k"), ("qu", "kw"), ("ck", "k"), ("ph", "f"), ("c", "k"), ("q", "k"), ("z", "s")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        for end in ["ie", "ey", "ee", "y", "e"] where s.hasSuffix(end) && s.count > end.count + 1 {
            s = String(s.dropLast(end.count)) + (end == "e" ? "" : "i")
            break
        }
        var out = ""
        for ch in s where ch != out.last { out.append(ch) }
        return out
    }

    /// Close enough to be the same spoken word: sound keys within a small edit distance, same first sound.
    nonisolated static func soundsLike(_ a: String, _ b: String) -> Bool {
        let x = Array(soundKey(a)), y = Array(soundKey(b))
        guard x.count >= 3, abs(x.count - y.count) <= 2, x[0] == y[0] else { return false }
        var d = Array(0...y.count)
        for i in 1...x.count {
            var prev = d[0]; d[0] = i
            for j in 1...y.count {
                let cur = d[j]
                d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        // A trailing vowel sound dropped ("clique" for "clicky") or one letter off counts.
        let dropsEnding = x.count + 1 == y.count && y.last == "i" && Array(y.dropLast()) == x
        return dropsEnding || Double(d[y.count]) <= max(1, Double(y.count) * 0.25)
    }

    nonisolated static func exactCommand(after phrase: String, in transcript: String) -> String? {
        let t = normalize(transcript)
        let hits = variants(of: phrase).compactMap { v -> Range<String.Index>? in
            guard let r = t.range(of: v) else { return nil }
            // Whole words only ("a companion" must not match inside "data companion…" mid-word).
            let before = r.lowerBound == t.startIndex || t[t.index(before: r.lowerBound)] == " "
            let after = r.upperBound == t.endIndex || t[r.upperBound] == " "
            return before && after ? r : nil
        }
        guard let r = hits.min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        return String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    /// Why the last start failed, in plain words (nil when it's listening fine).
    private(set) var problem: String?

    @discardableResult
    func start(phrase: String, strict: Bool = false) -> Bool {
        guard !running else { return false }
        if strict && KumoroVoice.useParakeet { return startParakeet() }
        guard Self.permitted else { problem = "To hear my name I need Microphone and Speech Recognition."; return false }
        // Prefer a recognizer that runs on this Mac: the current language, else English.
        let candidates = [SFSpeechRecognizer(locale: .current), SFSpeechRecognizer(locale: Locale(identifier: "en-US"))].compactMap { $0 }
        guard let rec = candidates.first(where: { $0.isAvailable && $0.supportsOnDeviceRecognition }) else {
            problem = "Your Mac can't recognise speech on-device for this language, and I never send wake-word audio away. Hold the talk keys instead."
            return false
        }
        problem = nil
        self.strict = strict
        finishing = nil
        self.phrase = phrase.isEmpty ? "hey kumoro" : phrase
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        req.taskHint = .search
        req.contextualStrings = strict ? ["Hey Kumo", "Kumo", "Kumoro"] : [self.phrase]
        guard (try? mic.prepare(uid: AppState.shared.settings.inputDeviceUID)) != nil else {
            problem = "I can't find a microphone. Plug one in or pick one in Settings › Voice."; return false
        }
        guard (try? mic.start(bufferSize: 1024) { buf in req.append(buf) }) != nil else {
            mic.stop(); problem = "Another app is using the microphone. I'll try again in a few seconds."; return false
        }
        running = true
        heard = false
        text = ""
        startedAt = Date()
        request = req
        let id = UUID()
        session = id
        task = rec.recognitionTask(with: req) { [weak self] result, error in
            let t = result?.bestTranscription.formattedString
            let finalized = result?.isFinal == true && error == nil
            let ended = error != nil || result?.isFinal == true
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let t { self?.received(t, session: id) }
                    // Recognition ended by itself (silence, an error): hand over if the phrase was heard, else restart
                    // right away instead of sitting deaf until the next recycle.
                    if ended, let self, self.running, self.session == id {
                        if self.strict {
                            let command = finalized ? t.flatMap(Self.kumoroCommand) : nil
                            self.stop()
                            if let command { self.onWake?(command) }
                        } else if self.heard { self.lastChange = .distantPast; self.tick() } else { self.stop() }
                    }
                }
            }
        }
        return true
    }

    private func startParakeet() -> Bool {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            problem = "Allow microphone access for wake listening."
            return false
        }
        let id = UUID()
        session = id
        strict = true
        phrase = "Kumo"
        text = ""
        problem = nil
        heard = false
        let sink = KumoroParakeetSink(pause: 0.95, allowQuick: false, detect: { KumoroParakeet.shared.voice($0, completion: $1) }) { [weak self] text, final, _ in
            DispatchQueue.main.async {
                guard let self, self.running, self.session == id else { return }
                guard let text else {
                    KumoroParakeet.noteFailure()   // the next start uses Apple Speech
                    if !Self.permitted { self.problem = KumoroParakeet.Problem.unavailable.localizedDescription }
                    AppState.shared.wakeRetryAt = Date().addingTimeInterval(Self.permitted ? 1 : 30)
                    self.stop()
                    return
                }
                self.received(text, session: id)
                if final {
                    let command = Self.kumoroCommand(text)
                    self.stop()
                    if let command { self.onWake?(command) }
                }
            }
        }
        localSink = sink
        do {
            _ = try mic.prepare(uid: AppState.shared.settings.inputDeviceUID)
            try mic.start { sink.append($0) }
            running = true
            return true
        } catch {
            localSink = nil
            mic.stop()
            problem = "Check the selected microphone."
            return false
        }
    }

    nonisolated static func kumoroCommand(_ text: String) -> String? {
        KumoroSpokenCommand.addressed(normalize(text))
    }

    private func received(_ t: String, session id: UUID) {
        guard running, id == session, t != text else { return }
        text = t
        lastChange = Date()
        if !heard, (strict ? Self.kumoroCommand(t) : Self.command(after: phrase, in: t)) != nil {
            heard = true
            heardAt = Date()
            UISound.listenStart.play()
            Router.shared.cursorWake()
        }
    }

    /// Called a few times a second: after the phrase, wait for a short pause, then hand over the rest.
    /// Long idle sessions are recycled (on-device recognition slows down on very long audio).
    func tick() {
        guard running, localSink == nil else { return }
        let now = Date()
        if heard {
            if now.timeIntervalSince(lastChange) > 1.1 || now.timeIntervalSince(heardAt) > 10 {
                if strict {
                    if let finishing {
                        if now.timeIntervalSince(finishing) > 3 { stop() }
                    } else {
                        finishing = now
                        request?.endAudio()
                    }
                    return
                }
                let command = Self.command(after: phrase, in: text) ?? ""
                stop()
                onWake?(command)
            }
        } else if now.timeIntervalSince(startedAt) > 50 {
            stop()   // the supervisor starts a fresh one
        }
    }

    func stop() {
        guard running else { return }
        running = false
        heard = false
        session = UUID()
        localSink?.end(); localSink = nil
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        mic.stop()
    }
}

/// Turns the Mac's volume down while you're talking to it, and back up after (from OpenClicky's audio ducker).
@MainActor
final class ListeningDucker {
    private var restoreTo: Int?
    private var quietSince = Date.distantPast
    private let duckedLevel = 12

    func update(listening: Bool, enabled: Bool) {
        if listening, enabled {
            quietSince = Date()
            guard restoreTo == nil else { return }
            guard let v = (try? SystemControls.script("output volume of (get volume settings)")).flatMap({ Int($0) }) else { restoreTo = -1; return }
            restoreTo = v
            if v > duckedLevel { fade(from: v, to: duckedLevel) }
        } else if let v = restoreTo, Date().timeIntervalSince(quietSince) > 0.6 {
            restoreTo = nil
            guard v > duckedLevel else { return }
            // Only put it back if nobody changed it meanwhile.
            let now = (try? SystemControls.script("output volume of (get volume settings)")).flatMap { Int($0) }
            if now == nil || now == duckedLevel { fade(from: duckedLevel, to: v) }
        }
    }

    private var fading: Task<Void, Never>?

    /// A short ramp instead of a jump, like Clicky's music fade (about a quarter second).
    private func fade(from a: Int, to b: Int) {
        fading?.cancel()
        fading = Task { @MainActor in
            let steps = 5
            for i in 1...steps {
                guard !Task.isCancelled else { return }
                let level = a + (b - a) * i / steps
                _ = try? SystemControls.script("set volume output volume \(level)")
                if i < steps { try? await Task.sleep(for: .milliseconds(50)) }
            }
        }
    }
}
