import AVFoundation
import Foundation
import Speech

/// Hands-free conversation: listen → detect the end of your sentence → answer out loud → listen again.
/// Talking over the assistant interrupts it. Everything stays on-device.
extension AppState {
    func toggleConversation() {
        if conversationActive { endConversation(say: "Okay, I'll stop listening.") } else { startConversation() }
    }

    func startConversation() {
        guard !conversationActive else { return }
        conversationActive = true
        conversationOneShot = false
        conversationLastHeard = Date()
        record("conversation.start", "")
        say("I'm listening.")
        startConversationTimer()
    }

    /// It just asked you something ("shall I send it?"): listen for your answer without you pressing the talk keys,
    /// once, then go back to push-to-talk.
    func listenForAnswer() {
        guard !conversationActive, talkTestImage == nil, call == nil else { return }
        conversationActive = true
        conversationOneShot = true
        conversationLastHeard = Date()
        conversationListenStarted = Date()
        record("conversation.answer_listen", "")
        startConversationTimer()
    }

    private func startConversationTimer() {
        conversationTimer?.invalidate()
        conversationTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { _ in
            Task { @MainActor in AppState.shared.conversationTick() }
        }
    }

    func endConversation(say message: String? = nil) {
        guard conversationActive else { return }
        conversationActive = false
        conversationTimer?.invalidate()
        conversationTimer = nil
        bargeIn.stop()
        if speech.isRecording { speech.cancelListening() }
        record("conversation.end", "")
        if let message { say(message) }
    }

    /// Runs the listen/answer loop.
    func conversationTick() {
        guard conversationActive else { return }
        switch speech.state {
        case .listening:
            let t = speech.liveTranscript
            if t != conversationLastTranscript {
                conversationLastTranscript = t
                conversationLastChange = Date()
                if !t.isEmpty { conversationLastHeard = Date() }
            }
            // End of sentence: words heard, then ~0.9 s of no change.
            if !t.isEmpty, Date().timeIntervalSince(conversationLastChange) > 0.9 {
                conversationLastTranscript = ""
                speech.endListening()
            } else if conversationOneShot, t.isEmpty, Date().timeIntervalSince(conversationListenStarted) > 6 {
                // "Hey clicky" and then silence: don't hog the mic — go back to listening for the wake phrase.
                record("conversation.answer_timeout", "")
                speech.cancelListening()
                conversationOneShot = false
                endConversation()
            } else if t.isEmpty, Date().timeIntervalSince(conversationListenStarted) > 50 {
                speech.cancelListening()   // recycle long silent sessions
            }
        case .speaking:
            if !bargeIn.running { bargeIn.start(ignoring: { AppState.shared.speech.captionText }) { AppState.shared.interruptSpeech() } }
        case .idle, .error:
            bargeIn.stop()
            speech.clearError()
            if conversationOneShot, Date().timeIntervalSince(conversationLastHeard) > 20 {
                conversationOneShot = false
                endConversation()   // no answer: back to push-to-talk; the question stays open for a while
                return
            }
            if Date().timeIntervalSince(conversationLastHeard) > 120 { endConversation(say: "I'll stop listening now."); return }
            // Wait until any answer is finished (and a moment for the room to go quiet), then listen again.
            guard !talkBusy, !isBusyAnswering, Date().timeIntervalSince(conversationLastSpokeAt) > 0.4 else { return }
            conversationListenStarted = Date()
            conversationLastChange = Date()
            Task { await beginVoice(mode: .talk) }
        default:
            break
        }
        if speech.state == .speaking { conversationLastSpokeAt = Date() }
    }

    private var isBusyAnswering: Bool { coordinatorGenerating }

    func interruptSpeech() {
        guard conversationActive, speech.state == .speaking || speech.state == .paused else { return }
        record("conversation.barge_in", "")
        speech.stopSpeaking()
        bargeIn.stop()
        conversationLastSpokeAt = .distantPast
    }

    /// "Bye", "thanks, bye", "that's it", "go to sleep", "stop listening"… — the whole utterance is a sign-off.
    static func isConversationExit(_ t: String) -> Bool {
        let s = t.lowercased().replacingOccurrences(of: "[^a-z' ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        if s.contains("wake word") || s.contains("listening for me") { return false }   // a settings command, handled elsewhere
        let whole: Set<String> = ["bye", "bye now", "ok bye", "okay bye", "thanks bye", "thank you bye", "bye thanks", "bye thank you",
                                  "see you", "see ya", "see you later", "that's it", "thats it", "that's all", "thats all",
                                  "nothing else", "no thanks", "no thank you", "never mind", "nevermind", "i'm done", "im done",
                                  "go to sleep", "be quiet", "shush",
                                  "thanks that's all", "thank you that's all", "that'll be all", "all done", "cheers"]
        // Strip a wake phrase or name in front ("companion, bye").
        let trimmed = s.replacingOccurrences(of: "^(hey |ok |okay )?(kumoro|companion|clicky|buddy)( )?", with: "", options: .regularExpression)
        if whole.contains(s) || whole.contains(trimmed) { return true }
        return ["stop listening", "goodbye", "good bye", "bye bye", "bye for now", "talk to you later", "talk later", "end conversation",
                "stop the conversation", "that is all", "go to sleep", "we're done", "we are done"].contains { s.contains($0) }
    }
}

/// Listens while the assistant speaks; fires when the user starts talking (words that aren't the assistant's own).
@MainActor
final class BargeInDetector {
    private let mic = MicSource()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var running = false

    func start(ignoring spoken: @escaping @MainActor () -> String, onUser: @escaping @MainActor () -> Void) {
        guard !running, let rec = SFSpeechRecognizer(locale: .current), rec.isAvailable, rec.supportsOnDeviceRecognition else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        guard (try? mic.prepare(uid: AppState.shared.settings.inputDeviceUID)) != nil,
              (try? mic.start(bufferSize: 1024) { buf in req.append(buf) }) != nil else { mic.stop(); return }
        running = true
        request = req
        task = rec.recognitionTask(with: req) { result, _ in
            guard let text = result?.bestTranscription.formattedString.lowercased() else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let own = Set(spoken().lowercased().split { !$0.isLetter }.map(String.init))
                    let words = text.split { !$0.isLetter }.map(String.init)
                    // The mic also hears the assistant; only words it isn't saying count as the user.
                    let foreign = words.filter { $0.count > 1 && !own.contains($0) }
                    if foreign.count >= 2 { onUser() }
                }
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        mic.stop()
    }
}
