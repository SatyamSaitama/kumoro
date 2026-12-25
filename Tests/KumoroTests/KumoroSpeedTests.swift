import ApplicationServices
import Foundation
import Testing
@testable import Kumoro

/// Controls with stable identities. Application elements are only used as distinct tokens; nothing is read or pressed.
private func control(_ n: Int, _ role: String, _ label: String, _ state: AXControlState) -> KumoroLook.Element {
    let name = ["AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXTextField": "text field", "AXButton": "button"][role] ?? "dialog"
    let handle = AXHandle(element: AXUIElementCreateApplication(pid_t(900_000 + n)), pid: 1, role: role, frame: .zero, web: true, state: state)
    return .init(id: "e\(n)", text: "[\(name)] \(label)", rect: CGRect(x: 0.1, y: 0.05 * Double(n), width: 0.1, height: 0.04), role: name, handle: handle)
}

private func words(_ s: String) -> KumoroLook.Element {
    .init(id: "t", text: s, rect: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.04), role: "")
}

private func page(_ elements: [KumoroLook.Element], window: String = "Settings") -> KumoroLook {
    KumoroLook(viewport: .init(frame: CGRect(x: 0, y: 0, width: 1000, height: 600), pictureSize: CGSize(width: 1000, height: 600)),
                elements: elements, jpeg: nil, app: "Safari", window: window, url: nil)
}

private func toggles(dark: Bool, mail: Bool, push: Bool = true, extra: [KumoroLook.Element] = []) -> KumoroLook {
    page([control(1, "AXCheckBox", "Dark mode", .init(checked: dark)), control(2, "AXCheckBox", "Email notifications", .init(checked: mail)),
          control(3, "AXCheckBox", "Push notifications", .init(checked: push))] + extra)
}

private func click(_ id: String) -> KumoroStep { .click(.element(id), button: "left", count: 1) }

@Suite struct KumoroHostProofTests {
    let settings = "turn off email notifications and turn on dark mode. Leave everything else as it is."

    @Test func bothSwitchesReadBack() throws {
        let p = try #require(KumoroHostProof(goal: settings, steps: [click("e1"), click("e2")], before: toggles(dark: false, mail: true)))
        #expect(p.satisfied(by: toggles(dark: true, mail: false)))
        #expect(!p.satisfied(by: toggles(dark: true, mail: true)))                   // one didn't take
        #expect(!p.satisfied(by: toggles(dark: true, mail: false, push: false)))     // something else flipped
    }

    @Test func anythingNewGoesBackToTheModel() throws {
        let p = try #require(KumoroHostProof(goal: settings, steps: [click("e1"), click("e2")], before: toggles(dark: false, mail: true)))
        #expect(!p.satisfied(by: toggles(dark: true, mail: false, extra: [words("Couldn’t save your settings")])))
        #expect(!p.satisfied(by: toggles(dark: true, mail: false, extra: [control(9, "AXButton", "Save", .init())])))
        var moved = toggles(dark: true, mail: false)
        moved.window = "Another page"
        #expect(!p.satisfied(by: moved))
        moved = toggles(dark: true, mail: false)
        moved.app = "Mail"
        #expect(!p.satisfied(by: moved))
        // The page rebuilt the switch: it isn't the control that was clicked.
        var rebuilt = toggles(dark: true, mail: false)
        rebuilt.elements[0] = control(7, "AXCheckBox", "Dark mode", .init(checked: true))
        #expect(!p.satisfied(by: rebuilt))
    }

    @Test func aForgottenPartOfTheRequestIsNeverSkipped() {
        // Only one of the two switches the request names was clicked.
        #expect(KumoroHostProof(goal: settings, steps: [click("e1")], before: toggles(dark: false, mail: true)) == nil)
        #expect(KumoroHostProof(goal: "turn on dark mode and save", steps: [click("e1")], before: toggles(dark: false, mail: true)) == nil)
        #expect(KumoroHostProof(goal: "turn on dark mode and tell me the version", steps: [click("e1")], before: toggles(dark: false, mail: true)) == nil)
        #expect(KumoroHostProof(goal: "is dark mode on?", steps: [click("e1")], before: toggles(dark: false, mail: true)) == nil)
    }

    @Test func theWrongDirectionIsNeverCalledDone() {
        // It was already on; this click turned it off.
        #expect(KumoroHostProof(goal: "turn on dark mode", steps: [click("e1")], before: toggles(dark: true, mail: true)) == nil)
        #expect(KumoroHostProof(goal: "turn off dark mode", steps: [click("e1")], before: toggles(dark: false, mail: true)) == nil)
        #expect(KumoroHostProof(goal: "turn on dark mode", steps: [click("e1"), click("e1")], before: toggles(dark: false, mail: true)) == nil)
    }

    /// Each of these once finished as "done" with work left or the wrong switch flipped.
    @Test func wordsLeftOverMeanWorkMayBeLeftOver() {
        let one = [click("e1")], start = toggles(dark: false, mail: false)
        for goal in ["turn on dark mode and don't forget to save", "turn on dark mode and make sure it's saved", "turn on dark mode and hit enter",
                     "turn on dark mode and restart the app", "turn on dark mode and set the volume to 30", "turn on all switches, dark mode too",
                     "turn on dark mode, then submit", "make dark mode nice"] {
            #expect(KumoroHostProof(goal: goal, steps: one, before: start) == nil, "\(goal)")
        }
        #expect(KumoroHostProof(goal: "please turn on dark mode without saving", steps: one, before: start) != nil)
    }

    @Test func eachSwitchGoesByItsOwnWords() {
        // "on" and "off" both appear, but Dark mode was already on: this click turned it off.
        #expect(KumoroHostProof(goal: settings, steps: [click("e1"), click("e2")], before: toggles(dark: true, mail: true)) == nil)
        // "on this page" is not a direction.
        #expect(KumoroHostProof(goal: "disable dark mode on this page", steps: [click("e1")], before: toggles(dark: false, mail: true)) == nil)
        #expect(KumoroHostProof(goal: "disable dark mode on this page", steps: [click("e1")], before: toggles(dark: true, mail: true)) != nil)
        #expect(KumoroHostProof(goal: "select dark mode", steps: [click("e1")], before: toggles(dark: true, mail: true)) == nil)
        #expect(KumoroHostProof(goal: "clear dark mode", steps: [click("e1")], before: toggles(dark: false, mail: true)) == nil)
    }

    @Test func swappedFieldsAreNeverDone() {
        let form = page([control(1, "AXTextField", "First name", .init(value: "")), control(2, "AXTextField", "Last name", .init(value: ""))])
        func type(_ id: String, _ text: String) -> KumoroStep { .type(.element(id), text: text, replace: true) }
        let goal = "set First name to Sam and Last name to Lee"
        #expect(KumoroHostProof(goal: goal, steps: [type("e1", "Sam"), type("e2", "Lee")], before: form) != nil)
        #expect(KumoroHostProof(goal: goal, steps: [type("e1", "Lee"), type("e2", "Sam")], before: form) == nil)
        #expect(KumoroHostProof(goal: goal, steps: [type("e1", "Sam")], before: form) == nil)
        #expect(KumoroHostProof(goal: "put Sam in the form", steps: [type("e1", "Sam")], before: form) == nil)   // which field?
    }

    @Test func aFieldNeedsTheUsersOwnWords() throws {
        func form(_ ship: String, _ bill: String = "Old", extra: [KumoroLook.Element] = []) -> KumoroLook {
            page([control(1, "AXTextField", "Shipping City", .init(value: ship)), control(2, "AXTextField", "Billing City", .init(value: bill)),
                  control(3, "AXButton", "Submit", .init())] + extra)
        }
        let goal = "set the Shipping City to Lyon 42 without submitting."
        let type = KumoroStep.type(.element("e1"), text: "Lyon 42", replace: true)
        let p = try #require(KumoroHostProof(goal: goal, steps: [type], before: form("")))
        #expect(p.satisfied(by: form("Lyon 42")))
        #expect(p.satisfied(by: form("Lyon 42", extra: [words("Lyon 42")])))          // the words just typed
        #expect(!p.satisfied(by: form("Lyon 4")))
        #expect(!p.satisfied(by: form("Lyon 42", "Lyon 42")))                         // the neighbour changed too
        #expect(!p.satisfied(by: form("Lyon 42", extra: [words("City is required")])))
        #expect(KumoroHostProof(goal: goal, steps: [.type(.element("e1"), text: "Mumbai", replace: true)], before: form("")) == nil)
        // Adding to existing text can't be predicted; neither can keys, scrolling or a button.
        #expect(KumoroHostProof(goal: goal, steps: [.type(.element("e1"), text: "Lyon 42", replace: false)], before: form("Old")) == nil)
        #expect(KumoroHostProof(goal: goal, steps: [type, .key("return")], before: form("")) == nil)
        #expect(KumoroHostProof(goal: goal, steps: [type, click("e3")], before: form("")) == nil)
    }

    @Test func choosingARadioButtonClearsItsNeighbour() throws {
        func cycle(_ weekly: Bool) -> KumoroLook {
            page([control(1, "AXRadioButton", "Daily", .init(checked: !weekly)), control(2, "AXRadioButton", "Weekly", .init(checked: weekly))])
        }
        let p = try #require(KumoroHostProof(goal: "choose Weekly", steps: [click("e2")], before: cycle(false)))
        #expect(p.satisfied(by: cycle(true)))
        #expect(!p.satisfied(by: cycle(false)))
    }
}

@Suite(.serialized) struct KumoroFinishFromProofSessionTests {
    private static func layout(_ on: Bool, extra: [KumoroLook.Element] = []) -> KumoroLook {
        page([control(1, "AXCheckBox", "Compact layout", .init(checked: on)), control(2, "AXCheckBox", "Sound", .init(checked: true))] + extra)
    }

    /// The screen changes only once the click has run.
    @MainActor private func run(after: KumoroLook, enabled: Bool = true) async -> (KumoroSession, FakePlanner, RecordingActor) {
        let before = Self.layout(false)
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e1"}],"reply":"Compact layout is on.","next":"done"}"#, #"{"next":"done","reply":"Checked."}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a, look: before)
        s.hostProof = enabled
        s.muscleMemory = false
        s.looker = { _, _ in a.ran.isEmpty ? before : after }
        s.submit("I would like the compact layout enabled on this page")
        await waitUntil { s.goal == nil && !a.ran.isEmpty }
        return (s, p, a)
    }

    @MainActor @Test func aReadBackSwitchSavesTheSecondCall() async {
        let (s, p, a) = await run(after: Self.layout(true))
        #expect(a.ran == [click("e1")])
        #expect(p.turns.count == 1)
        #expect(s.lastTrace?.verified == true && s.lastTrace?.ending == "done")
        #expect(s.lastTrace?.timing.map(\.reason) == ["first"])
        #expect(s.reply == "Compact layout is on.")
        await s.end(reason: nil)
    }

    @MainActor @Test func aSwitchThatDidNotMoveIsCheckedByTheModel() async {
        let (s, p, _) = await run(after: Self.layout(false))
        #expect(p.turns.count == 2)
        #expect(p.turns.last?.results.contains { $0.hasPrefix("CHECK:") } == true)
        #expect(s.lastTrace?.timing.map(\.reason) == ["first", "verify"])
        await s.end(reason: nil)
    }

    @MainActor @Test func anUnexpectedMessageIsCheckedByTheModel() async {
        let (s, p, _) = await run(after: Self.layout(true, extra: [words("Restart to apply")]))
        #expect(p.turns.count == 2)
        await s.end(reason: nil)
    }

    /// After a correction the original words don't cover everything that was asked, so the model always checks.
    @MainActor @Test func aCorrectionAlwaysGetsTheModelsCheck() async {
        let before = Self.layout(false), after = Self.layout(true)
        let act = #"{"steps":[{"op":"click","at":"e1"}],"reply":"Compact layout is on.","next":"done"}"#
        let p = FakePlanner([act, #"{"next":"done","reply":"Checked."}"#])
        p.delays = [0: 5]
        let a = RecordingActor()
        let s = await makeSession(p, actor: a, look: before)
        s.muscleMemory = false
        s.looker = { _, _ in a.ran.isEmpty ? before : after }
        s.submit("I would like the compact layout enabled on this page")
        await waitUntil { p.turns.count == 1 }
        s.submit("Actually, the compact layout enabled for everyone")
        await waitUntil { s.goal == nil && !a.ran.isEmpty }
        #expect(a.ran == [click("e1")])
        #expect(p.turns.count == 3)
        #expect(p.turns.last?.results.contains { $0.hasPrefix("CHECK:") } == true)
        await s.end(reason: nil)
    }

    @MainActor @Test func switchedOffKeepsTheOldCheck() async {
        let (s, p, _) = await run(after: Self.layout(true), enabled: false)
        #expect(p.turns.count == 2)
        await s.end(reason: nil)
    }
}

@Suite struct KumoroTimingMarkTests {
    @Test func callsSayWhyTheyHappened() {
        func why(first: Bool = false, steered: Bool = false, acted: Bool = true, _ r: [String] = []) -> KumoroCallReason {
            .classify(first: first, steered: steered, acted: acted, results: r)
        }
        #expect(why(first: true, ["CHECK: x"]) == .first)
        #expect(why(["Clicked · confirmed: x", "CHECK: your steps ran."]) == .verify)
        #expect(why(["Expected result was not confirmed.", "CHECK: your steps ran."]) == .recover)
        #expect(why(["FAILED: gone"]) == .recover)
        #expect(why(steered: true) == .steer)
        #expect(why(["Clicked"]) == .next)
        #expect(why(acted: false) == .look)
    }

    @Test func anEarlierActionIsNeverReplacedByALaterPointerMove() {
        var t = KumoroSpeechTiming(provider: "claude", device: "1", cold: false, recognitionMs: 1000, routingMs: 1002)
        t.dispatched(1500)
        t.dispatched(1900)
        t.moved(2400)
        #expect(t.dispatchMs == 1500 && t.firstMoveMs == 2400 && t.inputMs == 1500)
        var u = KumoroSpeechTiming(provider: "claude", device: "1", cold: false, recognitionMs: 1000, routingMs: 1002)
        u.dispatched(2000)
        u.moved(1700)
        #expect(u.inputMs == 1700 && u.dispatchMs == 2000)
    }

    @Test func olderRowsStillLoad() throws {
        let old = #"{"provider":"claude","device":"1","cold":false,"transcriber":"parakeet","route":"model","reason":"verified","recognitionMs":1135,"routingMs":1138,"approvalMs":0}"#
        let t = try JSONDecoder().decode(KumoroSpeechTiming.self, from: Data(old.utf8))
        #expect(t.recognitionMs == 1135 && t.calls == nil && t.endpointMs == nil && t.dispatchMs == nil)
    }
}

@Suite struct KumoroSettleTests {
    private func settled(_ now: Double, last: Double, actedAt: Double?, prepare: Bool = true) -> Bool {
        KumoroSession.settled(now: now, start: 10, last: last, actedAt: actedAt, prepare: prepare, fast: false, quiet: 0.18)
    }

    @Test func confirmedChangesDontRestartTheClock() {
        // The screen changed at 9.95, the wait began at 10: quiet since the change is what counts.
        #expect(settled(10.08, last: 9.95, actedAt: 9.8))
        #expect(!settled(10.02, last: 9.95, actedAt: 9.8))
        #expect(!settled(10.08, last: 9.95, actedAt: nil))      // unconfirmed: the full wait, as before
        #expect(!settled(10.08, last: 9.5, actedAt: 9.8))       // no change since the action: as before
        #expect(!settled(10.20, last: 10.15, actedAt: 9.8))     // still changing
        #expect(settled(10.19, last: 9.5, actedAt: nil))
    }

    @Test func onlyControlReadingsCountAsConfirmed() {
        #expect(KumoroSession.responseSeen(["Clicked “Dark mode” · confirmed: checked", "CHECK: your steps ran."]))
        #expect(!KumoroSession.responseSeen(["Clicked · confirmed: the screen changed there"]))
        #expect(!KumoroSession.responseSeen(["Clicked · confirmed: checked", "Typed · no change seen yet"]))
        #expect(!KumoroSession.responseSeen(["CHECK: your steps ran."]))
        #expect(!KumoroSession.responseSeen([]))
    }
}

@Suite struct KumoroSilenceTests {
    private final class Count: @unchecked Sendable {
        let lock = NSLock(); var decodes = 0; var finals = 0; var endpoints: [TimeInterval] = []
        func on(_ f: (Count) -> Void) { lock.withLock { f(self) } }
    }

    @Test func silenceIsNotTranscribedAgainAndAgain() {
        let c = Count()
        let sink = KumoroParakeetSink(pause: 1, allowQuick: false, decode: { pcm, reply in
            if pcm != nil { c.on { $0.decodes += 1 } }
            reply(pcm == nil ? "" : "what does this button do")
        }, endpoint: { at in c.on { $0.endpoints.append(at) } }, reply: { _, final, _ in if final { c.on { $0.finals += 1 } } })
        let voice = [Float](repeating: 0.1, count: 1600), quiet = [Float](repeating: 0, count: 1600)
        for i in 0..<10 { sink.accept(voice, now: 1 + Double(i) / 10) }
        let spoken = c.decodes
        for i in 0..<12 { sink.accept(quiet, now: 2 + Double(i) / 10) }
        #expect(c.finals == 1)
        #expect(c.decodes - spoken <= 2)                        // one covering preview at most, then the final pass
        #expect(c.endpoints.count == 1 && c.endpoints[0] >= 2.9 && c.endpoints[0] <= 3.0)
    }

    @Test func speakingAgainAfterAPauseIsStillPreviewed() {
        let c = Count()
        let sink = KumoroParakeetSink(pause: 1, allowQuick: false, decode: { pcm, reply in
            if pcm != nil { c.on { $0.decodes += 1 } }
            reply(pcm == nil ? "" : "move this")
        }, reply: { _, final, _ in if final { c.on { $0.finals += 1 } } })
        let voice = [Float](repeating: 0.1, count: 1600), quiet = [Float](repeating: 0, count: 1600)
        for i in 0..<5 { sink.accept(voice, now: 1 + Double(i) / 10) }
        for i in 0..<5 { sink.accept(quiet, now: 1.5 + Double(i) / 10) }
        let paused = c.decodes
        for i in 0..<5 { sink.accept(voice, now: 2 + Double(i) / 10) }
        #expect(c.decodes > paused && c.finals == 0)
    }
}

@Suite struct KumoroFirstPictureTests {
    private func buttons(_ labels: [String], enabled: Bool = true) -> [ScreenElement] {
        labels.enumerated().map { i, l in
            ScreenElement(id: i, text: "[button] " + l, rect: .zero,
                          handle: AXHandle(element: AXUIElementCreateApplication(pid_t(910_000 + i)), pid: 1, role: "AXButton", frame: .zero, web: true,
                                           state: .init(enabled: enabled)))
        }
    }

    @MainActor @Test func identicalButtonsTheRequestMeansGetAPicture() {
        let goal = "add the smallest green lamp to the cart."
        #expect(KumoroCapture.ambiguous(goal, buttons(["Add to cart", "Add to cart", "Add to cart", "Help"])))
        #expect(!KumoroCapture.ambiguous(goal, buttons(["Add to cart", "Checkout", "Help"])))
        #expect(!KumoroCapture.ambiguous(goal, buttons(["Close", "Close", "Close"])))                       // not what was asked for
        #expect(!KumoroCapture.ambiguous(goal, buttons(["Add to cart", "Add to cart", "Add to cart"], enabled: false)))
        #expect(!KumoroCapture.ambiguous(nil, buttons(["Add to cart", "Add to cart", "Add to cart"])))
    }
}

private final class Played: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [UISound] = []
    func add(_ s: UISound) { lock.withLock { list.append(s) } }
    var all: [UISound] { lock.withLock { list } }
}

@Suite struct KumoroCalculatorRepeatTests {
    /// Asking the same sum again used to give up on the instant route and spend four Claude calls.
    @Test func theSameSumAgainNeedsNothingPressed() throws {
        let sum = try #require(KumoroCalculatorCommand.parse("In Calculator, calculate 7492 times 61."))
        #expect(sum.start(display: ["7,492×61", "4,57,012"]) == .alreadyShown)
        #expect(sum.start(display: ["0"]) == .press)
        #expect(sum.start(display: ["7,492×6", "44,952"]) == .press)
        #expect(sum.start(display: []) == .unreadable)
        // With the history list open the match may be an old answer, not the one on the display.
        #expect(sum.start(display: ["7,492×61", "4,57,012", "12+5", "17"]) == .unreadable)
    }
}

@Suite struct SoundOutputTests {
    /// Waking a Bluetooth headset blocked the caller for 0.73 s in a live run, freezing the whole app.
    @MainActor @Test func aSlowSpeakerNeverHoldsUpTheApp() {
        let played = Played()
        let out = SoundOutput { sound in
            Thread.sleep(forTimeInterval: 0.3)
            played.add(sound)
        }
        let started = ProcessInfo.processInfo.systemUptime
        out.play(.needsYou)
        #expect(ProcessInfo.processInfo.systemUptime - started < 0.1)
        out.drain()
        #expect(played.all == [.needsYou])
    }

    @MainActor @Test func aSoundThatMissedItsMomentIsDropped() {
        let played = Played()
        let out = SoundOutput { sound in
            played.add(sound)
            Thread.sleep(forTimeInterval: SoundOutput.stale + 0.1)
        }
        out.play(.needsYou)
        out.play(.land)
        out.drain()
        #expect(played.all == [.needsYou])
    }
}

@Suite struct KumoroNoiseTests {
    @Test func theSameWordsReadDifferentlyAreNotAChange() {
        #expect(KumoroNoise.same("Speedv", "• Speedv"))
        #expect(KumoroNoise.same("• YouTub | UI Inspi|", "YouTub | UI Inspi"))
        #expect(KumoroNoise.junk("→") && KumoroNoise.junk("c") && !KumoroNoise.junk("5") && !KumoroNoise.junk("OK"))
    }

    @Test func realChangesAreNeverNoise() {
        for (a, b) in [("Total 108", "Total 1000"), ("5,532", "7,532"), ("Save", "Saved"), ("checked", "unchecked"), ("Paused", "Playing"),
                       ("On", "Off"), ("Thanks, you are signed up.", "Sign up")] {
            #expect(!KumoroNoise.same(a, b), "\(a) / \(b)")
        }
    }

    @Test func aControlsOwnLabelIsListedOnce() {
        #expect(KumoroNoise.repeats("• Sig ×", label: "Sign up"))
        #expect(KumoroNoise.repeats("YouTub | UI Inspi", label: "YouTube | UI Inspiration for designers"))
        #expect(!KumoroNoise.repeats("Delete", label: "Cancel"))
        let tab = ScreenControl(role: "radio", label: "YouTube | UI Inspiration for designers", rect: CGRect(x: 0, y: 0, width: 0.2, height: 0.05))
        let merged = ScreenControls.merge([ScreenElement(id: 1, text: "• YouTub | UI Inspi", rect: CGRect(x: 0.02, y: 0.01, width: 0.1, height: 0.02)),
                                           ScreenElement(id: 2, text: "Welcome", rect: CGRect(x: 0.3, y: 0.3, width: 0.1, height: 0.02))], [tab])
        #expect(merged.map(\.text) == ["[radio] YouTube | UI Inspiration for designers", "Welcome"])
    }

    @Test func numbersComeFromTheAppNotFromReading() {
        #expect(KumoroNoise.exact("4,57,01źł", in: "4,57,012") == "4,57,012")
        #expect(KumoroNoise.exact("Total 1O00 rupees", in: "Rent due. Total 1000 rupees by Friday.") == "Total 1000 rupees")
        #expect(KumoroNoise.exact("milk 5€", in: "eggs 12 milk 50 bread 9") == "milk 50")
        #expect(KumoroNoise.exact("Settings", in: "Total 1000 rupees") == nil)
        #expect(KumoroNoise.exact("Item 1O3", in: "Item 113 Item 123") == nil)   // either could be meant
        let rect = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.03)
        let app = ScreenControl(role: ScreenControls.exactRole, label: "4,57,012", rect: rect)
        let merged = ScreenControls.merge([ScreenElement(id: 1, text: "4,57,01źł", rect: rect),
                                           ScreenElement(id: 2, text: "4,57,01źł", rect: rect.offsetBy(dx: 0, dy: 0.5))], [app])
        #expect(merged.map(\.text) == ["4,57,012", "4,57,01źł"])   // corrected where the app says so, and never listed twice
    }

    @Test func theChangeNoteSkipsMisreadWords() {
        let a = page([words("Speedv"), words("Total 5"), words("c")]), b = page([words("• Speedv"), words("Total 6"), words("→")])
        let c = KumoroScreenUpdate.changes(from: a, to: b)
        #expect(c?.appeared == ["Total 6"] && c?.gone == ["Total 5"])
    }
}

@Suite struct KumoroReplySlipTests {
    private func parse(_ s: String, openEnded: Bool = true) throws -> KumoroDecision {
        try KumoroLines.parse(s, ids: ["e1"], final: true, openEnded: openEnded)
    }

    /// 28 whole replies were thrown away for this; the model then sent the same lines again.
    @Test func aMissingClosingWordMeansContinue() throws {
        let d = try parse("c e1")
        #expect(d.steps == [click("e1")] && d.next == .continue && d.reply == nil)
        #expect(throws: KumoroParseError.self) { try parse("c e1", openEnded: false) }   // a provider that can cut replies short
        #expect(throws: KumoroParseError.self) { try parse("The button is on the left.") }
        #expect(throws: KumoroParseError.self) { try parse("") }
    }

    @Test func scrollingFromARowThatLeftKeepsScrolling() throws {
        let d = try parse("s e99 down 15\n<br>\ncontinue")
        #expect(d.steps == [.scroll(nil, direction: "down", amount: 15)])
        #expect(throws: KumoroParseError.self) { try parse("c e99\ncontinue") }   // a click must never guess
    }

    @Test func strayFencesAndPunctuationAreForgiven() throws {
        #expect(try parse("c e1\ncontinue\n```").next == .continue)
        let d = try parse("c e1\ncontinue, done once it loads")
        #expect(d.next == .continue && d.reply == nil && d.steps.count == 1)
        #expect(try parse("done. All set").reply == "All set")
    }
}

@Suite struct KumoroFindBarTests {
    @Test func onlyTheKeysThatWorkTheBarMayGoToIt() {
        for keys in ["return", "enter", "escape", "cmd+g", "cmd+shift+g"] { #expect(KumoroInputGuard.usesFindBar(.key(keys)), "\(keys)") }
        for keys in ["cmd+w", "cmd+delete", "space", "tab", "cmd+return"] { #expect(!KumoroInputGuard.usesFindBar(.key(keys)), "\(keys)") }
        #expect(KumoroInputGuard.usesFindBar(.type(nil, text: "x", replace: false)))
        #expect(!KumoroInputGuard.usesFindBar(.type(.element("e1"), text: "x", replace: false)))
        #expect(!KumoroInputGuard.usesFindBar(click("e1")))
    }
}
