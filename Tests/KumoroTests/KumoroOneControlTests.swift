import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Kumoro

/// Replies are solid bubbles under the orb, coloured to stand out from what's behind.
@Suite(.serialized) struct KumoroBubbleTests {
    @Test func colourContrastsWithTheScreen() throws {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cells = (0..<64 * 48).map { UInt8($0 % 64 < 32 ? 245 : 20) }      // light left half, dark right half
        func light(_ x: CGFloat) -> Double? {
            KumoroNoteInk.luminance(cells: cells, cols: 64, rows: 48, frame: frame, region: CGRect(x: x, y: 60, width: 380, height: 90))
        }
        #expect(KumoroNoteInk.tone(luminance: light(100)) == .darkInk && KumoroNoteInk.tone(luminance: light(900)) == .lightInk)
        #expect(light(3000) == nil && KumoroNoteInk.luminance(cells: [], cols: 64, rows: 48, frame: frame, region: frame) == nil)
    }

    @Test func repliesTypeOutLetterByLetter() {
        let all = KumoroBubbleText.lines("Two **big** things:\n- One\n- Two")
        func shown(_ n: Int) -> [String] { KumoroBubbleText.typed(all, n).map { ($0.bullet ? "• " : "") + String($0.words.characters) } }
        #expect(shown(5) == ["Two b"] && shown(15) == ["Two big things:"] && shown(17) == ["Two big things:", "• On"])
        #expect(KumoroBubbleText.typed(all, 21) == all && KumoroBubbleText.typed(all, 999) == all)
    }

    @MainActor @Test func longAndCodeRepliesAreBubblesToo() async throws {
        let code = KumoroBubbleText.lines("Run this:\n```sh\nls *a* *b*\n```\nThen **stop**.")
        #expect(code.map { String($0.words.characters) } == ["Run this:", "ls *a* *b*", "Then stop."] && code.map(\.code) == [false, true, false])
        // It scrolls inside the bubble instead of growing down the screen.
        let long = String(repeating: "Here is some more about it. ", count: 60)
        let r = ImageRenderer(content: KumoroBubbleText(text: long, onLight: false).frame(width: 372))
        #expect(try #require(r.nsImage).size.height <= KumoroBubbleText.tallest + 30)
        let small = ImageRenderer(content: KumoroBubbleText(text: "Yes, I'm here.", onLight: false))
        #expect(try #require(small.nsImage).size.height < 60)
        let d = try KumoroLines.parse("done • One **big** thing.\n• Two.\n\n• Three.", ids: [], final: true)
        #expect(d.next == .done && d.reply == "• One **big** thing.\n• Two.\n• Three.")
    }

    @MainActor @Test func anAnswerWrittenBeforeABareDoneIsShown() async {
        let answer = "- **Sunlight** is a mix.\n- **Air** scatters blue."
        let s = await makeSession(FakePlanner([answer + "\n\ndone"]), actor: RecordingActor())
        s.submit("Why is the sky blue?")
        await waitUntil { s.goal == nil }
        #expect(s.reply == answer && s.bubbles.map(\.text) == [answer])
        await s.end(reason: nil)
        // Narration before an action is still only narration.
        var acting = KumoroDecision(steps: [.key("cmd+s")], next: .done)
        #expect(KumoroLines.answer(before: "k cmd+s\ndone", in: "Saving.\nk cmd+s\ndone", acting) == nil)
        acting.steps = []
        #expect(KumoroLines.answer(before: "done", in: "done", acting) == nil)
    }

    @Test func everyBubbleHasAnEnd() {
        #expect(KumoroBubble.lifetime("Which folder should I use?", didSomething: false) == 30)
        #expect(KumoroBubble.lifetime("Dark mode is on.", didSomething: true) == 3)
        #expect(KumoroBubble.lifetime("The green tab is the archive.", didSomething: false) == 6)
        #expect(KumoroBubble.lifetime(String(repeating: "word ", count: 400), didSomething: false) == 60)
    }

    /// Replies, questions and notes beside something on screen all go by themselves; opening the orb brings a reply back.
    @MainActor @Test func bubblesGoByThemselves() async {
        let p = FakePlanner([#"{"reply":"Which tab?","next":"ask"}"#,
                             #"{"steps":[{"op":"mark","marks":[{"kind":"text","at":"e1","text":"This one"}]}],"next":"done"}"#])
        let s = await makeSession(p, actor: RecordingActor())
        s.bubbleSeconds = { _ in 0.15 }
        s.submit("Open the tab")
        await waitUntil { s.bubbles.count == 1 }
        await waitUntil { s.bubbles.isEmpty }
        #expect(s.bubbles.isEmpty && s.reply == "Which tab?")
        s.showLastReply()
        #expect(s.bubbles.map(\.text) == ["Which tab?"])
        await waitUntil { s.bubbles.isEmpty }
        s.submit("What is this tab for?")
        await waitUntil { !s.notes.isEmpty }
        await waitUntil { s.notes.isEmpty }
        #expect(s.notes.isEmpty && s.bubbles.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func theLastTwoRepliesStayUntilDismissed() async throws {
        let p = FakePlanner(["One.", "Two.", "Three."].map { #"{"reply":"\#($0)","next":"done"}"# })
        let s = await makeSession(p, actor: RecordingActor())
        for (i, ask) in ["first question", "second question", "third question"].enumerated() {
            s.submit(ask)
            await waitUntil { s.goal == nil && s.bubbles.last?.text == ["One.", "Two.", "Three."][i] }
        }
        #expect(s.bubbles.map(\.text) == ["Two.", "Three."] && s.replyInBubble && s.caption.isEmpty)
        s.dismissBubble(try #require(s.bubbles.first).id)
        #expect(s.bubbles.map(\.text) == ["Three."] && s.reply == "Three.")
        await s.end(reason: nil)
        #expect(s.bubbles.isEmpty)
    }

    @MainActor @Test func looks() throws {
        let view = HStack(spacing: 0) {
            ForEach([true, false], id: \.self) { light in
                VStack(alignment: .leading, spacing: 8) {
                    KumoroBubbleText(text: "Yes, I'm here.", onLight: light)
                    KumoroBubbleText(text: "I can use apps and the web, type, click, draw and research. Tell me what you'd like done.", onLight: light)
                    KumoroBubbleText(text: "• **Sunlight** holds every colour.\n• Air scatters **blue** the most.", onLight: light)
                }
                .padding(24).frame(width: 440, alignment: .leading).background(Color(white: light ? 0.96 : 0.13))
            }
        }
        let r = ImageRenderer(content: view)
        r.scale = 2
        let image = try #require(r.nsImage)
        if let dir = ProcessInfo.processInfo.environment["KUMORO_POLISH_PREVIEW"],
           let data = image.tiffRepresentation, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("bubbles.png"))
        }
    }
}

/// One control: the orb, which opens into a typing box.
@Suite(.serialized) struct KumoroOrbTypingTests {
    @Test func theOpenBoxHoldsForAsLongAsItTakes() {
        var h = KumoroUserHold(resumeAfter: 2)
        h.pin(true, at: 10)
        #expect(h.paused && h.holding(at: 60))
        h.pin(false, at: 60)
        #expect(h.holding(at: 61) && !h.holding(at: 62))
        var idle = KumoroUserHold(resumeAfter: 2)
        idle.pin(false, at: 5)
        #expect(!idle.needsCheck)
    }

    @MainActor @Test func openingAndClosingTheBoxDoesNotStopTheTask() async {
        let p = FakePlanner([#"{"steps":[{"op":"click","at":"e1"},{"op":"click","at":"e2"}],"next":"continue"}"#,
                             #"{"reply":"Done.","next":"done"}"#])
        let a = SlowActor()
        let s = await makeSession(p, actor: RecordingActor())
        s.actor = a
        s.resumeAfterInput = 1
        s.frontApp = { 42 }
        a.onRun = { [weak s] _ in Task { @MainActor in s?.composerOpen(true) } }
        s.submit("Click the tabs")
        await waitUntil { s.pausedForUser }
        try? await Task.sleep(for: .milliseconds(1300))      // longer than the usual resume
        #expect(s.pausedForUser && s.goal != nil && p.turns.count == 1)
        a.onRun = nil
        s.composerOpen(false)
        await waitUntil { s.goal == nil }
        #expect(s.reply == "Done." && !s.pausedForUser)
        await s.end(reason: nil)
    }

    @MainActor @Test func typingALetterStartsTheCorrection() async {
        let p = FakePlanner([#"{"next":"done"}"#])
        p.delays = [0: 2]
        let s = await makeSession(p, actor: RecordingActor())
        s.submit("Click the tabs")
        await waitUntil { p.turns.count == 1 }
        s.composerOpen(true)
        #expect(s.pausedForUser && !s.isComposerOwned)
        let token = s.beginCorrection()
        #expect(s.isComposerOwned && !s.pausedForUser)
        s.cancelCorrection(token: token)
        await s.end(reason: nil)
    }

    @Test func theOldNavyIsNoLongerKeptAsAChoice() {
        for saved in [nil, "#0B1E3A", "#0a1d37"] { #expect(KumoroSession.overlayColor(saved: saved) == "#141414") }
        #expect(KumoroSession.overlayColor(saved: "#336699") == "#336699")      // a colour you picked stays
    }

    @Test func theLabelSaysWhatItIsDoing() {
        for (step, label) in [("Click “Dark mode”", "Clicking Dark mode"), ("Open Microsoft Excel", "Opening Microsoft Excel"),
                              ("Open https://www.example.com/a?b=c", "Opening example.com"), ("Type “my secret plan” into “Notes”", "Typing"),
                              ("Press cmd+s", "Pressing cmd+s"), ("Draw (4 points)", "Working")] {
            #expect(KumoroSession.pillLabel(step) == label)
        }
    }

    /// "This" is the screen the pointer is on.
    @MainActor @Test func aRequestStartsOnThePointersScreen() async {
        func window(_ id: CGWindowID, _ display: CGDirectDisplayID) -> KumoroDesktop.Window {
            .init(id: id, pid: 1, app: "App \(id)", title: "", frame: .init(x: 0, y: 0, width: 400, height: 300), display: display)
        }
        let desktop = KumoroDesktop(displays: [], windows: [window(10, 1), window(20, 2), window(21, 2)], focused: 10)
        #expect(desktop.window(under: 2)?.id == 20)          // the front one there
        #expect(desktop.window(under: 1) == nil && desktop.window(under: 3) == nil && desktop.window(under: nil) == nil)
        for (ask, raised) in [("What is this?", [CGWindowID(20)]), ("What's on the left screen?", [])] {
            let s = await makeSession(FakePlanner([#"{"reply":"A page.","next":"done"}"#]), actor: RecordingActor())
            var got: [CGWindowID] = []
            s.desktopSnapshot = { desktop }
            s.pointerDisplay = { 2 }
            s.raiseWindow = { got.append($0.id); return true }
            s.submit(ask)
            await waitUntil { s.goal == nil }
            #expect(got == raised, "\(ask)")
            await s.end(reason: nil)
        }
    }

    @MainActor @Test func openAndClosedLooks() throws {
        let session = KumoroSession(engine: .local, localModel: nil)
        for (typing, width) in [(false, 304.0), (true, 480.0)] {
            for dark in [false, true] {
                let view = KumoroControlView(session: session, typing: typing)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .padding(12).background(Color(white: dark ? 0.12 : 0.91))
                let r = ImageRenderer(content: view)
                r.scale = 2
                let image = try #require(r.nsImage)
                #expect(image.size.width == width && image.size.height < 110, "\(image.size)")
                if let dir = ProcessInfo.processInfo.environment["KUMORO_POLISH_PREVIEW"],
                   let data = image.tiffRepresentation, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("orb-\(typing ? "open" : "closed")-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }
}

/// Moving a card or a slider isn't worth a question; moving files, dropping on Trash or into a privacy list is.
@Suite struct KumoroDragGateTests {
    private func verdict(_ c: KumoroGate.Context, _ p: KumoroPermission = .pauseOnRisk) -> String {
        switch KumoroGate.check(.drag(from: .element("e1"), to: .element("e2")), c, permission: p) {
        case .allow: "allow"
        case .pause: "ask"
        case .block: "block"
        }
    }

    @Test func onlyRiskyDragsAsk() {
        #expect(verdict(.init(label: "Design review", app: "Google Chrome", drop: "In progress")) == "allow")
        #expect(verdict(.init(label: "Volume", app: "Music")) == "allow")
        for c in [KumoroGate.Context(label: "report.pdf", app: "Finder", drop: "Archive"), .init(label: "Kumoro", app: "System Settings"),
                  .init(label: "Card", app: "Google Chrome", drop: "Trash"), .init(label: "Mail", app: "Mail", drop: "Bin"),
                  .init(label: "Card", app: "Google Chrome", drop: "Delete"), .init(label: "file", app: "Terminal")] {
            #expect(verdict(c) == "ask", "\(c)")
        }
        #expect(verdict(.init(app: "Google Chrome", systemPrompt: true)) == "block")
        #expect(verdict(.init(label: "Card", app: "Google Chrome"), .askEveryTime) == "ask")
        #expect(verdict(.init(label: "Card", app: "Google Chrome"), .observeOnly) == "block")
    }

    /// The gate is told what the drag lands on, by name or by point.
    @MainActor @Test func theDropIsCheckedInARealTask() async {
        for (drop, asks) in [("[button] In progress", false), ("[button] Trash", true)] {
            for to in [#""e2""#, "[225,72]"] {
                var look = fakeLook([("e1", "[button] Card", "button"), ("e2", drop, "button")])
                look.jpeg = Data([0xFF, 0xD8])     // points are only accepted with a picture
                let a = RecordingActor()
                let s = await makeSession(FakePlanner([#"{"steps":[{"op":"drag","from":"e1","to":\#(to)}],"next":"continue"}"#, #"{"next":"done"}"#]), actor: a, look: look)
                s.submit("Move the card")
                await waitUntil { s.approval != nil || s.goal == nil }
                #expect((s.approval != nil) == asks && a.ran.isEmpty == asks, "\(drop) \(to)")
                await s.end(reason: nil)
            }
        }
    }
}
