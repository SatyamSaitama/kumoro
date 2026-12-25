import Foundation
import Testing
@testable import Kumoro

/// The interface sounds checked by number: nothing here plays.
@Suite struct SoundSynthTests {
    private func db(_ x: Float) -> Float { 20 * log10(max(x, 1e-6)) }

    /// How much of `note` is in `x` (Goertzel).
    private func amount(of note: SoundSynth.Note, in x: ArraySlice<Float>) -> Double {
        let k = 2 * cos(2 * .pi * note.rawValue / SoundSynth.rate)
        var a = 0.0, b = 0.0
        for v in x { (a, b) = (Double(v) + k * a - b, a) }
        return a * a + b * b - k * a * b
    }

    private func strongest(_ x: ArraySlice<Float>) -> SoundSynth.Note? {
        SoundSynth.Note.allCases.max { amount(of: $0, in: x) < amount(of: $1, in: x) }
    }

    /// The note a sound opens on and the one it leaves you with.
    private func ends(_ sound: UISound) -> (first: SoundSynth.Note?, last: SoundSynth.Note?) {
        let x = sound.samples
        return (strongest(x.prefix(Int(0.07 * SoundSynth.rate))), strongest(x.suffix(x.count / 2)))
    }

    @MainActor @Test(arguments: UISound.allCases) func everySoundIsShortCleanAndClickFree(_ sound: UISound) {
        let x = sound.samples
        #expect(!x.isEmpty)
        #expect(Double(x.count) / SoundSynth.rate <= SoundSynth.longest)
        #expect(x.allSatisfy { $0.isFinite })
        #expect((x.map(abs).max() ?? 0) < 0.95)
        #expect(abs(x.first ?? 1) < 0.001 && abs(x.last ?? 1) < 0.001)
        // No jump anywhere that would be heard as a click.
        #expect((zip(x, x.dropFirst()).map { abs($0 - $1) }.max() ?? 1) < 0.2)
    }

    @MainActor @Test(arguments: UISound.allCases) func everySoundIsMadeAtTheSameLoudness(_ sound: UISound) {
        #expect(abs(db(SoundSynth.loudest(sound.samples)) - db(SoundSynth.loudness)) < 0.5)
    }

    @MainActor @Test func playedLevelsStayInOneBand() {
        for sound in UISound.allCases where sound != .blink {
            #expect((-30 ... -24).contains(db(sound.volume * SoundSynth.loudness)), "\(sound)")
        }
        #expect((-36 ... -30).contains(db(UISound.blink.volume * SoundSynth.loudness)))
        // Being asked something is the only cue allowed to stand out.
        #expect(UISound.allCases.allSatisfy { $0 == .needsYou || $0.volume < UISound.needsYou.volume })
        #expect(UISound.ready.volume < UISound.listenStart.volume)
    }

    /// No semitones or tritones between any two notes, so overlapping sounds never clash.
    @Test func everyPairOfNotesAgrees() {
        for a in SoundSynth.Note.allCases {
            for b in SoundSynth.Note.allCases where b.rawValue > a.rawValue {
                let steps = Int((12 * log2(b.rawValue / a.rawValue)).rounded()) % 12
                #expect(![1, 6, 11].contains(steps), "\(a) and \(b)")
            }
        }
    }

    @MainActor @Test func theMicOpensUpwardAndClosesDownward() {
        #expect(strongest(UISound.listenStart.samples.suffix(5_000)) == .a5)
        #expect(strongest(UISound.listenEnd.samples.suffix(5_000)) == .d5)
    }

    @MainActor @Test func aQuestionCannotBeMistakenForAFinish() {
        #expect(ends(.needsYou) == (.e5, .a5))   // rises and stays open
        #expect(ends(.done) == (.d5, .d5))       // one note, already home
        #expect(ends(.problem) == (.a4, .fs4))   // sinks
        #expect(ends(.ready) == (.a4, .d5))
        #expect(ends(.message) == (.b5, .d6))
    }

    @MainActor @Test func theFileIsAPlainMonoWAV() {
        let x = UISound.done.samples, wav = SoundSynth.wav(x)
        #expect(wav.count == 44 + x.count * 2)
        #expect(wav.prefix(4) == Data("RIFF".utf8) && wav[8..<12] == Data("WAVE".utf8))
        #expect(wav.suffix(2) == Data([0, 0]))
    }
}

/// When the end of a task is worth a sound, and which one.
@Suite struct KumoroFinishCueTests {
    private func task(seconds: Double = 8, ending: String = "done", verified: Bool = true,
                      outcome: String = "Done.", approvalMs: Int = 0) -> KumoroMetrics.Trace {
        var t = KumoroMetrics.Trace(started: 100, calls: 0)
        t.ended = 100 + seconds
        t.ending = ending
        t.verified = verified
        t.outcome = outcome
        t.approvalMs = approvalMs
        return t
    }

    private func cue(_ t: KumoroMetrics.Trace, failed: Bool = false, speaking: Bool = false) -> UISound? {
        KumoroFinishCue.sound(for: t, failed: failed, speaking: speaking)
    }

    @Test func aCheckedTaskAndAFailedOneSoundDifferent() {
        #expect(cue(task()) == .done)
        #expect(cue(task(ending: "failed", verified: false, outcome: "Stalled"), failed: true) == .problem)
        #expect(cue(task(ending: "failed"), failed: true) == .problem)   // an error outweighs an earlier check
    }

    @Test func instantAnswersAreSilent() {
        #expect(cue(task(seconds: 0.3)) == nil)
        #expect(cue(task(seconds: 0.3, ending: "failed", verified: false), failed: true) == nil)
        // Nine seconds, but nearly all of it was the approval card waiting for you.
        #expect(cue(task(seconds: 9, approvalMs: 8_500)) == nil)
    }

    @Test func nothingPlaysOverSpeech() {
        #expect(cue(task(), speaking: true) == nil)
        #expect(cue(task(verified: false), failed: true, speaking: true) == nil)
    }

    @Test func questionsRefusalsAndUncheckedWorkAreSilent() {
        #expect(cue(task(ending: "asked", verified: false, outcome: "Asked")) == nil)
        #expect(cue(task(ending: "ignored", verified: false, outcome: "Not for me")) == nil)
        #expect(cue(task(ending: "failed", outcome: "Declined")) == nil)
        #expect(cue(task(verified: false)) == nil)
    }

    @Test func aTaskStillRunningIsSilent() {
        var t = task()
        t.ended = nil
        #expect(cue(t) == nil)
    }
}
