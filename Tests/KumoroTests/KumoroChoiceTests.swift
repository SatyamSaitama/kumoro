import ApplicationServices
import Foundation
import Testing
@testable import Kumoro

/// A pretend dropdown: shows `before` until `after` seconds have passed since it was made.
@MainActor private final class Dropdown {
    var shown: String
    var open = true
    var closes = 0
    init(_ shown: String) { self.shown = shown }
    func choice(_ option: String, hidden: Bool = false) -> KumoroChoice {
        KumoroChoice(option: option, before: shown, hidden: hidden,
                      value: { MainActor.assumeIsolated { self.shown } },
                      isOpen: { MainActor.assumeIsolated { self.open } },
                      close: { MainActor.assumeIsolated { self.closes += 1; self.open = false } })
    }
    func apply(_ option: String, after ms: Int) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(ms))
            shown = option
            open = false
        }
    }
}

@Suite struct KumoroChoiceTests {
    /// Chrome took about 0.36 s to apply a menu row; clicking on before that lost it and submitted the old plan.
    @MainActor @Test func waitsUntilTheDropdownShowsTheChoice() async {
        let d = Dropdown("Basic")
        let c = d.choice("Pro")
        d.apply("Pro", after: 200)
        let started = ProcessInfo.processInfo.systemUptime
        #expect(await c.settle())
        #expect(ProcessInfo.processInfo.systemUptime - started >= 0.19)
        #expect(d.shown == "Pro")
        #expect(c.proof == " · confirmed: the dropdown shows “Pro”")
    }

    @MainActor @Test func aLostChoiceIsAFailureNeverAConfirmation() async {
        let d = Dropdown("Basic")
        d.open = false   // the menu closing is what used to pass for success
        let c = d.choice("Pro")
        #expect(await c.settle(limit: 0.15) == false)
        #expect(c.failure.contains("“Basic”") && c.failure.contains("“Pro” was pressed") && c.failure.contains("not confirmed"))
    }

    @MainActor @Test func aHiddenOptionIsNeverPressedTwiceAndItsMenuIsClosed() async {
        let d = Dropdown("Pro")
        #expect(d.choice("Pro", hidden: true).alreadyChosen)    // pressing it would clear the dropdown
        #expect(!d.choice("Pro").alreadyChosen)                 // a visible row is safe to press
        let other = d.choice("Team", hidden: true)
        #expect(!other.alreadyChosen)
        d.shown = "Team"
        #expect(await other.settle())
        #expect(d.closes == 1 && !d.open)
    }

    @MainActor @Test func choosingTheSameRowWaitsForTheMenuToClose() async {
        let d = Dropdown("Pro")
        let c = d.choice("Pro")
        d.apply("Pro", after: 120)
        let started = ProcessInfo.processInfo.systemUptime
        #expect(await c.settle())
        #expect(ProcessInfo.processInfo.systemUptime - started >= 0.11)
        #expect(d.closes == 0)
    }

    @Test func picksTheOptionThatIsMeantOrNone() {
        let plans = ["Basic", "Pro", "Pro Plus", "Team (10 seats)"]
        #expect(KumoroChoice.pick("pro", from: plans) == 1)              // the exact one, not the first that starts like it
        #expect(KumoroChoice.pick("Team", from: plans) == 3)
        #expect(KumoroChoice.pick("10 seats", from: plans) == 3)
        #expect(KumoroChoice.pick("P", from: plans) == nil)
        #expect(KumoroChoice.pick("Enterprise", from: plans) == nil)
        #expect(KumoroChoice.pick("Pro P", from: plans) == 2)
        #expect(KumoroChoice.pick("York", from: ["New York", "Yorkshire", "York"]) == 2)
        #expect(KumoroChoice.pick("yor", from: ["New York", "Yorkshire", "York"]) == nil)   // two start with it
    }

    @Test func namesMatchDespiteSpacingAndCuts() {
        #expect(KumoroChoice.shows("Pro", " pro "))
        #expect(KumoroChoice.shows("New  York", "New\nYork"))
        #expect(!KumoroChoice.shows("Pro", "Pro Plus"))
        #expect(!KumoroChoice.shows("Pro", nil))
        #expect(!KumoroChoice.shows("", ""))
        let long = String(repeating: "a", count: 70)
        #expect(KumoroChoice.shows(String(long.prefix(60)), long))
    }
}

@Suite struct KumoroDropdownListingTests {
    private func item(_ n: Int, _ label: String, selected: Bool = false) -> ScreenControl {
        let h = AXHandle(element: AXUIElementCreateApplication(pid_t(910_000 + n)), pid: 1, role: "AXMenuItem", frame: .zero, web: true,
                         state: AXControlState(selected: selected), listedLabel: label)
        return ScreenControl(role: "menu item", label: label, rect: .zero, handle: h)
    }

    @Test func anOpenMenuListsEachOptionOnce() {
        let rows = [item(1, "Basic", selected: true), item(2, "Pro"), item(3, "Team")]
        let hidden = [item(4, "Basic", selected: true), item(5, "Pro"), item(6, "Team")]
        #expect(ScreenControls.listable(hidden, beside: rows).isEmpty)
    }

    @Test func optionsPastTheEndOfALongMenuStayReachable() {
        let rows = [item(1, "Albania"), item(2, "Algeria")]
        let hidden = [item(3, "Albania"), item(4, "Algeria"), item(5, "Zambia")]
        #expect(ScreenControls.listable(hidden, beside: rows).map(\.label) == ["Zambia"])
    }

    @Test func aClosedDropdownDoesNotOfferItsCurrentOption() {
        #expect(ScreenControls.listable([item(1, "Basic", selected: true)], beside: []).isEmpty)
        // A browser that draws no rows of its own: its options are the only way to choose.
        #expect(ScreenControls.listable([item(1, "Basic", selected: true), item(2, "Pro")], beside: []).map(\.label) == ["Pro"])
    }
}

@Suite(.serialized) struct KumoroClaudeModelTests {
    @MainActor @Test func theExactVersionPickedIsTheOneThatRuns() {
        let s = KumoroSession(engine: .claude)
        s.claudeChoice = "claude-sonnet-5-6"
        #expect((s.buildPlanner(.control) as? ClaudeHeadlessPlanner)?.model == "claude-sonnet-5-6")
        #expect((s.buildPlanner(.review) as? ClaudeHeadlessPlanner)?.model == "claude-sonnet-5-6")
        #expect(s.speed == .standard && s.modelLabel == "Claude Code · Sonnet 5.6")
        s.claudeChoice = "claude-haiku-5-5"   // drawings still use Sonnet at the fastest setting
        #expect((s.buildPlanner(.drawing) as? ClaudeHeadlessPlanner)?.model == "sonnet")
        #expect((s.buildPlanner(.control) as? ClaudeHeadlessPlanner)?.model == "claude-haiku-5-5")
    }

    @MainActor @Test func pickingAFamilyOrASpeedDropsTheExactVersion() {
        let s = KumoroSession(engine: .claude)
        s.claudeChoice = "claude-opus-5-6"
        s.claudeChoice = "haiku"
        #expect(s.claudeModel.isEmpty && s.speed == .fastest && s.claudeChoice == "haiku")
        s.claudeChoice = "claude-opus-5-6"
        s.speed = .standard
        #expect(s.claudeChoice == "sonnet")
        s.claudeChoice = "not-a-model"
        #expect(s.claudeChoice == "sonnet")
    }

    @Test func namesShowTheVersion() {
        #expect(KumoroClaudeModels.name("claude-opus-5-6") == "Opus 5.6")
        #expect(KumoroClaudeModels.title(.standard, versions: ["sonnet": "claude-sonnet-5-5"]) == "Sonnet · balanced (now Sonnet 5.5)")
        #expect(KumoroClaudeModels.title(.deep, versions: [:]) == "Opus · deepest")
    }
}
