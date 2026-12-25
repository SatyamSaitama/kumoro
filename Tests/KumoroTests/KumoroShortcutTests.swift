import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroShortcutTests {
    @Test func exactCommandsRespectFrontAppAndDoNotMatchQuestionsOrLongerRequests() {
        func safari(_ text: String) -> String? { KumoroShortcuts.match(text, app: "Safari", id: "com.apple.Safari") }
        #expect(safari("Please open a new tab in Safari.") == "cmd+t")
        #expect(safari("switch to the second tab") == "cmd+2")
        #expect(safari("Copy the current URL") == "cmd+l, cmd+c")
        #expect(safari("open a new tab in Chrome") == nil)
        #expect(safari("How do I open a new tab?") == nil)
        #expect(safari("Open a new tab and search for trains") == nil)
        #expect(safari("don't open a new tab") == nil)
        #expect(safari("open command palette") == nil)
        #expect(safari("switch to Preview") == nil)
        #expect(KumoroShortcuts.match("Open Downloads", app: "Finder", id: "com.apple.finder") == "cmd+opt+l")
        #expect(KumoroShortcuts.match("Open Downloads", app: "Google Chrome", id: "com.google.Chrome") == "cmd+shift+j")
        #expect(KumoroShortcuts.match("open command palette", app: "Code", id: "com.microsoft.VSCode") == "cmd+shift+p")
        #expect(KumoroShortcuts.match("find previous", app: "Finder", id: "com.apple.finder") == nil)
    }

    @MainActor @Test func allBindingsHaveRealKeyCodes() throws {
        let ids = ["com.apple.finder", "com.apple.safari", "com.google.chrome", "org.mozilla.firefox",
                   "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.apple.mail", "com.apple.notes",
                   "com.apple.textedit", "com.apple.preview", "com.apple.terminal", "com.tinyspeck.slackmacgap"]
        for binding in KumoroShortcuts.common + ids.flatMap(KumoroShortcuts.bindings) {
            for chord in try #require(KumoroKeys.parse(binding.keys)) {
                let key = try #require(chord.components(separatedBy: "+").last)
                #expect(ScreenDriver.keyCode(key) != nil)
            }
        }
    }

    @Test func modifierAliasesRepeatsAndSequencesGoThroughTheSameGate() {
        #expect(KumoroKeys.parse("⌘L,command+c") == ["cmd+l", "cmd+c"])
        #expect(KumoroKeys.parse("tab*2, CMD+,") == ["tab", "tab", "cmd+comma"])
        #expect(KumoroKeys.parse("down*51") == nil)
        #expect(KumoroKeys.parse("tab,,return") == nil)
        for combo in ["⌘↩", "shift+command+d", "tab,control+kp_enter*2", "meta+backspace", "command+q", "option+cmd+delete"] {
            guard case .pause = KumoroGate.check(.key(combo), .init(app: "Mail"), permission: .pauseOnRisk) else {
                Issue.record("Missed approval for \(combo)")
                continue
            }
        }
        #expect(KumoroGate.check(.key("cmd+shift+d"), .init(app: "Finder"), permission: .pauseOnRisk) == .allow)
        guard case .block = KumoroGate.check(.key("cmd+c"), .init(role: "secure text field"), permission: .pauseOnRisk) else {
            Issue.record("A secure field accepted a shortcut"); return
        }
    }

    @Test func commandsDoNotInterpolateProseOrShellInput() {
        #expect(KumoroCommand.match("Run git status") == .status)
        #expect(KumoroCommand.match("What branch am I on?") == .branch)
        #expect(KumoroCommand.match("show me disk space") == .disk)
        for input in ["git status && git push", "pwd; date", "ls /", "git log -5\nls", "please type git status", "show disk space and close Safari"] {
            #expect(KumoroCommand.match(input) == nil)
        }
    }

    @Test func realLocalCommandsUseOnlySelectedFolder() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("File with spaces"))
        #expect(try await KumoroCommand.files.run(in: folder) == "File with spaces")
        await #expect(throws: ToolError.self) { try await KumoroCommand.status.run(in: nil) }
        let initResult = try await ToolBroker.runProgram("/usr/bin/git", arguments: ["init", "-b", "fixture"],
                                                       environment: ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"], in: folder, timeout: 5)
        try #require(initResult.hasPrefix("[exit 0]"))
        #expect(try await KumoroCommand.branch.run(in: folder) == "fixture")
        let status = try await KumoroCommand.status.run(in: folder)
        #expect(status.contains("File with spaces"))
        #expect(!fm.fileExists(atPath: folder.appendingPathComponent(".git/index").path))
        let config = folder.appendingPathComponent(".git/config")
        let old = try String(contentsOf: config, encoding: .utf8)
        try (old + "\n[filter \"sample\"]\n    clean = cat\n").write(to: config, atomically: true, encoding: .utf8)
        await #expect(throws: ToolError.self) { try await KumoroCommand.status.run(in: folder) }
        let start = ProcessInfo.processInfo.systemUptime
        let version = try await KumoroCommand.version.run(in: nil)
        print("Local sw_vers took \(Int((ProcessInfo.processInfo.systemUptime - start) * 1000)) ms")
        #expect(version.contains("ProductVersion"))
    }
}

extension KumoroSessionTests {
    @MainActor private func shortcutSession(_ p: FakePlanner, _ actor: RecordingActor) async -> KumoroSession {
        let s = await makeSession(p, actor: actor)
        s.preferShortcuts = true
        s.keyboardTarget = { KumoroKeyboardTarget(pid: 101, app: "Safari", bundle: "com.apple.Safari", window: 7, scope: $0) }
        return s
    }

    @MainActor @Test func shortcutSkipsPlannerLookAndModelQuota() async {
        let p = FakePlanner([]), actor = RecordingActor()
        let s = await shortcutSession(p, actor)
        await s.end(reason: nil)
        s.makePlanner = { _ in Issue.record("Unexpected planner construction"); return nil }
        await s.start(scope: .display(1), voice: false)
        #expect(s.isActive)
        s.looker = { _, _ in Issue.record("Unexpected screen read"); return fakeLook() }
        s.submit("Open a new tab")
        await waitUntil { s.goal == nil }
        #expect(actor.ran == [.key("cmd+t")])
        #expect(s.callsThisSession == 0 && p.goals.isEmpty && p.turns.isEmpty)
        #expect(s.log.last?.text.contains("cmd+t") == true)
        s.submit("show system uptime")
        await waitUntil { s.goal == nil }
        #expect(s.reply?.contains("up") == true && p.goals.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func shortcutWaitsForFinalSpeechAndRechecksTargetAfterApproval() async throws {
        let p = FakePlanner([]), actor = RecordingActor()
        let s = await shortcutSession(p, actor)
        s.permission = .askEveryTime
        s.heardPartial("open a new tab")
        await waitUntil { s.goal != nil }
        #expect(s.approval == nil && actor.ran.isEmpty)
        s.heardFinal("Open a new tab.")
        await waitUntil { s.approval != nil }
        #expect(s.approval?.step == .key("cmd+t"))
        s.keyboardTarget = { KumoroKeyboardTarget(pid: 101, app: "Safari", bundle: "com.apple.Safari", window: 8, scope: $0) }
        s.approve()
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty && p.goals.isEmpty)
        s.submit("close tab")
        await waitUntil { s.approval != nil }
        s.decline()
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty && p.goals.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func observationTeachingAndDisabledPreferenceNeverTakeShortcuts() async {
        let p = FakePlanner([]), actor = RecordingActor()
        let s = await shortcutSession(p, actor)
        s.permission = .observeOnly
        s.submit("open new tab")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty && p.goals.isEmpty)
        s.permission = .pauseOnRisk
        s.mode = .teach
        s.submit("open new tab")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty && p.goals.count == 1)
        s.mode = .act
        s.preferShortcuts = false
        s.submit("open new tab")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty && p.goals.count == 2)
        s.preferShortcuts = true
        s.submit("Open a new tab and check the title")
        await waitUntil { s.goal == nil }
        #expect(p.turns.last?.notes.joined().contains("new tab=cmd+t") == true)
        await s.end(reason: nil)
    }
}

extension KumoroSessionTests {
    @MainActor @Test func namedCommandsRequireApprovalAndNeverFallThroughToModel() async {
        let planner = FakePlanner([]), actor = RecordingActor()
        let s = await shortcutSession(planner, actor)
        let function = SavedFunction(name: "Fixture", description: "", command: "printf 'local fixture'")
        s.savedFunctions = { [function] }
        s.submit("Run saved Fixture")
        await waitUntil { s.approval != nil }
        #expect(s.approval?.label == function.command)
        s.decline()
        await waitUntil { s.goal == nil }
        #expect(s.reply == nil)
        s.submit("Run shortcut Test workflow")
        await waitUntil { s.approval != nil }
        #expect(s.approval?.reason.contains("Test workflow") == true)
        s.decline()
        await waitUntil { s.goal == nil }
        s.submit("Run saved missing")
        await waitUntil { s.goal == nil }
        #expect(s.lastError != nil && s.approval == nil)
        #expect(actor.ran.isEmpty && planner.goals.isEmpty && s.callsThisSession == 0)
        await s.end(reason: nil)
    }

    @MainActor @Test func spokenAndSymbolicCommandsMapToKnownBindingsOnly() {
        func hit(_ s: String) -> String? { KumoroShortcuts.match(s, app: "Safari", id: "com.apple.Safari") }
        #expect(hit("press command T") == "cmd+t")
        #expect(hit("press ⌘L") == "cmd+l")
        #expect(hit("press shift command T") == "cmd+shift+t")
        #expect(hit("press command return") == nil)
        #expect(hit("press a") == nil)
        #expect(KumoroShortcuts.application(for: "open Safari and search for pets") == nil)
        #expect(KumoroShortcuts.application(for: "open /tmp/Example.app") == nil)
    }
}

@Suite struct KumoroFieldCommandTests {
    @Test func exactFieldEditsPreserveValueAndStopCondition() {
        #expect(KumoroFieldCommand.parse("Enter Lyon in City without submitting") == .init(label: "City", value: "Lyon"))
        #expect(KumoroFieldCommand.parse("Set City to New Delhi without submitting.") == .init(label: "City", value: "New Delhi"))
        for request in ["Enter Lyon in City and submit", "Enter Lyon in City and State without submitting",
                        "Enter Lyon then Mumbai in City without submitting", "Enter Lyon in City in Shipping without submitting", "How do I enter Lyon in City without submitting?",
                        "Enter Lyon in City without submitting and open Chrome"] {
            #expect(KumoroFieldCommand.parse(request) == nil)
        }
    }
}

@Suite struct KumoroLocalActionTests {
    @Test func calculatorUsesBoundedExactArithmetic() throws {
        let task = try #require(KumoroCalculatorCommand.parse("In Calculator, calculate 1234 times 56."))
        #expect(task.expected == "69104")
        #expect(task.represented(in: ["69,104"]))
        #expect(!task.represented(in: ["169104"]))
        #expect(KumoroKeys.parse(task.keys)?.last == "return")
        #expect(KumoroCalculatorCommand.parse("In Calculator multiply 321 by 45 and close it") == nil)
    }

    @Test func noteAppendPreservesExistingLineBreaks() throws {
        let command = try #require(KumoroNoteCommand.parse("In the TextEdit document note-Trial.txt, add a new last line that says milk 427, then save it."))
        #expect(command.filename == "note-Trial.txt")
        #expect(command.insertion(after: "Shopping list\neggs\n") == "milk 427\n")
        #expect(command.insertion(after: "Shopping list") == "\nmilk 427\n")
        #expect(KumoroNoteCommand.parse("Append milk and save and send the file") == nil)
    }

    @Test func finderOperationsStayInFolderAndRejectCollisions() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let command = try #require(KumoroFinderCommand.parse("In the Finder window Trial, create a new folder named reports 427."))
        #expect(command.window == "Trial")
        #expect(command.operation == .create("reports 427"))
        _ = try command.perform(in: folder)
        #expect(fm.fileExists(atPath: folder.appendingPathComponent("reports 427").path))
        #expect(throws: ToolError.self) { try command.perform(in: folder) }
        #expect(KumoroFinderCommand.parse("create folder ../outside") == nil)
        #expect(KumoroFinderCommand.parse("create folder Reports and delete files") == nil)
        try Data("original".utf8).write(to: folder.appendingPathComponent("draft.txt"))
        let rename = try #require(KumoroFinderCommand.parse("Rename draft.txt to final.txt"))
        _ = try rename.perform(in: folder)
        #expect(try String(contentsOf: folder.appendingPathComponent("final.txt"), encoding: .utf8) == "original")
        let move = try #require(KumoroFinderCommand.parse("Move final.txt into the reports 427 folder"))
        _ = try move.perform(in: folder)
        #expect(fm.fileExists(atPath: folder.appendingPathComponent("reports 427/final.txt").path))
    }
}

@Suite struct KumoroTransferCommandTests {
    @Test func onlyOneBoundLabelCanBeTransferred() throws {
        let command = try #require(KumoroTransferCommand.parse("Copy the booking code from the TextEdit document trip-notes.txt into the Booking code field of the order page in Chrome, then press Send."))
        #expect(command.filename == "trip-notes.txt")
        #expect(command.browser == "com.google.Chrome")
        #expect(command.field == "Booking code" && command.button == "Send")
        #expect(command.value(in: "Booking code: QX-1234\nOther: 9") == "QX-1234")
        #expect(command.value(in: "Booking code: A\nBooking code: B") == nil)
        #expect(command.matches("Order Run - Google Chrome"))
        #expect(!command.matches("Inbox - Google Chrome"))
        #expect(KumoroTransferCommand.parse("Copy the booking code from the TextEdit document trip-notes.txt into the Booking code field of the order page in Chrome, then press Send and delete the file.") == nil)
    }
}

@Suite struct KumoroFilterCommandTests {
    @Test func filterAndOpenUsesOneMatchingResultLabel() throws {
        let command = try #require(KumoroFilterCommand.parse("On the Lab Trial page, Filter by project code P427 and open the matching result."))
        #expect(command.page == "Lab Trial")
        #expect(command.field == "project code" && command.value == "P427")
        #expect(command.resultLabel == "Open P427")
        #expect(KumoroFilterCommand.parse("Filter by project code P427 and open the matching result then delete it") == nil)
    }
}

@Suite struct KumoroToggleCommandTests {
    @Test func parsesStatesInsteadOfBlindToggles() throws {
        let command = try #require(KumoroToggleCommand.parse("On the Lab Trial page, Turn on compact layout and leave sound off."))
        #expect(command.page == "Lab Trial")
        #expect(command.changes == [.init(label: "compact layout", enabled: true), .init(label: "sound", enabled: false)])
        #expect(KumoroToggleCommand.parse("Enable compact layout and disable compact layout") == nil)
        #expect(KumoroToggleCommand.parse("Toggle sound") == nil)
    }
}
