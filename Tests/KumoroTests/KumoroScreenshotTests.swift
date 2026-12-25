import AppKit
import Testing
@testable import Kumoro

extension KumoroSessionTests {
    @MainActor private func screenshotLook() throws -> KumoroLook {
        let context = try #require(CGContext(data: nil, width: 2000, height: 1200, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1200))
        var look = fakeLook([("e1", "[button] Worked for 3m 24s", "button")], app: "Antigravity")
        look.anchor = .init(pid: 1234, app: look.app, window: 77, title: "Fixture", at: 1)
        look.cleanFrame = context.makeImage()
        look.jpeg = Data([1, 2, 3]) // deliberately not a usable JPEG
        return look
    }

    @MainActor @Test func screenshotLogThenAttachByVoice() async throws {
        let look = try screenshotLook()
        let planner = FakePlanner([
            "c e1\ncontinue",
            "ask Which screenshot file should I use?",
            #"{"steps":[{"op":"screenshot","rect":[10,20,200,90]}],"next":"continue"}"#,
            #"{"steps":[{"op":"paste_screenshot"}],"next":"continue"}"#,
            "done The draft shows the screenshot."
        ])
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor, look: look)
        s.inputState = { .init(pid: 1234, app: look.app, window: 77, focus: 42, focusRole: "AXTextArea", focusLabel: "Draft", blocked: false) }
        s.submit("Can you take the screenshot of Rebuild Release Kumoro app build 50 pattern? That log?")
        await waitUntil { s.goal == nil }
        let image = try #require(s.screenshot.flatMap { NSBitmapImageRep(data: $0.png) })
        #expect(image.pixelsWide == 400 && image.pixelsHigh == 180)
        #expect(planner.turns.count == 3)
        #expect(s.reply?.contains("Captured") == true)
        s.submit("Yes, just attach it to anti gravity.")
        await waitUntil { s.approval != nil || s.goal == nil }
        #expect(s.approval?.step == .pasteScreenshot)
        #expect(actor.ran.count == 1)
        s.approve()
        await waitUntil { s.goal == nil }
        #expect(actor.ran == [.click(.element("e1"), button: "left", count: 1), .pasteScreenshot])
        #expect(s.reply == "The draft shows the screenshot.")
        #expect(planner.turns.last?.picture != nil)
        await s.end(reason: nil)
        #expect(s.screenshot == nil)
    }

    @MainActor @Test func screenshotStopsWhenDraftChanges() async throws {
        let look = try screenshotLook()
        let planner = FakePlanner([
            #"{"steps":[{"op":"screenshot"}],"next":"continue"}"#,
            #"{"steps":[{"op":"paste_screenshot"}],"next":"continue"}"#,
            "ask Which draft?",
            "ask Which draft?"
        ])
        let actor = RecordingActor()
        let s = await makeSession(planner, actor: actor, look: look)
        var focus = 42
        s.inputState = { .init(pid: 1234, app: look.app, window: 77, focus: focus, focusRole: "AXTextArea", focusLabel: "Draft", blocked: false) }
        s.submit("Take a new screenshot of this window and paste it here")
        await waitUntil { s.approval != nil || s.goal == nil }
        #expect(s.approval != nil)
        focus = 43
        s.approve()
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty)
        await s.end(reason: nil)
    }

    @Test func screenshotRequiresPictureAndValidBounds() throws {
        let size = CGSize(width: 100, height: 80)
        for rect in ["[-1,0,10,10]", "[0,0,101,10]", "[5,5,1,0]", "[1,2,3]"] {
            #expect(throws: KumoroParseError.self) {
                try KumoroParser.parse(#"{"steps":[{"op":"screenshot","rect":\#(rect)}]}"#, ids: [], pictureSize: size)
            }
        }
        #expect(throws: KumoroParseError.self) {
            try KumoroParser.parse(#"{"steps":[{"op":"screenshot"}]}"#, ids: [], pictureSize: nil)
        }
        #expect(throws: KumoroParseError.self) {
            try KumoroParser.parse(#"{"steps":[{"op":"screenshot"},{"op":"paste_screenshot"}]}"#, ids: [], pictureSize: size)
        }
        #expect(KumoroScreenshot.requestsCapture("No, no, no, take a new screenshot."))
        #expect(!KumoroScreenshot.requestsCapture("Don't take a screenshot"))
        #expect(KumoroScreenshot.isFollowUp("Yes."))
        #expect(KumoroScreenshot.isFollowUp("just the error section"))
        #expect(KumoroScreenshot.isFollowUp("the top half"))
        #expect(KumoroScreenshot.isFollowUp("in Text Edit"))
        #expect(KumoroScreenshot.isFollowUp("into Notes."))
        #expect(!KumoroScreenshot.isFollowUp("What is the weather in Tokyo?"))
        #expect(!KumoroScreenshot.isFollowUp("Take a new screenshot"))
        #expect(KumoroSession.allowedSwitch("Antigravity", goal: "attach it to anti gravity", scope: .display(1)))
        #expect(KumoroSession.allowedSwitch("TextEdit", goal: "paste into text edit", scope: .display(1)))
        #expect(!KumoroSession.allowedSwitch("Mail", goal: "attach it to notes", scope: .display(1)))
        // "in Excel" didn't let the model open "Microsoft Excel".
        #expect(KumoroSession.allowedSwitch("Microsoft Excel", goal: "Create an invoice template in Excel", scope: .display(1)))
        #expect(KumoroSession.allowedSwitch("Google Chrome", goal: "search for it in chrome", scope: .display(1)))
        #expect(!KumoroSession.allowedSwitch("Microsoft Word", goal: "Create an invoice template in Excel", scope: .display(1)))
        #expect(!KumoroSession.allowedSwitch("Microsoft Excel", goal: "draft a note", scope: .display(1)))
        #expect(!KumoroSession.allowedSwitch("Safari", goal: "save a far item", scope: .display(1)))
    }
}

extension KumoroSessionTests {
    @MainActor @Test func screenshotFollowUpCarriesTheOriginalRegion() async throws {
        let look = try screenshotLook()
        let planner = FakePlanner([
            "ask Which log?", "ask Is it the build 50 entry?",
            #"{"steps":[{"op":"screenshot","rect":[5,5,60,60]}],"next":"done"}"#,
            #"{"steps":[{"op":"screenshot","rect":[10,10,90,50]}],"next":"done"}"#
        ])
        let s = await makeSession(planner, actor: RecordingActor(), look: look)
        s.submit("Take a screenshot of the build 50 log")
        await waitUntil { s.goal == nil }
        #expect(s.reply == "Is it the build 50 entry?")
        s.submit("Yes.")
        await waitUntil { s.goal == nil }
        #expect(planner.turns.last?.notes.contains(where: { $0.contains("build 50 log") }) == true)
        let first = try #require(s.screenshot?.png)
        s.submit("No, no, no, take a new screenshot.")
        await waitUntil { s.goal == nil }
        #expect(s.screenshot != nil && s.screenshot?.png != first)
        s.pause()
        #expect(s.screenshot == nil)
        await s.end(reason: nil)
    }

    @MainActor @Test func screenshotRejectsUnrequestedOrUnsafeOperations() async throws {
        let look = try screenshotLook()
        let planner = FakePlanner([#"{"steps":[{"op":"screenshot"}],"next":"done"}"#])
        let s = await makeSession(planner, actor: RecordingActor(), look: look)
        s.submit("What is on the page?")
        await waitUntil { s.goal == nil }
        #expect(s.screenshot == nil && s.lastError != nil)
        await s.end(reason: nil)
        for step in [KumoroStep.key("cmd+v"), .key("return"), .open("Mail"), .type(nil, text: "hi", replace: false)] {
            #expect(!KumoroScreenshot.allows(step, goal: "attach this screenshot to Antigravity", scope: .display(1), pasted: false))
        }
        #expect(!KumoroScreenshot.allows(.pasteScreenshot, goal: "paste it", scope: .display(1), pasted: true))
        #expect(!KumoroScreenshot.allows(.open("Antigravity"), goal: "open Antigravity", scope: .window(1, app: "Safari", title: "" ), pasted: false))
    }
}

extension KumoroSessionTests {
    private func desktopFixture(focused: CGWindowID) -> KumoroDesktop {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let left = CGRect(x: -1920, y: -180, width: 1920, height: 1080)
        return .init(displays: [.init(id: 1, bounds: main), .init(id: 2, bounds: left)], windows: [
            .init(id: 1, pid: 41, app: "Notes", title: "Research", frame: main, display: 1),
            .init(id: 2, pid: 42, app: "Google Chrome", title: "Level Devil - Poki", frame: left, display: 2),
            .init(id: 3, pid: 42, app: "Google Chrome", title: "Mail", frame: main, display: 1)
        ], focused: focused)
    }

    @Test func desktopResolvesTitleAndDistinctDisplays() {
        let d = desktopFixture(focused: 1)
        #expect(d.candidates("bring Level Devil to the front").map(\.id) == [2])
        #expect(d.candidates("focus Chrome").count == 2)
        #expect(d.candidates("focus Chrome on the left screen").map(\.id) == [2])
        #expect(d.candidates("jump to the other screen").map(\.id) == [2])
        #expect(d.candidates("capture this game").isEmpty)
        #expect(KumoroDesktop.display(for: CGRect(x: -900, y: 0, width: 1000, height: 500), in: d.displays) == 2)
        #expect(!d.context(for: "Level Devil").contains("Mail"))
        #expect(KumoroScreenshot.continuedRequest("No, just the game area", pending: nil,
                                                    previousSource: "Take a screenshot of Level Devil").contains("Level Devil"))
    }

    @MainActor @Test func focusGameAcrossDisplaysAndReturnToNotes() async throws {
        let planner = FakePlanner([
            "ask [Should I continue with Notes only, or can you allow Chrome access or bring the Level Devil game window to the front yourself?]",
            "ask [What would you like me to do next? If it's the Level Devil screenshot, I can try bringing the game window to the front.]",
            #"{"steps":[{"op":"screenshot","rect":[50,20,450,300]}],"next":"continue"}"#,
            #"{"steps":[{"op":"paste_screenshot"}],"next":"continue"}"#,
            "done [The screenshot is in Notes.]"
        ])
        let actor = RecordingActor()
        var active: CGWindowID = 1
        let model = try screenshotLook()
        let s = await makeSession(planner, actor: actor, look: model)
        var raised: [CGWindowID] = []
        s.desktopSnapshot = { self.desktopFixture(focused: active) }
        s.raiseWindow = { window in active = window.id; raised.append(active); return true }
        s.anchorNow = {
            let w = self.desktopFixture(focused: active).windows[Int(active)-1]
            return .init(pid: w.pid, app: w.app, window: w.id, title: w.title, at: 0)
        }
        s.looker = { _, _ in
            var frame = model
            let w = self.desktopFixture(focused: active).windows[Int(active)-1]
            frame.app = w.app
            frame.anchor = .init(pid: w.pid, app: w.app, window: w.id, title: w.title, at: 0)
            return frame
        }
        s.inputState = { .init(pid: 41, app: "Notes", window: 1, focus: 9, focusRole: "AXTextArea", focusLabel: "Body", blocked: false) }
        s.submit("Take a screenshot of just the Level Devil game area and paste it into a note")
        await waitUntil { s.goal == nil || s.approval != nil }
        if s.approval != nil { s.approve() }
        await waitUntil { s.goal == nil }
        #expect(raised == [2, 1])
        #expect(s.screenshot?.source == "Google Chrome")
        #expect(actor.ran == [.pasteScreenshot])
        #expect(s.reply == "The screenshot is in Notes.")
        #expect(planner.turns.count == 5)
        await s.end(reason: nil)
    }

    @MainActor @Test func screenshotPolicyAndReplyFormatting() {
        let notes = KumoroGate.Context(app: "Notes", requestedNotesPaste: true)
        #expect(KumoroGate.check(.screenshot(nil), notes, permission: .askEveryTime) == .allow)
        #expect(KumoroGate.check(.pasteScreenshot, notes, permission: .pauseOnRisk) == .allow)
        if case .block = KumoroGate.check(.screenshot(nil), notes, permission: .observeOnly) {} else { Issue.record("Watch-only capture") }
        // Plain Delete is an ordinary edit now (owner asked for minimal pauses); ⌘⌫ still asks.
        if case .pause = KumoroGate.check(.key("cmd+delete"), notes, permission: .pauseOnRisk) {} else { Issue.record("Deletion needs approval") }
        #expect(KumoroDecision.plainReply("[Which tab should I use?]") == "Which tab should I use?")
        #expect(KumoroDecision.plainReply("[1, 2, 3]") == "[1, 2, 3]")
        #expect(KumoroDecision.requestsManualAction("Can you bring the Chrome window to the front?"))
        #expect(!KumoroDecision.requestsManualAction("Chrome is in front."))
    }
}
