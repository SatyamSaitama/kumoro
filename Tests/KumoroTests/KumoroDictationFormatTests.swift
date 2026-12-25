import Testing
@testable import Kumoro

/// dictation should come out formatted as it's written, like Wispr Flow.
@Suite struct KumoroDictationFormatTests {
    @Test func acceptsTidiedSpeech() {
        let said = "um so I think we should uh meet on tuesday no wait thursday at three"
        #expect(KumoroDictationFormat.accept("I think we should meet on Thursday at three.", speech: said) == "I think we should meet on Thursday at three.")
        #expect(KumoroDictationFormat.accept("“Sounds good.”", speech: "sounds good") == "Sounds good.")
        #expect(KumoroDictationFormat.accept("```\nBuy milk.\n```", speech: "buy milk") == "Buy milk.")
    }

    @Test func rejectsAnswersAndRewrites() {
        // The model answered instead of writing what was said.
        #expect(KumoroDictationFormat.accept("The capital of France is Paris, a beautiful historic city.", speech: "what is the capital of france") == nil)
        #expect(KumoroDictationFormat.accept(String(repeating: "word ", count: 80), speech: "write a poem") == nil)
        #expect(KumoroDictationFormat.accept("   ", speech: "hello there") == nil)
    }

    @Test func listsAreKept() {
        let said = "three things first eggs second bread third coffee"
        let list = "Three things:\n1. Eggs\n2. Bread\n3. Coffee"
        #expect(KumoroDictationFormat.accept(list, speech: said) == list)
    }

    @Test func spacingAndShortWords() {
        #expect(KumoroDictationFormat.joined("Thanks.", after: "Hi Ana,") == " Thanks.")
        #expect(KumoroDictationFormat.joined("Thanks.", after: "Hi Ana, ") == "Thanks.")
        #expect(KumoroDictationFormat.joined(", and you", after: "Fine") == ", and you")
        // The model repeated what was already in the field.
        #expect(KumoroDictationFormat.joined("Meeting moved to 4 pm.", after: "Meeting moved to") == " 4 pm.")
        #expect(KumoroDictationFormat.joined("to the store.", after: "I went") == " to the store.")
        #expect(!KumoroDictationFormat.needsModel("comma"))
        #expect(!KumoroDictationFormat.needsModel("spell a b c"))
        #expect(!KumoroDictationFormat.needsModel("hello"))
        #expect(KumoroDictationFormat.needsModel("see you tomorrow"))
    }

    @MainActor @Test func promptCarriesAppAndContext() {
        let p = KumoroDictationFormat.prompt(speech: "ok", app: "Slack", before: "")
        #expect(p.contains("App: Slack") && p.contains("(empty field)"))
        #expect(KumoroPlannerRole.dictation.instructions.contains("Never add content"))
    }
}

/// hold a key to dictate in any app, like Wispr Flow, using Kumoro's existing hold-to-dictate.
@Suite(.serialized) struct KumoroHeldDictationTests {
    @Test func dictationKeysDontTriggerKumorosChord() {
        var chord = KumoroChord()
        #expect(chord.update([.control]) == .none)
        #expect(chord.update([.control, .function]) == .none)
        #expect(chord.update([]) == .none)
        // ⌃⌥ still arms Kumoro afterwards.
        #expect(chord.update([.control, .option]) == .arm)
    }

    @MainActor @Test func aLiveSessionIgnoresWordsBeingDictated() async throws {
        let planner = FakePlanner(["k cmd+n\ndone"]), actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = false
        s.heldDictationUntil = .distantFuture
        s.heardPartial("Kumo open a new note")
        s.heardFinal("Kumo open a new note")
        try await Task.sleep(for: .milliseconds(300))
        #expect(planner.turns.isEmpty && actor.ran.isEmpty && s.goal == nil)
        s.heldDictationUntil = .distantPast
    }

    @MainActor @Test func heldDictationTypesTidiedText() async {
        let s = await makeSession(FakePlanner([]), actor: RecordingActor())
        s.makePlanner = { role in role == .dictation ? FakePlanner(["See you at four."]) : nil }
        s.dictationFormatted = true
        #expect(await s.heldDictationText("uh see you at three no wait four").hasSuffix("See you at four."))
        s.dictationFormatted = false
        #expect(await s.heldDictationText("uh see you at three").hasSuffix("uh see you at three"))
    }
}
