import AppKit
import Testing
@testable import Kumoro

@Suite struct KumoroChordTests {
    let pair: NSEvent.ModifierFlags = [.control, .option]

    @Test func quickTapListensOnceInEitherOrder() {
        for first in [NSEvent.ModifierFlags.option, .control] {
            var chord = KumoroChord()
            #expect(chord.update(first) == .none)
            #expect(chord.update(pair) == .arm)
            #expect(chord.update(pair) == .none)
            #expect(chord.update(first) == .listen)
            #expect(chord.timeout() == .none)
            #expect(chord.update([]) == .none)
        }
    }

    @Test func holdOnlySelects() {
        var chord = KumoroChord()
        #expect(chord.update(pair) == .arm)
        #expect(chord.timeout() == .begin)
        #expect(chord.timeout() == .none)
        #expect(chord.update(.option) == .finish)
        #expect(chord.update(pair) == .none)
        #expect(chord.update([]) == .none)
        #expect(chord.update(pair) == .arm)
    }

    @Test func shortcutsAndEscapeCancel() {
        for holding in [true, false] {
            var chord = KumoroChord()
            #expect(chord.update(pair) == .arm)
            if holding { #expect(chord.timeout() == .begin) }
            #expect(chord.update(pair, keyDown: true) == .cancel)
            #expect(chord.timeout() == .none)
            #expect(chord.update(.control) == .none)
            #expect(chord.update([]) == .none)
            #expect(chord.update(pair) == .arm)
            #expect(chord.update(pair.union(.shift)) == .cancel)
            #expect(chord.update(pair) == .none)
            #expect(chord.update([]) == .none)
        }
    }

    @Test func displayLocalSelectionFlipsAndClips() {
        let size = CGSize(width: 1920, height: 1080)
        let rect = CGRect(x: -10, y: 900, width: 220, height: 200)
        #expect(CircleSelectController.crop(rect, size: size) == CGRect(x: 0, y: 0, width: 210, height: 180))
        #expect(CircleSelectController.crop(CGRect(x: 20, y: 20, width: 60, height: 100), size: size).minY == 960)
    }

    @Test func webLinkUsesOnlyQueryAndNeverOpensSuppliedURLs() {
        let url = KumoroLookup.webURL("Bird & nest\nextra text")
        #expect(url?.host == "www.google.com")
        #expect(URLComponents(string: url?.absoluteString ?? "")?.queryItems?.first?.value == "Bird & nest")
        #expect(KumoroLookup.webURL("sk-liveABCDEFGHIJKLMNOPQRSTUVWXYZ") == nil)
        #expect(KumoroLookup.webURL("") == nil)
    }
}

extension KumoroSessionTests {
    @MainActor @Test func circleVoiceUsesFinalQuestionWithoutExecutingIt() async {
        let planner = FakePlanner([])
        let session = await makeSession(planner, actor: RecordingActor())
        var questions: [String] = []
        session.circleQuestion = { questions.append($0) }
        session.heardPartial("what does")
        #expect(questions.isEmpty)
        session.heardFinal("what does this mean")
        session.heardFinal("stop")
        #expect(questions == ["what does this mean"])
        #expect(planner.turns.isEmpty)
        await session.end(reason: nil)
        #expect(session.circleQuestion == nil)
    }
}
