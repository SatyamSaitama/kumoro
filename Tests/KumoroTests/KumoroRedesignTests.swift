import AppKit
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroRedesignTests {
    @Test func emptyQueryReturnsNoSuggestions() {
        let items = KumoroLauncherIndex.search(query: "   ")
        #expect(items.isEmpty)
        #expect(!KumoroLauncherIndex.browseCommands().isEmpty)
    }

    @Test func settingsQueryFindsKumoroMacVoiceAndModelSettings() {
        let items = KumoroLauncherIndex.search(query: "settings")
        let titles = Set(items.map(\.title))
        #expect(titles.contains("Open Kumoro Settings"))
        #expect(titles.contains("Open Mac System Settings"))
        #expect(titles.contains("Voice Settings"))
        #expect(titles.contains("Model Settings"))
        #expect(items.last?.category == .ask)
        #expect(items.last?.title == "Ask about “settings”")
    }

    @Test func voiceQueryFindsVoiceActions() {
        let titles = KumoroLauncherIndex.search(query: "voice").map(\.title)
        #expect(titles.contains("Start voice session (Beta)"))
        #expect(titles.contains("Voice Settings"))
    }

    @Test func theOldChatAndItsSettingsAreGone() {
        let commands = KumoroLauncherIndex.browseCommands()
        #expect(!commands.contains { $0.title.localizedCaseInsensitiveContains("conversation") || $0.title.localizedCaseInsensitiveContains("chat") })
        #expect(!KumoroPane.allCases.contains { $0.rawValue == "Chat" })
        // What it still uses is one search away in Kumoro's own settings.
        #expect(KumoroPrefsIndex.search("microphone").contains { $0.section == .voice })
        #expect(KumoroPrefsIndex.search("screen recording").contains { $0.section == .control })
        #expect(KumoroPrefsIndex.search("exclude").contains { $0.section == .privacy })
        #expect(KumoroPrefsIndex.search("saved commands").contains { $0.section == .integrations })
    }

    @Test func codingTasksKeepTheirWholeAnswerAndOlderOnesStillLoad() throws {
        var job = CodingJob(agent: .codex, request: "why is it slow?", folder: URL(fileURLWithPath: "/tmp"))
        job.reply = "The whole answer."
        let data = try Store.encoder.encode(job)
        #expect(try Store.decoder.decode(CodingJob.self, from: data).reply == "The whole answer.")
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["reply"] = nil
        #expect(try Store.decoder.decode(CodingJob.self, from: JSONSerialization.data(withJSONObject: old)).reply == nil)
    }

    @MainActor @Test func floatingWindowsAreHiddenFromSharingUntilTheSwitchIsOn() throws {
        let name = "kumoro.tests.\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        #expect(KumoroCaptureVisibility.mode(d) == .none)
        d.set(true, forKey: KumoroCaptureVisibility.key)
        #expect(KumoroCaptureVisibility.mode(d) == .readOnly)
        #expect(KumoroPrefsIndex.search("teams").contains { $0.id == "privacy.sharing" })
    }

    @Test func meetingNotesAreGoneFromTheLauncher() {
        #expect(!KumoroLauncherIndex.browseCommands().contains { $0.title.localizedCaseInsensitiveContains("meeting") })
    }

    @Test func naturalLanguageRequestPromotesAskKumoroFirst() {
        let items = KumoroLauncherIndex.search(query: "summarize this page")
        #expect(items.first?.category == .ask)
        #expect(items.first?.action == .askKumoro("summarize this page"))
    }

    @Test func localCommandMatchesWithoutModelCall() {
        let items = KumoroLauncherIndex.search(query: "battery")
        #expect(items.first?.category == .local)
        #expect(items.first?.action == .runLocal(.battery))
    }

    @Test func appSearchMatchesAndRespectsOpenPrefix() {
        let apps = [
            KumoroAppEntry(name: "Safari", url: URL(fileURLWithPath: "/Applications/Safari.app")),
            KumoroAppEntry(name: "Visual Studio Code", url: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"))
        ]
        let items = KumoroLauncherIndex.search(query: "open safari", apps: apps)
        #expect(items.contains { $0.category == .apps && $0.title == "Open Safari" })
    }

    @Test func safeMathEvaluatorHandlesBasicExpressionsAndRejectsUnsafeText() {
        #expect(KumoroLauncherIndex.evaluateSimpleMath("17 × 23") == "391")
        #expect(KumoroLauncherIndex.evaluateSimpleMath("What is 17 * 23?") == "391")
        #expect(KumoroLauncherIndex.evaluateSimpleMath("(10 + 5) ÷ 3") == "5")
        #expect(KumoroLauncherIndex.evaluateSimpleMath("10 / 0") == nil)
        #expect(KumoroLauncherIndex.evaluateSimpleMath("open safari") == nil)
        #expect(KumoroLauncherIndex.evaluateSimpleMath("1 + 2; rm -rf /") == nil)
    }

    @Test func preferencesSearchFindsExpectedSections() {
        #expect(KumoroPrefsIndex.search("parakeet").contains { $0.section == .voice })
        #expect(KumoroPrefsIndex.search("mouse speed").contains { $0.section == .control })
        #expect(KumoroPrefsIndex.search("privacy").contains { $0.section == .privacy })
        #expect(KumoroPrefsIndex.search("shortcuts").contains { $0.section == .control })
        #expect(KumoroPrefsIndex.search("zzznomatch").isEmpty)
    }

    @MainActor @Test func modelPresetNeverSwitchesLocalEngineToCloud() {
        #expect(KumoroModelPreset.current(engine: .claude, speed: .fastest, codexEffort: .low) == .fast)
        #expect(KumoroModelPreset.current(engine: .claude, speed: .standard, codexEffort: .low) == .balanced)
        #expect(KumoroModelPreset.current(engine: .claude, speed: .deep, codexEffort: .low) == .deep)
        #expect(KumoroModelPreset.current(engine: .codex, speed: .standard, codexEffort: .medium) == .balanced)
        #expect(KumoroModelPreset.current(engine: .local, speed: .standard, codexEffort: .low) == nil)
        #expect(KumoroModelPreset.current(engine: .apple, speed: .standard, codexEffort: .low) == nil)

        let localSession = KumoroSession(engine: .local, localModel: nil, persistPreferences: false)
        #expect(KumoroModelPreset.apply(.fast, to: localSession) == false)
        #expect(localSession.engine == .local)

        let appleSession = KumoroSession(engine: .apple, localModel: nil, persistPreferences: false)
        #expect(KumoroModelPreset.apply(.deep, to: appleSession) == false)
        #expect(appleSession.engine == .apple)

        let claudeSession = KumoroSession(engine: .claude, localModel: nil, persistPreferences: false)
        #expect(KumoroModelPreset.apply(.fast, to: claudeSession) == true)
        #expect(claudeSession.speed == .fastest)
        #expect(claudeSession.engine == .claude)
    }

    @MainActor @Test func menuBarGlyphIsTemplateAndSizedForStatusBar() {
        let idle = KumoroMenuBarIcon.image(listening: false)
        let listening = KumoroMenuBarIcon.image(listening: true)
        #expect(idle.isTemplate)
        #expect(listening.isTemplate)
        #expect(idle.size == NSSize(width: 18, height: 18))
    }

    @Test func helpAndAboutQueriesSurfaceAppInfoAndGuide() {
        let items = KumoroLauncherIndex.search(query: "help")
        let titles = Set(items.map(\.title))
        #expect(titles.contains("About Kumoro"))
        #expect(titles.contains("Welcome guide"))
    }

    @MainActor @Test func launcherCenteredOriginPlacesPanelAtScreenCenter() {
        let vf = NSRect(x: 0, y: 25, width: 1512, height: 920)
        let origin = KumoroLauncherController.centeredOrigin(visibleFrame: vf, width: 660, height: 140)
        let expectedCenterY = vf.maxY - vf.height * KumoroLauncherController.defaultCenterFromTopFraction
        #expect(origin.x == round(vf.midX - 330))
        #expect(origin.y == round(expectedCenterY - 70))
        #expect(origin.y > vf.midY - 70) // upper-center, above vertical midpoint
    }
}

/// "refine settings, there are unnecessary settings which are not needed at all."
@Suite struct KumoroTrimmedSettingsTests {
    @Test func removedSettingsAreNotSearchable() {
        for gone in ["speed preset", "interaction mode", "orb", "diagnostics", "native controls"] {
            #expect(KumoroPrefsIndex.search(gone).isEmpty, "\(gone)")
        }
        // What stays is still found.
        #expect(KumoroPrefsIndex.search("approval").contains { $0.section == .control })
        #expect(KumoroPrefsIndex.search("dictation").contains { $0.section == .voice })
        #expect(KumoroPrefsIndex.search("library").contains { $0.section == .advanced })
        #expect(KumoroPrefsIndex.search("provider").contains { $0.section == .intelligence })
    }
}
