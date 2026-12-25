import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct EyeMoodTests {
    typealias I = EyeMood.Inputs

    @Test func quietStates() {
        #expect(EyeMood.pick(I()) == .idle)
        #expect(EyeMood.pick(I(hovering: true)) == .attentive)
        #expect(EyeMood.pick(I(secondsIdle: 11 * 60)) == .drowsy)
        #expect(EyeMood.pick(I(secondsIdle: 20 * 60)) == .asleep)
        #expect(EyeMood.pick(I(secondsIdle: 20 * 60, hovering: true)) == .attentive)   // hovering wakes it
    }

    @Test func voiceStates() {
        #expect(EyeMood.pick(I(voice: .listening)) == .listening)
        #expect(EyeMood.pick(I(voice: .speaking)) == .speaking)
        #expect(EyeMood.pick(I(voice: .thinking)) == .thinking)
        #expect(EyeMood.pick(I(voice: .transcribing)) == .thinking)
        #expect(EyeMood.pick(I(generating: true)) == .thinking)
        #expect(EyeMood.pick(I(voice: .error)) == .error)
    }

    @Test func mostUrgentWins() {
        // A wince interrupts anything, even working on screen.
        #expect(EyeMood.pick(I(voice: .listening, working: true, secondsSinceError: 0.2)) == .error)
        #expect(EyeMood.pick(I(voice: .listening, working: true, secondsSinceError: 5)) == .working)   // red stays the busy rule
        #expect(EyeMood.pick(I(voice: .listening, needsYou: true)) == .listening)
        #expect(EyeMood.pick(I(needsYou: true, hovering: true)) == .needsYou)
        #expect(EyeMood.pick(I(needsYou: true, secondsIdle: 30 * 60)) == .needsYou)   // never asleep while someone waits
    }

    @Test func moodsLookDifferent() {
        #expect(EyeMood.listening.pupil > EyeMood.idle.pupil)
        #expect(EyeMood.working.pupil < EyeMood.idle.pupil)
        #expect(EyeMood.asleep.openness == 0)
        #expect(EyeMood.speaking.openness < EyeMood.idle.openness)
        #expect(!EyeMood.thinking.followsPointer && !EyeMood.needsYou.followsPointer)
    }
}

@Suite struct EyeMathTests {
    @Test func pupilStaysInsideTheIris() {
        let eye = CGPoint(x: 100, y: 100)
        for target in [CGPoint(x: 5000, y: 100), CGPoint(x: -3000, y: -3000), CGPoint(x: 100, y: 99_999)] {
            let v = EyeMath.pupilOffset(eye: eye, target: target, maxOffset: 3)
            #expect((v.dx * v.dx + v.dy * v.dy).squareRoot() <= 3.0001)
        }
    }

    @Test func pupilLooksTowardTheTarget() {
        let v = EyeMath.pupilOffset(eye: .zero, target: CGPoint(x: 400, y: -400), maxOffset: 4)
        #expect(v.dx > 0 && v.dy < 0)
        let near = EyeMath.pupilOffset(eye: .zero, target: CGPoint(x: 20, y: 0), maxOffset: 4)
        let far = EyeMath.pupilOffset(eye: .zero, target: CGPoint(x: 2000, y: 0), maxOffset: 4)
        #expect(near.dx < far.dx)                                              // far targets push it further out
        #expect(EyeMath.pupilOffset(eye: .zero, target: .zero, maxOffset: 4) == .zero)
    }

    @Test func clampKeepsShortVectors() {
        #expect(EyeMath.clamp(CGVector(dx: 1, dy: 1), to: 5) == CGVector(dx: 1, dy: 1))
        let c = EyeMath.clamp(CGVector(dx: 30, dy: 40), to: 5)
        #expect(abs(c.dx - 3) < 0.0001 && abs(c.dy - 4) < 0.0001)
    }

    @Test func blinkShutsThenOpens() {
        #expect(EyeMath.blinkClosure(-0.1) == 0)
        #expect(EyeMath.blinkClosure(0.064) > 0.99)          // fully shut at 40 %
        #expect(EyeMath.blinkClosure(0.03) > 0 && EyeMath.blinkClosure(0.12) > 0)
        #expect(EyeMath.blinkClosure(0.2) == 0)
    }

    @Test func blinksEveryThreeToSevenSeconds() {
        #expect(EyeMath.blinkGap(0) == 3 && EyeMath.blinkGap(1) == 7)
        #expect(EyeMath.blinkGap(-5) == 3 && EyeMath.blinkGap(9) == 7)
    }
}

@MainActor @Suite struct KumoroPhrasesTests {
    @Test func neverRepeatsBackToBack() {
        var previous = ""
        for i in 0..<40 {
            let l = KumoroPhrases.line(.done, pick: { i % $0 })
            #expect(l != previous)
            previous = l
        }
    }

    @Test func allKindsHaveSeveralLines() {
        for k in KumoroPhrases.Kind.allCases { #expect(KumoroPhrases.lines(k).count >= 3) }
    }

    @Test func menuBarEyeIsATemplateUnlessRed() {
        #expect(EyeDrawing.menuBarImage().isTemplate)
        #expect(!EyeDrawing.menuBarImage(tint: .systemRed).isTemplate)
    }
}
