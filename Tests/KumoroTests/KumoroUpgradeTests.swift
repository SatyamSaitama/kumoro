import AppKit
import Foundation
import Testing
@testable import Kumoro

/// Window targeting, compact screen updates, local checks, verified routines, stitched motion, metrics.
@Suite struct KumoroUpgradeTests {
    static func window(_ id: Int, _ r: CGRect, pid: pid_t = 12, alpha: Double = 1, layer: Int = 0) -> [String: Any] {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowAlpha as String: NSNumber(value: alpha),
         kCGWindowLayer as String: layer, kCGWindowBounds as String: r.dictionaryRepresentation]
    }
    static func id(_ r: Result<[String: Any], KumoroFocusProblem>) -> Int? { (try? r.get())?[kCGWindowNumber as String] as? Int }
    static func problem(_ r: Result<[String: Any], KumoroFocusProblem>) -> KumoroFocusProblem? {
        if case .failure(let p) = r { return p }
        return nil
    }

    // MARK: stage 1, window targeting

    @Test func skipsTheMeasuredChromeHelperSurface() {
        // The live Mavis run: a 66 × 20 surface at (10, 44) ahead of the focused 1512 × 949 window.
        let focused = CGRect(x: 0, y: 33, width: 1512, height: 949)
        let list = [Self.window(9, CGRect(x: 10, y: 44, width: 66, height: 20)), Self.window(1, focused)]
        #expect(Self.id(KumoroWindowPick.choose(list, pid: 12, focused: focused)) == 1)
        #expect(Self.id(KumoroWindowPick.choose(list, pid: 12, focused: nil)) == 1)
        #expect((KumoroKeyboardTarget.frontWindow(list, pid: 12)?[kCGWindowNumber as String] as? Int) == 1)
    }

    @Test func refusesAmbiguousOrMismatchedWindows() {
        let focused = CGRect(x: 0, y: 33, width: 1512, height: 949)
        let twins = [Self.window(1, focused), Self.window(2, focused.offsetBy(dx: 1, dy: 1))]
        // Twins with the frontmost among them: the frontmost has focus (two maximized browser windows).
        #expect(Self.id(KumoroWindowPick.choose(twins, pid: 12, focused: focused, app: "Chrome")) == 1)
        // Twins behind a different front window: can't tell.
        let behind = [Self.window(5, CGRect(x: 900, y: 600, width: 400, height: 300))] + twins
        #expect(Self.problem(KumoroWindowPick.choose(behind, pid: 12, focused: focused, app: "Chrome")) == .ambiguous("Chrome"))
        let elsewhere = [Self.window(3, CGRect(x: 2000, y: 0, width: 800, height: 600))]
        #expect(Self.problem(KumoroWindowPick.choose(elsewhere, pid: 12, focused: focused, app: "Chrome")) == .mismatch("Chrome"))
        #expect(Self.problem(KumoroWindowPick.choose([], pid: 12, focused: focused, app: "Chrome")) == .noWindow("Chrome"))
    }

    @Test func aDialogOverTheFocusedWindowStillWins() {
        let focused = CGRect(x: 0, y: 0, width: 1680, height: 1050)
        let dialog = Self.window(2, CGRect(x: 600, y: 300, width: 410, height: 130))
        #expect(Self.id(KumoroWindowPick.choose([dialog, Self.window(1, focused)], pid: 12, focused: focused)) == 2)
        // A window of the same app elsewhere on screen doesn't hold focus: the matched window does.
        let other = Self.window(4, CGRect(x: 1800, y: 0, width: 600, height: 400))
        #expect(Self.id(KumoroWindowPick.choose([other, Self.window(1, focused)], pid: 12, focused: focused)) == 1)
    }

    @Test func anchorsNameWhatChanged() {
        let a = KumoroAnchor(pid: 1, app: "Safari", window: 10, title: "Inbox", at: 0)
        #expect(a.drift(to: a, strict: true) == nil)
        #expect(a.drift(to: .init(pid: 2, app: "Notes", window: 4, title: "", at: 1), strict: false)?.contains("Safari to Notes") == true)
        #expect(a.drift(to: .init(pid: 1, app: "Safari", window: 11, title: "Inbox", at: 1), strict: false)?.contains("dialog") == true)
        let tab = KumoroAnchor(pid: 1, app: "Safari", window: 10, title: "News", at: 1)
        #expect(a.drift(to: tab, strict: false) == nil)
        #expect(a.drift(to: tab, strict: true)?.contains("another tab") == true)
        #expect(a.drift(to: nil, strict: false) != nil)
    }

    @MainActor @Test func inputStopsWhenFocusMovedAndTheModelLooksAgain() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e2"}],"next":"done"}"#,
                             #"{"steps":[{"op":"click","at":"e2"}],"next":"done"}"#,
                             #"{"next":"done","reply":"Selected."}"#])
        let a = RecordingActor()
        var look = fakeLook()
        look.anchor = KumoroAnchor(pid: 1, app: "Safari", window: 10, title: "Fixture", at: 0)
        let s = await makeSession(p, actor: a, look: look)
        var calls = 0
        s.anchorNow = {
            calls += 1
            return calls == 1 ? KumoroAnchor(pid: 2, app: "Notes", window: 3, title: "", at: 1) : look.anchor
        }
        s.submit("Select the green tab")
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 3)
        #expect(p.turns[1].results.first?.hasPrefix(KumoroSession.stalePrefix) == true)
        #expect(a.ran == [.click(.element("e2"), button: "left", count: 1)])   // only the click from the fresh reading
        #expect(s.metrics.staleStops >= 1)
        await s.end(reason: nil)
    }

    // MARK: stage 2, compact screen update

    @MainActor @Test func keepsRelevantControlsAndMarksWhatIsNew() {
        var elements = (1...200).map { ("e\($0)", "Story \($0)", "") }
        elements[179] = ("e180", "[button] Downloads", "button")
        let look = fakeLook(elements, app: "Finder")
        let text = KumoroScreenUpdate.describe(look, goal: "Open Downloads in Finder", limit: 40)
        let lines = text.split(separator: "\n")
        #expect(lines[0].hasPrefix("App: Finder.") && lines[1].hasPrefix("Picture"))
        #expect(text.contains("e180 [button] Downloads"))
        #expect(text.contains("less relevant elements not listed"))
        #expect(lines.count == 2 + 40 + 1)

        let before = fakeLook([("e1", "[tab] Blue", "tab")])
        let after = fakeLook([("e1", "[tab] Blue", "tab"), ("e2", "[sheet] Save changes?", "sheet")])
        let update = KumoroScreenUpdate.describe(after, goal: "x", previous: before,
                                                  focused: .init(id: "focus", text: "Name", rect: .zero, role: "text field"))
        #expect(update.contains("Keyboard focus: [text field] name."))
        #expect(update.contains("e2 [sheet] Save changes? @") && update.contains("(new)"))
        #expect(!update.contains("e1 [tab] Blue @ 100,84 (new)"))
        #expect(KumoroScreenUpdate.changeNote(from: before, to: after)?.contains("new “[sheet] Save changes?”") == true)
        #expect(KumoroScreenUpdate.changeNote(from: before, to: fakeLook(app: "Notes"))?.contains("from Safari to Notes") == true)
    }

    // MARK: stage 3, local result checks

    @Test func commandsHaveLocalEvidence() {
        typealias E = KumoroEvidence
        #expect(E.expectation(for: "find") == .textFocus)
        #expect(E.expectation(for: "focus address bar") == .textFocus)
        #expect(E.expectation(for: "find next") == .anyChange)
        #expect(E.expectation(for: "new tab") == .newSurface)
        #expect(E.expectation(for: "bold") == .anyChange)
        let before = E(window: 1, title: "Inbox", windows: 1, focusRole: "AXWebArea", focusLabel: "")
        #expect(E.satisfied(.textFocus, before: before, after: E(window: 1, title: "Inbox", windows: 1, focusRole: "AXTextField", focusLabel: "Find")))
        #expect(!E.satisfied(.textFocus, before: before, after: before))
        #expect(E.satisfied(.newSurface, before: before, after: E(window: 1, title: "New Tab", windows: 1, focusRole: "AXTextField", focusLabel: "")))
        #expect(!E.satisfied(.newSurface, before: before, after: before))
    }

    // MARK: stage 4, verified routines

    @Test func shortcutsRememberTheirCommandAndResolveRemaps() {
        var menu = KumoroMenu()
        menu.add(title: "as List", character: "2", modifiers: 0, enabled: true)
        #expect(KumoroMuscle.command(for: "cmd+2", bundle: "com.apple.finder", menu: menu) == "as list")
        #expect(KumoroMuscle.command(for: "cmd+2", bundle: "com.apple.finder", menu: KumoroMenu()) == "as list")
        #expect(KumoroMuscle.command(for: "down, down", bundle: "com.apple.finder", menu: menu) == nil)
        let move = KumoroRoutine.Move(op: .key, keys: "cmd+2", command: "as list")
        var remapped = KumoroMenu()
        remapped.add(title: "as List", character: "2", modifiers: 2, enabled: true)   // ⌥⌘2
        #expect(KumoroMuscle.keys(for: move, bundle: "com.apple.finder", menu: remapped) == "cmd+opt+2")
        var disabled = KumoroMenu()
        disabled.add(title: "as List", character: "2", modifiers: 0, enabled: false)
        #expect(KumoroMuscle.keys(for: move, bundle: "com.apple.finder", menu: disabled) == nil)
        #expect(KumoroMuscle.keys(for: move, bundle: "com.apple.finder", menu: KumoroMenu()) == "cmd+2")
    }

    @Test func completionChecksKeepOnlyGoalWords() {
        let goal = "Open Downloads in Finder and use list view"
        let check = KumoroMuscle.check(goal: goal, app: "Finder", window: "Downloads", focusRole: "outline")
        #expect(check.title == "Downloads" && check.focusRole == nil && check.decisive)
        #expect(check.passes(app: "Finder", window: "Downloads", focusRole: nil))
        #expect(!check.passes(app: "Finder", window: "Documents", focusRole: nil))
        #expect(!check.passes(app: "Safari", window: "Downloads", focusRole: nil))
        let screenText = KumoroMuscle.check(goal: goal, app: "Mail", window: "Re: payroll for Kate", focusRole: nil)
        #expect(screenText.title == nil && !screenText.decisive)
        // Routines saved before checks existed still load.
        let old = #"[{"goal":"x","app":"Safari","moves":[{"op":"key","keys":"cmd+t"}],"uses":2,"learned":0}]"#
        let store = KumoroMuscleStore.inMemory()
        store.data = Data(old.utf8)
        #expect(KumoroMuscle.all(store).first?.check == nil && KumoroMuscle.all(store).first?.uses == 2)
    }

    @MainActor @Test func secondRunReplaysWithTheRemappedKeyAndChecksLocally() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e1"},{"op":"key","keys":"cmd+2"}],"next":"done"}"#,
                             #"{"next":"done","reply":"Downloads is in list view."}"#])
        let a = RecordingActor()
        var look = fakeLook([("e1", "[row] Downloads", "row")], app: "Finder")
        look.window = "Downloads"
        let s = await makeSession(p, actor: a, look: look)
        s.keyboardTarget = { KumoroKeyboardTarget(pid: 7, app: "Finder", bundle: "com.apple.finder", window: 3, scope: $0) }
        var menu = KumoroMenu()
        menu.add(title: "as List", character: "2", modifiers: 0, enabled: true)
        s.menuReader = { _ in menu }
        let goal = "Open Downloads in Finder and use list view"
        s.submit(goal)
        await waitUntil { s.goal == nil && p.turns.count == 2 }
        let learned = s.learnedRoutines.first
        #expect(learned?.moves.last?.command == "as list")
        #expect(learned?.check?.title == "Downloads")

        // The user remaps "as List" to ⌥⌘2. The replay resolves it again and confirms without a model.
        menu = KumoroMenu()
        menu.add(title: "as List", character: "2", modifiers: 2, enabled: true)
        s.submit(goal)
        await waitUntil { s.goal == nil }
        #expect(p.turns.count == 2)
        #expect(Array(a.ran.suffix(2)) == [.click(.element("e1"), button: "left", count: 1), .key("cmd+opt+2")])
        #expect(s.learnedRoutines.first?.localPasses == 1)
        #expect(s.metrics.localOnly >= 1 && s.metrics.replayed >= 1)
        await s.end(reason: nil)
    }

    @MainActor @Test func aPartialReplayHandsOverTheConfirmedSteps() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e1"},{"op":"click","at":"e2"}],"next":"done"}"#,
                             #"{"next":"done"}"#, #"{"next":"done"}"#])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.submit("Select blue then green")
        await waitUntil { s.goal == nil && p.turns.count == 2 }
        s.looker = { _, _ in fakeLook([("e1", "[tab] Blue", "tab")]) }
        s.submit("Select blue then green")
        await waitUntil { s.goal == nil && p.turns.count == 3 }
        let note = p.turns.last?.results.first ?? ""
        #expect(note.contains("repeated 1 of 2") && note.contains("1. ") && note.contains("last confirmed step"))
        await s.end(reason: nil)
    }

    // MARK: stage 5, stitched motion

    static func frame(_ gray: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(gray: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
        return ctx.makeImage()!
    }

    @Test func stitchesTheTellingMomentsInOrder() throws {
        // Ten frames: quiet, then two jumps in brightness. The picks are the first, the jumps and the newest.
        let grays: [CGFloat] = [0.1, 0.1, 0.1, 0.9, 0.9, 0.9, 0.9, 0.3, 0.3, 0.3]
        let sigs = grays.map { KumoroStitch.signature(Self.frame($0)) }
        let picks = KumoroStitch.select(sigs, count: 4)
        #expect(picks == [0, 3, 7, 9])
        #expect(KumoroStitch.label(9.6, reference: 10) == "-0.4 s" && KumoroStitch.label(10.2, reference: 10) == "+0.2 s")
        let frames = picks.map { KumoroFrameRing.Frame(image: Self.frame(grays[$0]), at: Double($0) * 0.2) }
        let jpeg = try #require(KumoroStitch.compose(frames, reference: 1.6))
        let image = try #require(NSImage(data: jpeg)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(image.width == KumoroStitch.width && image.height > image.width / 2)

        let ring = KumoroFrameRing()
        for i in 0..<40 { let t = Double(i) * 0.1; if ring.wants(t) { ring.add(Self.frame(0.5), at: t) } }
        #expect(ring.recent(within: 10, now: 4).count <= Int(KumoroFrameRing.span * 6) + 1)
        ring.clear()
        #expect(ring.recent(within: 10, now: 4).isEmpty)
    }

    @Test func motionGoesOnlyAsASecondLabelledImage() {
        var t = KumoroTurn(goal: "g", revision: 0, screenText: "App: X.", picture: Data([1]), pictureSize: CGSize(width: 1, height: 1),
                            recent: [], results: [], steer: nil)
        #expect(!KumoroPrompt.text(t).contains("MOTION"))
        t.motion = Data([2])
        #expect(KumoroPrompt.text(t).contains("MOTION (second image)"))
    }

    // MARK: general play controller

    @Test func gameProfilesAreLearnedPerDocumentNotByTitle() {
        let focus = KumoroGameFocus(title: "Score 41", document: "https://games.example/play/run?id=3#x", webFrame: "")
        #expect(KumoroGameProfile.key(app: "Chrome", focus: focus) == "games.example/play/run")
        let profiles = KumoroGameProfiles.inMemory()
        profiles.learn("games.example/play/run", kind: .auto, controls: nil)
        #expect(profiles.all.isEmpty)   // "auto" teaches nothing
        profiles.learn("games.example/play/run", kind: .typingRunner, controls: nil)
        profiles.learn("games.example/play/run", kind: .typingRunner, controls: nil)
        let p = profiles.find("games.example/play/run")
        #expect(p?.rounds == 2 && p?.directKind == .typingRunner && p?.hint.contains("typing-runner") == true)
        profiles.learn("arcade.example/maze", kind: .navigate, controls: "arrows")
        #expect(profiles.find("arcade.example/maze")?.directKind == nil)   // needs a model-supplied playfield
    }

    @Test func guidanceNamesNoGameTitles() {
        let g = KumoroGamePlan.guidance.lowercased()
        #expect(!g.contains("mavis") && !g.contains("tomb"))
    }

    // MARK: metrics

    @Test func metricsSeparateLocalFromModelWork() {
        var m = KumoroMetrics()
        var t = KumoroMetrics.Trace(started: 10, calls: 4)
        t.firstAction = 10.5; t.local = 2; t.verified = true; t.replayed = true
        m.record(t, calls: 4, now: 11)
        var u = KumoroMetrics.Trace(started: 20, calls: 4)
        u.firstAction = 22; u.model = 3; u.failed = 1
        m.record(u, calls: 7, now: 25)
        #expect(m.tasks == 2 && m.verified == 1 && m.localOnly == 1 && m.replayed == 1)
        #expect(m.modelCalls == 3 && m.localActions == 2 && m.modelActions == 3 && m.failedSteps == 1)
        #expect(abs(m.meanFirstAction - 1.25) < 1e-9 && abs(m.meanTask - 3) < 1e-9 && m.verifiedRate == 0.5)
    }
}

@Suite struct KumoroRunnerCanvasTests {
    @Test func theFocusedFramesExactCanvasReplacesAPixelEstimate() throws {
        // Live run, 18 Dec: the focused frame is 846 × 496; its 16:9 canvas is 846 × 476.
        // The pixel estimate came out 846 × 489 and lost the floor after the first section.
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let frame = CGRect(x: 408, y: 190, width: 846, height: 496)
        let estimate = CGRect(x: 408, y: 196, width: 846, height: 489)
        let canvas = try #require(KumoroGameFinder.refined(estimate, selected: .typingRunner, frame: frame, visible: screen))
        #expect(abs(canvas.height - 846 * 9 / 16) < 1 && abs(canvas.minY - (frame.midY - canvas.height / 2)) < 1)
        // Only for the runner's 16:9 layout, and only when it's the same playfield.
        #expect(KumoroGameFinder.refined(estimate, selected: .cues, frame: frame, visible: screen) == nil)
        #expect(KumoroGameFinder.refined(estimate.offsetBy(dx: 600, dy: 0), selected: .typingRunner, frame: frame, visible: screen) == nil)
        #expect(KumoroGameFinder.refined(estimate, selected: .typingRunner, frame: nil, visible: screen) == nil)
    }

    @Test func repeatedBlindFallsStopTheRound() {
        let runner = KumoroTypingRunner()
        runner.read([("Hit A to jump", .zero)], now: 0)
        for i in 1...3 {
            runner.read([("Wait...", .zero)], now: Double(i) * 16)
            runner.read([("Hit A to jump", .zero)], now: Double(i) * 16 + 2)
        }
        #expect(runner.blindFalls == 3)
    }
}

/// After an approval, only the approved step's target has to be unchanged.
@Suite struct KumoroApprovalRecheckTests {
    @MainActor static func look(_ extra: [(String, String, String)]) -> KumoroLook {
        var l = fakeLook([("e1", "[button] Submit", "button")] + extra)
        l.anchor = KumoroAnchor(pid: 1, app: "Chrome", window: 10, title: "Sign up", at: 0)
        return l
    }

    @MainActor @Test func unrelatedChangesKeepTheApprovedClick() throws {
        let before = Self.look([("e2", "(450) ChatGF ×", "")])
        let after = Self.look([("e2", "• (450) ChatGPT Sky ×", "")])
        let layout = try #require(KumoroLabels(before))
        #expect(!layout.matches(after))
        #expect(layout.stillTargets(.click(.element("e1"), button: "left", count: 1), in: after))
    }

    @MainActor @Test func aMovedOrMissingTargetStopsIt() throws {
        let layout = try #require(KumoroLabels(Self.look([("e2", "[button] Cancel", "button")])))
        var moved = Self.look([("e2", "[button] Cancel", "button")])
        moved.elements[0].rect.origin.y += 0.2
        #expect(!layout.stillTargets(.click(.element("e1"), button: "left", count: 1), in: moved))
        let renamed = fakeLook([("e1", "[button] Delete", "button")])
        #expect(!layout.stillTargets(.click(.element("e1"), button: "left", count: 1), in: renamed))
        var otherWindow = Self.look([("e2", "[button] Cancel", "button")])
        otherWindow.anchor = KumoroAnchor(pid: 1, app: "Chrome", window: 11, title: "Sign up", at: 0)
        #expect(!layout.stillTargets(.click(.element("e1"), button: "left", count: 1), in: otherWindow))
    }
}

@Suite struct KumoroTextOutlineTests {
    @Test func describesShapeNotContents() {
        let text = "Shopping list\nEggs 12\nMilk 100"
        #expect(AXControlState.outline(text: text, caret: (text as NSString).length)
                == "3 lines, caret at end of text (line 3), last line “Milk 100”")
        #expect(AXControlState.outline(text: text, caret: 13) == "3 lines, caret at end of line 1, last line “Milk 100”")
        #expect(AXControlState.outline(text: text, caret: 2) == "3 lines, caret in line 1, last line “Milk 100”")
        #expect(AXControlState.outline(text: "Shopping list\n", caret: nil) == "2 lines, last line empty")
        #expect(AXControlState.outline(text: String(repeating: "x", count: 80), caret: nil) == "1 line, last line 80 characters")
    }
}

@Suite struct KumoroTextSelectionTests {
    @Test func namesAShortSelection() {
        let text = "Order code: QX-61141"
        #expect(AXControlState.outline(text: text, caret: 12, selected: 8)
                == "1 line, caret in line 1, selected “QX-61141”, last line “Order code: QX-61141”")
    }
}
