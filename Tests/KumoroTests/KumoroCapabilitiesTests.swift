import Foundation
import Testing
@testable import Kumoro

@MainActor @Suite(.serialized) struct KumoroCapabilitiesTests {
    private func caps(_ provider: KumoroCapabilities.Provider, cap: Bool = false, ax: Bool = true, screen: Bool = true,
                      mic: Bool = true, watch: Bool = false) -> KumoroCapabilities {
        .init(provider: provider, callCapReached: cap, accessibility: ax, screenRecording: screen, microphone: mic, watchOnly: watch)
    }

    @Test func recognizesCapabilityQuestionsOnly() {
        for q in ["What can you do?", "what can Kumoro do", "What works offline?", "help", "What can you do offline?"] {
            #expect(KumoroCapabilities.isRequest(q), "\(q)")
        }
        for q in ["Help me write an email to Dana", "What can you do about this error in Xcode", "Open Finder", "do it"] {
            #expect(!KumoroCapabilities.isRequest(q), "\(q)")
        }
    }

    @Test func saysOnlyWhatWorksNowAndStaysShort() {
        let all = caps(.cloud("Claude Code")).answer
        #expect(all.contains("click and type") && all.contains("explain what’s on screen") && all.contains("leaves this Mac") && !all.contains("allow"))
        let bare = caps(.missing("choose a local model in Settings."), ax: false, screen: false, mic: false).answer
        #expect(bare.contains("open apps, do sums and set timers") && bare.contains("choose a local model"))
        #expect(bare.contains("allow Accessibility, Screen Recording, Microphone") && !bare.contains("click") && !bare.contains("on screen"))
        let blind = caps(.onMac("qwen"), ax: false, screen: false).answer
        #expect(!blind.contains("click") && !blind.contains("on screen") && blind.contains("stays on this Mac"))
        let capped = caps(.cloud("Claude Code"), cap: true).answer
        #expect(capped.contains("paused") && capped.contains("set timers") && !capped.contains("click"))
        let watch = caps(.cloud("Claude Code"), watch: true).answer
        #expect(watch.contains("switched off") && !watch.contains("click") && !watch.contains("open apps"))
        for a in [all, bare, blind, capped, watch] { #expect(a.count < 230, "\(a)") }
    }

    @Test func sessionAnswersLocallyWithoutAModelCallOrAction() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e3"}],"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("What can you do?")
        await waitUntil(2) { s.reply != nil }
        #expect(s.reply?.hasPrefix("I can ") == true)
        #expect(p.turns.isEmpty && p.goals.isEmpty, "no provider call")
        #expect(a.ran.isEmpty)
        // A second invocation behaves the same and an ordinary request still reaches the planner.
        s.submit("what can kumoro do")
        #expect(p.turns.isEmpty)
        s.submit("Point at the blue tab")
        await waitUntil { !p.turns.isEmpty }
        #expect(p.goals == ["Point at the blue tab"])
        await s.end(reason: nil)
    }
}
