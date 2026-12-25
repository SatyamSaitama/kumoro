import AVFoundation
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroEchoTests {
    @Test func aFailingEchoCancellerIsCaughtEvenWithStraySamples() {
        // A quiet room: plenty of buffers, low but real noise.
        #expect(!KumoroVoice.soundIsDead(peak: 0.004, buffers: 90, silent: 0, seconds: 2))
        // Faulted voice processing: mostly exact zeros with the odd stray sample (the old single-peak check passed this).
        #expect(KumoroVoice.soundIsDead(peak: 0.003, buffers: 90, silent: 70, seconds: 2))
        // Nothing, or almost nothing, arriving at all.
        #expect(KumoroVoice.soundIsDead(peak: 0.2, buffers: 3, silent: 0, seconds: 2))
        #expect(KumoroVoice.soundIsDead(peak: 0.0001, buffers: 90, silent: 10, seconds: 2))
    }

    @Test func rejectsPlaybackForItsFullDurationAndDelayedFinal() {
        var filter = KumoroEchoFilter()
        filter.started("I can see your calendar. The next meeting starts at noon.")
        #expect(filter.userText("your calendar, the next", final: false, now: 31).isEmpty)
        #expect(filter.userText("the next meeting starts at noon", final: true, now: 32).isEmpty)
        #expect(filter.suppressSnaps(now: 32))
        filter.ended(now: 33)
        #expect(filter.suppressSnaps(now: 33.1))
        #expect(filter.userText("The next meeting starts at noon.", final: true, now: 35).isEmpty)
        filter.newUtterance()
        #expect(!filter.suppressSnaps(now: 35))
        #expect(filter.userText("The next meeting", final: false, now: 35) == "The next meeting")
    }

    @Test func toleratesRecognitionErrorsWithoutSwallowingStop() {
        var filter = KumoroEchoFilter()
        filter.started("The calendar is open on your screen.")
        #expect(filter.userText("The calendar was open on your screen", final: true, now: 4).isEmpty)
        #expect(filter.userText("the calendar open on your screen", final: true, now: 4).isEmpty)
        #expect(filter.userText("the calendar is is open on your screen", final: true, now: 4).isEmpty)
        #expect(filter.userText("Stop!", final: false, now: 5) == "Stop!")
        #expect(filter.userText("the calendar is open stop", final: false, now: 5) == "stop")
        #expect(filter.userText("the calendar is open stop on your screen", final: true, now: 5) == "stop")
    }

    @Test func keepsOnlyTheInterruptingWordsAcrossRevisions() {
        var filter = KumoroEchoFilter()
        filter.started("Here are the results from yesterday.")
        #expect(filter.userText("Here are the results", final: false, now: 1).isEmpty)
        #expect(filter.userText("Here are the results actually", final: false, now: 1.2) == "actually")
        filter.ended(now: 1.2)
        let mixed = "Here are the results. Actually, show me next week."
        #expect(filter.userText(mixed, final: true, now: 3) == "Actually, show me next week.")
        filter.newUtterance()
        #expect(filter.userText("Next", final: true, now: 4) == "Next")
    }

    @Test func spokenApprovalPromptCannotConfirmItself() {
        var filter = KumoroEchoFilter()
        filter.started("This step needs your permission. Should I proceed?")
        #expect(filter.userText("should I proceed", final: true, now: 0.1).isEmpty)
        #expect(filter.userText("Should I proceed? Go ahead.", final: true, now: 0.2) == "Go ahead.")
    }
}

extension KumoroSessionTests {
    @MainActor @Test func interruptionStopsSpeechAndKeepsTheWholeUtterance() async {
        let planner = FakePlanner([#"{"reply":"Done","next":"done"}"#])
        let s = await makeSession(planner, actor: RecordingActor())
        var stops = 0
        var callbacks: [() -> Void] = []
        s.speak = { _, done in callbacks.append(done) }
        s.stopSpeaking = { stops += 1 }
        s.speakNow("Here is the full answer")
        #expect(s.isSpeaking)
        s.heardPartial("Open Safari")
        #expect(!s.isSpeaking && stops == 1)
        s.heardFinal("Open Safari instead")
        await waitUntil { s.goal == nil }
        #expect(planner.turns.map(\.goal) == ["Open Safari instead"])
        s.speakNow("The next answer")
        callbacks[0]()
        #expect(s.isSpeaking)
        callbacks[1]()
        #expect(!s.isSpeaking)
        await s.end(reason: nil)
    }

    @MainActor @Test func stopDuringWorkCancelsLocallyAndKeepsSession() async {
        let planner = FakePlanner([#"{"steps":[{"op":"click","at":"e2"}],"next":"done"}"#])
        planner.delays[0] = 2
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.submit("Choose green")
        await waitUntil { !planner.turns.isEmpty }
        s.heardPartial("Stop")
        #expect(s.goal == nil)
        s.heardFinal("Stop!")
        #expect(s.isActive && s.goal == nil && s.partialTranscript.isEmpty)
        #expect(planner.turns.count == 1 && actor.ran.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func partialApprovalNeverActsAndFinalRefusalWins() async {
        let actor = RecordingActor()
        let planner = FakePlanner([#"{"steps":[{"op":"click","at":"e3"}],"next":"done"}"#])
        let s = await makeSession(planner, actor: actor)
        s.submit("Send the message")
        await waitUntil { s.approval != nil }
        s.speak = { _, _ in }
        s.stopSpeaking = {}
        s.speakNow("Should I proceed?")
        s.heardPartial("Go ahead")
        #expect(s.approval != nil && !s.isSpeaking && actor.ran.isEmpty)
        s.heardFinal("Cancel")
        #expect(s.approval == nil && s.goal == nil && actor.ran.isEmpty)
        await s.end(reason: nil)
    }

    /// Live 24 Dec: "Chrome isn't one of the apps you've shared", though Chrome had been named a request earlier.
    @MainActor @Test func opensAppsNamedEarlierAndTheBrowser() async {
        let planner = FakePlanner([#"{"reply":"Do you want me to open Notes?","next":"done"}"#])
        let s = await makeSession(planner, actor: RecordingActor())
        func may(_ app: String, _ goal: String, _ scope: KumoroScope = .display(1), browsers: Set<String> = []) -> Bool {
            s.mayOpen(app, goal: goal, scope: scope, browsers: browsers)
        }
        #expect(!may("Google Chrome", "open a new tab"))
        #expect(may("Google Chrome", "open a new tab", browsers: ["Google Chrome"]))
        #expect(may("Chrome", "open a new tab", browsers: ["Google Chrome"]))
        #expect(!may("Mail", "open a new tab", browsers: ["Google Chrome"]))
        #expect(!may("Google Chrome", "open chrome", .window(1, app: "Claude", title: ""), browsers: ["Google Chrome"]))
        s.submit("What's in Excel?")
        await waitUntil { !s.conversation.isEmpty }
        #expect(may("Microsoft Excel", "now sum it"))
        #expect(may("Notes", "yes"))
        #expect(!may("Notes", "no"))
        #expect(!may("Notes", "sum it"))
        await s.end(reason: nil)
    }

    @Test func failureLogLeavesOutTheModelsWords() {
        for error in [KumoroParseError.unknownKey("Alice"), .unknownOp("Alice")] { #expect(!KumoroSession.loggable(error).contains("Alice")) }
        #expect(!KumoroSession.loggable(KumoroAPIProblem.declined("Alice")).contains("Alice"))
        #expect(KumoroSession.loggable(KumoroParseError.empty) == "The model's reply was empty.")
        #expect(KumoroShortcuts.normalized(KumoroSpokenCommand.joinedName("Hey kumo ro new tab")) == "new tab")
    }

    @MainActor @Test func offersClaudeOnlyWhenChatGPTIsOut() async {
        let s = await makeSession(FakePlanner([]), actor: RecordingActor())
        #expect(!s.offersClaude)
        s.switchToClaude()
        #expect(s.engine == .claude && s.lastError == nil)
        await s.end(reason: nil)
    }

    @MainActor @Test func fastAnswerWaitsForVoiceFinal() async throws {
        let planner = FakePlanner([#"{"reply":"The green tab","next":"done"}"#])
        let s = await makeSession(planner, actor: RecordingActor())
        s.heardPartial("Which tab is selected")
        await waitUntil { !planner.turns.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        #expect(s.reply == nil)
        s.heardFinal("Which tab is selected?")
        await waitUntil { s.goal == nil }
        #expect(s.reply == "The green tab" && planner.turns.count == 1)
        await s.end(reason: nil)
    }
}

@Test func misheardNamesAreFixedButExcelStays() {
    #expect(KumoroVoice.fixNames("Open Excalara and draw a cat") == "Open Excalidraw and draw a cat")
    #expect(KumoroVoice.fixNames("open excel draw please") == "open Excalidraw please")
    #expect(KumoroVoice.fixNames("open Excel and sum column B") == "open Excel and sum column B")
    #expect(KumoroVoice.fixNames("hey kumo ro") == "hey Kumoro")
}

@Test func answersToItsNameInOneWordOrTwo() {
    for name in ["hey kumo", "kumo", "hey cuomo", "kumoro", "hey kumoro", "kumo ro"] {
        #expect(KumoroSpokenCommand.addressed(name + " open finder") == "open finder")
    }
}

/// Runs only with KUMORO_SPEECH_SAMPLE=<audio file>: the newer on-device model transcribes a recording.
@Suite struct KumoroModernSpeechSampleTests {
    @MainActor @Test func transcribesARecording() async throws {
        guard let path = ProcessInfo.processInfo.environment["KUMORO_SPEECH_SAMPLE"] else { return }
        guard #available(macOS 26.0, *) else { return }
        await KumoroModernSpeech.resolve()
        let locale = try #require(KumoroModernSpeech.locale)
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        final class Box: @unchecked Sendable { var text = ""; var failed: String? }
        let box = Box()
        let started = Date()
        let sink = KumoroModernSink(locale: locale, vocabulary: KumoroVoice.vocabulary,
                                     onText: { box.text = $0 }, onFail: { box.failed = $0 })
        let chunk: AVAudioFrameCount = 1024
        while file.framePosition < file.length {
            let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk)!
            try file.read(into: b, frameCount: chunk)
            sink.append(b)
            try await Task.sleep(for: .milliseconds(Int(1000 * Double(chunk) / file.processingFormat.sampleRate)))   // real time
        }
        let spoken = Date()
        let final = KumoroVoice.fixNames(await sink.finish())
        print("SPEECH SAMPLE [\(locale.identifier(.bcp47))] audio \(String(format: "%.1f", spoken.timeIntervalSince(started))) s, finalized in \(Int(Date().timeIntervalSince(spoken) * 1000)) ms: \(final) \(box.failed ?? "")")
        #expect(box.failed == nil && !final.isEmpty)
    }
}

@MainActor @Suite struct KumoroPreferenceIsolationTests {
    @Test func temporarySessionDoesNotChangeTheUsersVoicePreference() {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: "kumoro.speak") as? Bool
        let testSession = KumoroSession(engine: .claude)
        testSession.speakReplies = !(before ?? true)
        #expect((defaults.object(forKey: "kumoro.speak") as? Bool) == before)
    }
}
