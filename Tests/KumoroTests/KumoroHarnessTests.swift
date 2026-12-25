import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroHarnessTests {
    @Test func linesAcceptTrailingProseAfterDoneAndHarmlessContinueNote() throws {
        let d1 = try KumoroLines.parse("c e1\ndone\nClicked the matching button.", ids: ["e1"], final: true)
        #expect(d1.steps.count == 1 && d1.next == .done && d1.reply == "Clicked the matching button.")

        let d2 = try KumoroLines.parse("c e1\ncontinue to inspect updated results", ids: ["e1"], final: true)
        #expect(d2.steps.count == 1 && d2.next == .continue && d2.reply == nil)

        // Safety: never execute or accept action lines or JSON after a closing line.
        #expect(throws: KumoroParseError.self) {
            try KumoroLines.parse("done\nc e1", ids: ["e1"], final: true)
        }
        #expect(throws: KumoroParseError.self) {
            try KumoroLines.parse("continue\nc e1", ids: ["e1"], final: true)
        }
        #expect(throws: KumoroParseError.self) {
            try KumoroLines.parse("continue c e1", ids: ["e1"], final: true)
        }
        #expect(throws: KumoroParseError.self) {
            try KumoroLines.parse("ask", ids: ["e1"], final: true)
        }
        #expect(throws: KumoroParseError.self) {
            try KumoroLines.parse("ask\nc e1", ids: ["e1"], final: true)
        }
        let d3 = try KumoroLines.parse("ask\nWhich tab should I close?", ids: ["e1"], final: true)
        #expect(d3.next == .ask && d3.reply == "Which tab should I close?")
        let d4 = try KumoroLines.parse("ask Which account?\n1. Work\n2. Personal", ids: ["e1"], final: true)
        #expect(d4.next == .ask && d4.reply == "Which account? 1. Work 2. Personal")
        let d5 = try KumoroLines.parse("continue\nChecking the updated page.", ids: ["e1"], final: true)
        #expect(d5.next == .continue && d5.reply == nil)
    }

    @Test func claudeArgumentsUseLowEffortAndKeepSafetyFlags() {
        let args = ClaudeHeadlessPlanner.arguments(model: "haiku")
        #expect(args.contains("--effort"))
        let i = args.firstIndex(of: "--effort")!
        #expect(args[i + 1] == "low")
        #expect(args.contains("--no-session-persistence") && args.contains("--strict-mcp-config"))
    }

    @Test func workingMemoryExtractsValuesAndRedactsSecrets() {
        var mem = KumoroWorkingMemory(limit: 4)
        let textEdit = KumoroLook(
            viewport: .init(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), pictureSize: CGSize(width: 1000, height: 800)),
            elements: [
                .init(id: "e1", text: "Booking code: QX-55219\nPassword: hunter2\nCard: 4111 1111 1111 1111\nAPI key: sk-live-1234567890abcdef", rect: .zero, role: "AXTextArea"),
                .init(id: "e2", text: "Secret code: 999999", rect: .zero, role: "AXSecureTextField"),
                .init(id: "e3", text: "Reference ID: TR-442", rect: .zero, role: "AXStaticText"),
            ],
            jpeg: nil,
            app: "TextEdit",
            window: "order.txt"
        )
        mem.observe(textEdit)
        let note = mem.note(excluding: "Google Chrome") ?? ""
        #expect(note.contains("Booking code: QX-55219"))
        #expect(note.contains("Reference ID: TR-442"))
        #expect(!note.contains("hunter2"))
        #expect(!note.contains("4111"))
        #expect(!note.contains("sk-live"))
        #expect(!note.contains("999999"))
        // Excluded when still in the same app.
        #expect(mem.note(excluding: "TextEdit") == nil)
    }

    @Test func sameFormatMarkerKeepsCompactLineMode() {
        let turn = KumoroTurn(goal: "Click Submit", revision: 1, screenText: "e1 button Submit", recent: [], results: [], notes: [KumoroLines.sameFormat])
        let prompt = KumoroPrompt.text(turn)
        #expect(prompt.hasPrefix(KumoroLines.sameFormat))
        #expect(!prompt.contains("\"op\":\"type\""))
        #expect(!prompt.contains("Reply with ONE JSON object"))
    }

    @Test func multiDisplayScopeChecksAllActiveDisplays() {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let onPrimary = CGRect(x: primary.frame.minX + 40, y: 80, width: 800, height: 600)
        #expect(KumoroViewport.onAnyDisplay(onPrimary, screens: screens))
        let offscreen = CGRect(x: 99999, y: 99999, width: 400, height: 300)
        #expect(!KumoroViewport.onAnyDisplay(offscreen, screens: screens))
    }

    @Test func findFieldDetectionMatchesBrowserFindBarsOnly() {
        #expect(KumoroInputGuard.isFindField(role: "AXTextField", label: "Find"))
        #expect(KumoroInputGuard.isFindField(role: "AXSearchField", label: "Find in page"))
        #expect(!KumoroInputGuard.isFindField(role: "AXTextField", label: "Email"))
        #expect(!KumoroInputGuard.isFindField(role: "AXSecureTextField", label: "Find"))
    }

    @Test func withoutPreambleHandlesBlankSeparatorLinesOnlyUpToThreeSentences() {
        let ok = "First line.\nSecond line.\nThird line.\n\nc e1\ncontinue"
        #expect(KumoroLines.withoutPreamble(ok) == "c e1\ncontinue")
        let tooLong = "One.\nTwo.\nThree.\nFour.\n\nc e1\ncontinue"
        #expect(KumoroLines.withoutPreamble(tooLong) == nil)
        let bulletDone = "All fields filled:\n\n- Name: Ada\n- Role: Lead\n- Dept: Design\n- Notes: Ready\n\ndone Form filled."
        #expect(KumoroLines.withoutPreamble(bulletDone) == "done Form filled.")
        #expect(KumoroLines.instructions.contains("End EVERY reply"))
        #expect(KumoroLines.instructions.contains("Never mix formats"))
        #expect(KumoroLines.holdGuidance.contains("live HUD"))
    }

    @Test func chromiumBundleDetectionTargetsBrowsersOnly() {
        #expect(ScreenControls.isChromiumBundle("com.google.Chrome"))
        #expect(ScreenControls.isChromiumBundle("com.microsoft.edgemac"))
        #expect(ScreenControls.isChromiumBundle("com.brave.Browser"))
        #expect(ScreenControls.isChromiumBundle("company.thebrowser.Browser"))
        #expect(!ScreenControls.isChromiumBundle("com.apple.finder"))
        #expect(!ScreenControls.isChromiumBundle("com.apple.Safari"))
        #expect(!ScreenControls.isChromiumBundle(nil))
    }

    @Test func linesSkipBlankSeparatorsAndLeadingIndentSafely() throws {
        let d = try KumoroLines.parse("  c e1\n\n  \ncontinue", ids: ["e1"], final: true)
        #expect(d.steps == [.click(.element("e1"), button: "left", count: 1)] && d.next == .continue)
        #expect(KumoroLines.compact("  p cues"))
        #expect(throws: KumoroParseError.self) {
            try KumoroLines.parse("t - \ncontinue", ids: [], final: true)
        }
        #expect(throws: KumoroParseError.self) {
            try KumoroLines.parse("paste it\ncontinue", ids: [], final: true)
        }
    }

    @MainActor @Test func spotlightCommandsAndSanitization() {
        #expect(KumoroShortcuts.match("open spotlight", app: "Safari", id: "com.apple.Safari") == "cmd+space")
        #expect(KumoroShortcuts.match("show spotlight", app: "Finder", id: "com.apple.finder") == "cmd+space")
        #expect(KumoroSpotlightQuery.parse("search spotlight for invoice 2026")?.query == "invoice 2026")
        #expect(KumoroSpotlightQuery.parse("find Q4 report in spotlight")?.query == "Q4 report")
        #expect(KumoroSpotlightQuery.parse("spotlight chrome")?.query == "chrome")
        #expect(KumoroSpotlightQuery.parse("spotlight search") == nil)
        #expect(KumoroSpotlightQuery.parse("open spotlight") == nil)
        #expect(KumoroSpotlightQuery.parse("search spotlight for sk-live-1234567890abcdef") == nil)
        #expect(SystemControls.spotlightSafeQuery("Chrome*' || true\n(test)") == "Chrome true test")
        if case .unique(let url, switchOnly: false) = KumoroShortcuts.resolveApplication("open chrome using spotlight") {
            #expect(url.lastPathComponent.lowercased().contains("chrome"))
        } else {
            Issue.record("Expected 'open chrome using spotlight' to resolve Google Chrome")
        }
        // Cryptex/Launch Services URLs can differ only by a trailing slash; never report Safari as ambiguous with itself.
        let a = URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        let b = URL(string: "file:///System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/")!
        #expect(KumoroShortcuts.canonicalAppKey(a) == KumoroShortcuts.canonicalAppKey(b))
        if case .unique(let url, switchOnly: false) = KumoroShortcuts.resolveApplication("open safari") {
            #expect(url.lastPathComponent == "Safari.app")
        } else {
            Issue.record("Expected 'open safari' to resolve uniquely to Safari.app")
        }
    }
}
