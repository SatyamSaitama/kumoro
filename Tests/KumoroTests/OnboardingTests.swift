import Foundation
import Testing
@testable import Kumoro

private func freshDefaults() -> UserDefaults {
    let name = "kumoro.tests.\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

@Suite struct TipTests {
    typealias C = Tip.Context
    let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!

    @Test func pdfTipWhenAPDFIsInFront() {
        #expect(Tip.pick(C(frontIsPDF: true, now: noon, hour: 12))?.id == "pdf")
        #expect(Tip.pick(C(now: noon, hour: 12)) == nil)   // nothing relevant: no tip
    }

    @Test func meetingTipOnlyShortlyBefore() {
        #expect(Tip.pick(C(meetingInMinutes: 5, now: noon, hour: 12))?.feature == .meetingNotes)
        #expect(Tip.pick(C(meetingInMinutes: 45, now: noon, hour: 12)) == nil)
        #expect(Tip.pick(C(meetingInMinutes: -2, now: noon, hour: 12)) == nil)
    }

    @Test func neverForSomethingYouUse() {
        #expect(Tip.pick(C(frontIsPDF: true, discovered: [.document], now: noon, hour: 12)) == nil)
        #expect(Tip.pick(C(frontIsPDF: true, meetingInMinutes: 3, discovered: [.document], now: noon, hour: 12))?.id == "meeting")
    }

    @Test func atMostOneADayAndNeverTwice() {
        #expect(Tip.pick(C(frontIsPDF: true, lastTipAt: noon.addingTimeInterval(-3600), now: noon, hour: 12)) == nil)
        #expect(Tip.pick(C(frontIsPDF: true, lastTipAt: noon.addingTimeInterval(-86_400), now: noon, hour: 12)) != nil)
        #expect(Tip.pick(C(frontIsPDF: true, shown: ["pdf"], now: noon, hour: 12)) == nil)
    }

    @Test func quietLateAndEarly() {
        #expect(Tip.pick(C(frontIsPDF: true, now: noon, hour: 22)) == nil)
        #expect(Tip.pick(C(frontIsPDF: true, now: noon, hour: 6)) == nil)
    }

    @Test func tipsUseYourTalkKeys() {
        #expect(Tip.pick(C(frontIsPDF: true, now: noon, hour: 12, talkChord: "Right ⌥"))?.text.contains("Right ⌥") == true)
    }
}

@MainActor @Suite struct OnboardingTests {
    @Test func stepsRunInOrderAndEnd() {
        var s = OnboardingStep.hello
        var seen = [s]
        while let n = s.next { seen.append(n); s = n }
        #expect(seen == OnboardingStep.allCases)
        #expect(OnboardingStep.done.next == nil)
    }

    @Test func showsOnFirstLaunchAndResumes() {
        let d = freshDefaults()
        #expect(OnboardingStep.shouldShowAtLaunch(firstLaunch: true, defaults: d))
        #expect(!OnboardingStep.shouldShowAtLaunch(firstLaunch: false, defaults: d))   // existing users aren't toured
        d.set("screen", forKey: "onboarding.step")
        #expect(OnboardingStep.shouldShowAtLaunch(firstLaunch: false, defaults: d))    // quit mid-tour: resume
        d.set(2, forKey: "onboarding.closed")
        #expect(!OnboardingStep.shouldShowAtLaunch(firstLaunch: false, defaults: d))   // closed twice: stop asking
        d.set(0, forKey: "onboarding.closed")
        d.set(true, forKey: "onboarding.done")
        #expect(!OnboardingStep.shouldShowAtLaunch(firstLaunch: true, defaults: d))
    }

    @Test func tryItTasksMapToRealEvents() {
        #expect(Feature.byEvent["talk.answer"] == .talk)
        #expect(Feature.byEvent["context.selection"] == .selection)
        #expect(Feature.byEvent["alarm.set"] == .reminder)
        #expect(Feature.tryIt.allSatisfy { f in Feature.byEvent.values.contains(f) })
    }

    @Test func capabilityQuestions() {
        #expect(AppState.isCapabilityQuestion("What can you do?"))
        #expect(AppState.isCapabilityQuestion("hey, what can you do"))
        #expect(AppState.isCapabilityQuestion("what can you help with"))
        #expect(!AppState.isCapabilityQuestion("what can you do about this error on my screen"))
        #expect(!AppState.isCapabilityQuestion("open safari"))
    }
}
