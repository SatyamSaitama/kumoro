import Testing
@testable import Kumoro

@Suite struct KumoroEdgeGlowTests {
    @Test func edgeLightFollowsState() {
        #expect(KumoroEdgeGlow.style(phase: .working, level: 0, mainDisplay: false) == .frame(KumoroEdgeGlow.working))
        // Waiting on the user is amber like the orb, not the same blue as working.
        #expect(KumoroEdgeGlow.style(phase: .awaitingApproval, level: 0, mainDisplay: true) == .frame(KumoroEdgeGlow.needsYou))
        #expect(KumoroEdgeGlow.working != KumoroEdgeGlow.needsYou)
        for p in [KumoroPhase.ready, .thinking, .pointing, .paused] {
            #expect(KumoroEdgeGlow.style(phase: p, level: 1, mainDisplay: true) == nil, "\(p)")
        }
    }

    @Test func listeningGlowTracksTheVoiceOnTheMainDisplayOnly() {
        guard case .listening(let quiet, let qa)? = KumoroEdgeGlow.style(phase: .listening, level: 0, mainDisplay: true),
              case .listening(let loud, let la)? = KumoroEdgeGlow.style(phase: .listening, level: 1, mainDisplay: true),
              case .listening(let clipped, _)? = KumoroEdgeGlow.style(phase: .listening, level: 7, mainDisplay: true) else {
            Issue.record("listening glow"); return
        }
        #expect(quiet > 0 && loud > quiet && la > qa)
        #expect(clipped == loud)
        #expect(KumoroEdgeGlow.style(phase: .listening, level: 1, mainDisplay: false) == nil)
    }
}
