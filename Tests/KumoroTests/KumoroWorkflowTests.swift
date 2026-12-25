import AppKit
import Foundation
import Testing
@testable import Kumoro

/// Everyday file, search and document requests, handled on the Mac.
/// Exercises real parsers, local command execution on temp folders, safety gates, and clarification/resume paths.
@Suite struct KumoroWorkflowTests {
    @MainActor @Test func crossPlatformAppAliasesResolve() {
        #expect(KumoroShortcuts.resolveApplication("open notepad") != .unmatched)
        #expect(KumoroShortcuts.resolveApplication("open file explorer") != .unmatched)
        #expect(KumoroShortcuts.resolveApplication("open explorer") != .unmatched)
        #expect(KumoroShortcuts.resolveApplication("open excel") != .unmatched)
        #expect(KumoroShortcuts.resolveApplication("open powerpoint") != .unmatched)
        #expect(KumoroShortcuts.resolveApplication("open word") != .unmatched)
    }

    @Test func desktopFolderCreationParsesAndExecutesSafely() throws {
        let cmd = KumoroFinderCommand.parse("Create a folder named Reading List on the Desktop.")
        #expect(cmd != nil)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        if let cmd {
            let msg = try cmd.perform(in: tmp)
            #expect(msg.contains("Reading List"))
            var isDir: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("Reading List").path, isDirectory: &isDir) && isDir.boolValue)
            // Refuses duplicate collision
            #expect(throws: Error.self) { _ = try cmd.perform(in: tmp) }
        }
        // Rejects traversal
        #expect(KumoroFinderCommand.parse("Create a folder named ../escape on the Desktop.") == nil)
    }

    @Test func percentageCalculationWorksInCalculatorAndLauncher() {
        let calc = KumoroCalculatorCommand.parse("Open Calculator and calculate 12% of 4500.")
        #expect(calc?.expected == "540")
        let calcWords = KumoroCalculatorCommand.parse("calculate 12 percent of 4,500")
        #expect(calcWords?.expected == "540")
        let calcDec = KumoroCalculatorCommand.parse("Open Calculator and calculate 12.5% of 400")
        #expect(calcDec?.expected == "50")
        let calcDiv = KumoroCalculatorCommand.parse("Open Calculator and calculate 100 divided by 4")
        #expect(calcDiv?.expected == "25")
        #expect(KumoroCalculatorCommand.parse("Open Calculator and calculate 100 divided by 0") == nil)
        #expect(KumoroLauncherIndex.evaluateSimpleMath("12% of 4500.") == "540")
        #expect(KumoroLauncherIndex.evaluateSimpleMath("12 percent of 4,500") == "540")
    }

    @Test func safeWebAndYouTubeSearchUrls() {
        let chrome = KumoroWebSearchCommand.parse("Open Chrome and search for the best hiking trails.")
        #expect(chrome?.browser == .chrome)
        #expect(chrome?.url.scheme == "https")
        #expect(chrome?.url.host == "www.google.com")
        #expect(chrome?.url.absoluteString.contains("best+hiking+trails") == true || chrome?.url.absoluteString.contains("best%20hiking%20trails") == true)

        let yt = KumoroWebSearchCommand.parse("Open YouTube and find a simple guitar lesson.")
        #expect(yt?.url.host == "www.youtube.com")
        #expect(yt?.url.path == "/results")

        let fx = KumoroWebSearchCommand.parse("Open a browser and search for the weather in Lisbon tomorrow.")
        #expect(fx?.url.host == "www.google.com")

        // Rejects secrets
        #expect(KumoroWebSearchCommand.parse("Open Chrome and search for password=hunter2") == nil)
    }

    @Test func finderSortCommandParsesWhitelistedFoldersAndColumns() {
        let cmd = KumoroFinderCommand.parse("Open Finder and sort Downloads by date.")
        #expect(cmd != nil)
        #expect(cmd?.operation == .sort(folder: .downloads, by: .dateModified))
        #expect(KumoroFinderCommand.parse("Open Finder and sort /etc by date") == nil)
    }

    @Test func nestedSubfolderCreationCreatesAllChildrenAndVerifies() throws {
        let cmd = KumoroFinderCommand.parse("Create a folder with three subfolders: Photos, Notes, and Music.")
        #expect(cmd != nil)
        let desktopCmd = KumoroFinderCommand.parse("Create a folder named Media on the Desktop with subfolders: Photos, Notes, and Music.")
        #expect(desktopCmd?.baseFolder == .desktop)
        #expect(desktopCmd?.operation == .createWithSubfolders(parent: "Media", children: ["Photos", "Notes", "Music"]))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        if let cmd {
            _ = try cmd.perform(in: tmp)
            let names = try Set(FileManager.default.contentsOfDirectory(atPath: tmp.path))
            if let parent = names.first {
                let kids = try Set(FileManager.default.contentsOfDirectory(atPath: tmp.appendingPathComponent(parent).path))
                #expect(kids == ["Photos", "Notes", "Music"])
            } else {
                Issue.record("Expected parent folder to be created")
            }
        }
    }

    @Test func approvalGateStopsBeforeSubmitOrSensitiveEntry() {
        let target = KumoroTarget.element("e1")
        let submit = KumoroGate.check(.click(target, button: "left", count: 1), .init(label: "Submit", role: "button", app: "Google Chrome"), permission: .pauseOnRisk)
        if case .pause = submit {} else { Issue.record("Expected pause before Submit, got \(submit)") }

        let agree = KumoroGate.check(.click(target, button: "left", count: 1), .init(label: "Accept terms and create account", role: "button", app: "Google Chrome"), permission: .pauseOnRisk)
        if case .pause = agree {} else { Issue.record("Expected pause before accepting terms / creating account, got \(agree)") }

        let secret = KumoroGate.check(.type(nil, text: "abc", replace: false), .init(label: "Password", role: "secure text field", app: "Google Chrome"), permission: .pauseOnRisk)
        if case .block = secret {} else { Issue.record("Expected block on secure text field, got \(secret)") }
    }

    @Test func fileAuditAnalyzes50MixedFilesDetectsDuplicatesWithoutDeleting() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("kumoro-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Create 50 mixed files with 2 exact duplicate pairs
        for i in 0..<10 { try Data("img-\(i)".utf8).write(to: root.appendingPathComponent("photo_\(i).jpg")) }
        for i in 0..<10 { try Data("doc-\(i)".utf8).write(to: root.appendingPathComponent("report_\(i).pdf")) }
        for i in 0..<8  { try Data("a,b\n\(i),2".utf8).write(to: root.appendingPathComponent("sheet_\(i).csv")) }
        for i in 0..<6  { try Data("deck-\(i)".utf8).write(to: root.appendingPathComponent("slides_\(i).pptx")) }
        for i in 0..<6  { try Data("vid-\(i)".utf8).write(to: root.appendingPathComponent("clip_\(i).mp4")) }
        for i in 0..<4  { try Data("print(\(i))".utf8).write(to: root.appendingPathComponent("script_\(i).py")) }
        for i in 0..<4  { try Data("zip-\(i)".utf8).write(to: root.appendingPathComponent("archive_\(i).zip")) }
        // 2 exact duplicates (total = 50)
        try Data("doc-0".utf8).write(to: root.appendingPathComponent("report_0_copy.pdf"))
        try Data("img-0".utf8).write(to: root.appendingPathComponent("photo_0_dup.jpg"))

        let beforeCount = try fm.contentsOfDirectory(atPath: root.path).count
        #expect(beforeCount == 50)

        let report = try KumoroFileAudit.analyze(folder: root)
        #expect(report.totalFiles == 50)
        #expect(report.categories["Images"] == 11)
        #expect(report.categories["Documents"] == 11)
        #expect(report.categories["Spreadsheets"] == 8)
        #expect(report.categories["Presentations"] == 6)
        #expect(report.categories["Videos"] == 6)
        #expect(report.categories["Code"] == 4)
        #expect(report.categories["Archives"] == 4)
        #expect(report.duplicates.count == 2)
        #expect(!report.proposedFolders.isEmpty)

        let rendered = report.summary
        #expect(rendered.contains("No files were moved or deleted"))

        // Guarantee zero deletion or mutation
        let afterCount = try fm.contentsOfDirectory(atPath: root.path).count
        #expect(afterCount == 50)

        // Cycle 2: empty placeholders are not flagged as duplicates, and symlinks are skipped safely.
        try Data().write(to: root.appendingPathComponent("empty_a.txt"))
        try Data().write(to: root.appendingPathComponent("empty_b.txt"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("outside_link").path, withDestinationPath: "/etc/hosts")
        let report2 = try KumoroFileAudit.analyze(folder: root)
        #expect(report2.duplicates.count == 2)
        #expect(report2.skippedSymlinks == 1)
    }

    @Test func clarificationDetectorCatchesUnderspecifiedPromptsWithoutFalsePositives() {
        #expect(KumoroClarification.question(for: "send an email") != nil)
        #expect(KumoroClarification.question(for: "create a folder") != nil)
        #expect(KumoroClarification.question(for: "book a flight") != nil)
        #expect(KumoroClarification.question(for: "delete the files") != nil)
        // Fully specified prompts must NOT be blocked
        #expect(KumoroClarification.question(for: "Create a folder named Reading List on the Desktop.") == nil)
        #expect(KumoroClarification.question(for: "Open Calculator and calculate 12% of 4500.") == nil)
        #expect(KumoroClarification.question(for: "Open Chrome and search for the best hiking trails.") == nil)
    }

    @Test func progressSummaryCapturesCompletedPendingAndNextStep() {
        let log = [
            KumoroLogLine(kind: .user, text: "Build quarterly deck"),
            KumoroLogLine(kind: .step, text: "Opened Chrome"),
            KumoroLogLine(kind: .result, text: "Gathered 5 market metrics"),
            KumoroLogLine(kind: .result, text: "Created spreadsheet"),
            KumoroLogLine(kind: .warning, text: "Paused halfway by user")
        ]
        let summary = KumoroProgressSummary.format(goal: "Build quarterly deck", phase: .paused, log: log, pendingApproval: nil)
        #expect(summary.contains("Build quarterly deck"))
        #expect(summary.contains("Paused"))
        #expect(summary.contains("Gathered 5 market metrics"))
        #expect(summary.contains("Created spreadsheet"))
        #expect(summary.contains("Resume"))
        #expect(KumoroProgressSummary.isRequest("summarize progress"))
        #expect(KumoroProgressSummary.isRequest("what have you done so far?"))
    }

    @Test func isCorrectionCatchesMidFlightSteering() {
        #expect(KumoroSession.isCorrection("Change the currency to INR and add a Tax column, without deleting Laptop or Mouse."))
        #expect(KumoroSession.isCorrection("Change of plan: also include the Priority value Urgent in the note and save it."))
        #expect(KumoroSession.isCorrection("Make sure Backup is included."))
        #expect(KumoroSession.isCorrection("Add a rollback check."))
        #expect(KumoroSession.isCorrection("Don't forget the changelog."))
        #expect(KumoroSession.isCorrection("And also update the footer."))
        #expect(!KumoroSession.isCorrection("Open Safari and check the weather."))
    }

    @Test func browserTabsParsingAndSummary() {
        #expect(KumoroBrowserTabs.isRequest("Summarize all open browser tabs into one structured summary."))
        #expect(KumoroBrowserTabs.isRequest("Consolidate all 20 browser tabs into one structured document summary."))
        #expect(!KumoroBrowserTabs.isRequest("Open Safari and search for Swift tutorials."))

        let html = "<!doctype html><html><head><style>body{color:red}</style><script>alert(1)</script></head><body><p>Key &amp; code: <b>AURORA-101</b></p></body></html>"
        let plain = KumoroBrowserTabs.extractPlainText(fromHTML: html)
        #expect(plain == "Key & code: AURORA-101")

        let tabs = [
            KumoroBrowserTabs.TabInfo(title: "Research 1", url: "file:///tmp/tab-1.html", snippet: plain),
            KumoroBrowserTabs.TabInfo(title: "Docs", url: "https://example.com/docs", snippet: nil)
        ]
        let summary = KumoroBrowserTabs.formatSummary(tabs)
        #expect(summary.contains("2 browser tabs"))
        #expect(summary.contains("1. Research 1 — Key & code: AURORA-101"))
        #expect(summary.contains("2. Docs (https://example.com/docs)"))
    }
}
