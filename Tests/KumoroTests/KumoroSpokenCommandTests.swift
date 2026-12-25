import Foundation
import Testing
@testable import Kumoro

/// Short requests that run without a model.
let everydayCommands = [
    "take a screenshot", "close this tab", "copy that", "open notes", "paste", "select all", "undo", "redo", "open find", "copy image",
    "new tab", "next tab", "previous tab", "reopen closed tab", "reload page", "zoom in", "zoom out", "reset zoom", "address bar", "copy url",
    "go back", "go forward", "new window", "minimize window", "move file here"
]

@Suite struct KumoroSpokenCommandTests {
    @Test func onlyCompleteShortRequestsUseQuickSilence() {
        for text in everydayCommands {
            #expect(KumoroSpokenCommand.quick(text), Comment(rawValue: text))
        }
        for text in ["Open a new tab and search for pears", "Copy that into my calendar", "yes", "don't close the tab", "No"] {
            #expect(!KumoroSpokenCommand.quick(text))
        }
        #expect(!KumoroSpokenCommand.endpoint(stable: 0.2, silent: 0.02, quick: true, pause: 1))
        #expect(!KumoroSpokenCommand.endpoint(stable: 0.03, silent: 0.4, quick: true, pause: 1))
        #expect(!KumoroSpokenCommand.endpoint(stable: 0.4, silent: 0.4, quick: false, pause: 1))
        #expect(!KumoroSpokenCommand.endpoint(stable: 0.4, silent: nil, quick: true, pause: 1))
        #expect(KumoroSpokenCommand.endpoint(stable: 0.2, silent: 0.26, quick: true, pause: 1))
        #expect(KumoroSpokenCommand.endpoint(stable: 1.01, silent: nil, quick: false, pause: 1))
    }

    @Test func spokenApprovalsAreExact() {
        #expect(KumoroSpokenCommand.confirmation("Yes, please."))
        #expect(KumoroSpokenCommand.confirmation("go ahead!"))
        for utterance in ["yes but wait", "yes, don't send", "yes?", "yes no", "do it later", "yes 否"] {
            #expect(!KumoroSpokenCommand.confirmation(utterance))
        }
    }

    @Test func newShortcutsRespectAppAndPermission() {
        #expect(KumoroShortcuts.match("copy the selected image", app: "Preview", id: "com.apple.preview") == "cmd+c")
        #expect(KumoroShortcuts.match("move file here", app: "Finder", id: "com.apple.finder") == "cmd+opt+v")
        #expect(KumoroShortcuts.match("move file here", app: "Safari", id: "com.apple.Safari") == nil)
        #expect(KumoroShortcuts.match("move file here then upload", app: "Finder", id: "com.apple.finder") == nil)
        guard case .pause = KumoroGate.check(.key("cmd+opt+v"), .init(app: "Finder"), permission: .pauseOnRisk) else {
            Issue.record("Moving clipboard files should require approval")
            return
        }
    }

    @Test func findsWholeLiteralTextOnly() throws {
        let query = try #require(KumoroScrollQuery.parse("Keep scrolling up until you find “Order 123”."))
        #expect(query.direction == "up")
        #expect(query.matches("[text] ORDER   123."))
        #expect(!query.matches("Order 1234"))
        #expect(!query.matches("preorder 123"))
        #expect(KumoroScrollQuery.parse("Scroll until you see C++")?.matches("Study C++") == true)
        for text in ["scroll", "how do I scroll until you find X", "scroll until you see X and press submit", "scroll until you find X, then click", "scroll until you find !"] {
            #expect(KumoroScrollQuery.parse(text) == nil)
        }
    }
}

extension KumoroSessionTests {
    @MainActor @Test func exactSearchStopsOnTargetWithoutSendingScreensToModel() async {
        let planner = FakePlanner([]), actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = true
        s.keyboardTarget = { .init(pid: 101, app: "Safari", bundle: "com.apple.Safari", window: 7, scope: $0) }
        var labels = ["Order 1234", "Order 124", "Order 123"]
        s.looker = { _, picture in
            #expect(!picture)
            return fakeLook([("e1", labels.isEmpty ? "Unexpected" : labels.removeFirst(), "text")])
        }
        s.heardFinal("Keep scrolling until you find Order 123")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.count == 2)
        #expect(actor.ran.allSatisfy { $0.kindName == "scroll" })
        #expect(s.lastTrace?.verified == true && s.callsThisSession == 0 && planner.turns.isEmpty)
        #expect(s.marks.count == 1)
        await s.end(reason: nil)
    }

    @MainActor @Test func scrollStopsOnRepeatedPage() async {
        let planner = FakePlanner([]), actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = true
        s.keyboardTarget = { .init(pid: 101, app: "Safari", bundle: "com.apple.Safari", window: 7, scope: $0) }
        s.submit("Scroll up until you find Order 432")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.count == 3 && s.lastError != nil)
        #expect(s.lastTrace?.verified == false && planner.turns.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func spokenStopCutsOffApprovalImmediately() async {
        let planner = FakePlanner([]), actor = RecordingActor()
        let s = await makeSession(planner, actor: actor)
        s.preferShortcuts = true
        s.keyboardTarget = { .init(pid: 101, app: "Safari", bundle: "com.apple.Safari", window: 7, scope: $0) }
        s.heardFinal("quit this app")
        await waitUntil { s.approval != nil }
        s.heardPartial("Yes")
        s.heardFinal("Yes, but wait")
        #expect(s.approval != nil && actor.ran.isEmpty)
        s.heardPartial("Stop")
        #expect(s.goal == nil && s.approval == nil && actor.ran.isEmpty)
        s.heardFinal("quit this app")
        await waitUntil { s.approval != nil }
        s.heardFinal("No")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty)
        s.heardFinal("quit this app")
        await waitUntil { s.approval != nil }
        s.heardFinal("Yes")
        await waitUntil { s.goal == nil }
        #expect(actor.ran == [.key("cmd+q")] && planner.turns.isEmpty)
        await s.end(reason: nil)
    }
}
