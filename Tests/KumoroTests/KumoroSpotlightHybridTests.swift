import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroSpotlightHybridTests {
    @Test func unitBaseTimestampAndUtilityConversionsWorkOffline() {
        #expect(KumoroQuickConverter.evaluate("100 km to mi")?.value == "62.1371 mi")
        #expect(KumoroQuickConverter.evaluate("72 f to c")?.value == "22.2222 °C")
        #expect(KumoroQuickConverter.evaluate("0 c to f")?.value == "32 °F")
        #expect(KumoroQuickConverter.evaluate("2.5 gb in mb")?.value == "2,560 MB")
        #expect(KumoroQuickConverter.evaluate("2 hours to minutes")?.value == "120 min")
        #expect(KumoroQuickConverter.evaluate("5 kg to lb")?.value == "11.0231 lb")
        #expect(KumoroQuickConverter.evaluate("255 to hex")?.value == "0xFF")
        #expect(KumoroQuickConverter.evaluate("0xff to dec")?.value == "255")
        #expect(KumoroQuickConverter.evaluate("42 to bin")?.value == "0b101010")
        #expect(KumoroQuickConverter.evaluate("10 km to kg") == nil)

        let uuid = KumoroQuickConverter.evaluate("uuid")
        #expect(uuid?.label == "UUID v4")
        #expect(UUID(uuidString: uuid?.value ?? "") != nil)

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(KumoroQuickConverter.evaluate("now", now: fixedNow)?.value == "1700000000")
        #expect(KumoroQuickConverter.evaluate("unix 1700000000")?.value.hasPrefix("2023-11-14T22:13:20") == true)
        #expect(KumoroQuickConverter.evaluate("today", now: fixedNow)?.label == "Today")
    }

    @Test func webBangsParseExplicitShortcutsAndRejectSecrets() {
        let g = KumoroWebBangs.parseExplicit("g swift concurrency")
        #expect(g?.provider == "Google")
        #expect(g?.url.host == "www.google.com")

        let yt = KumoroWebBangs.parseExplicit("yt excel pivot table")
        #expect(yt?.provider == "YouTube")
        #expect(yt?.url.host == "www.youtube.com")

        let gh = KumoroWebBangs.parseExplicit("gh raycast extensions")
        #expect(gh?.provider == "GitHub")
        #expect(gh?.url.host == "github.com")

        #expect(KumoroWebBangs.parseExplicit("w quantum computing")?.url.host == "en.wikipedia.org")
        #expect(KumoroWebBangs.parseExplicit("ddg privacy")?.url.host == "duckduckgo.com")
        #expect(KumoroWebBangs.parseExplicit("so swift async")?.url.host == "stackoverflow.com")
        #expect(KumoroWebBangs.parseExplicit("g sk-1234567890abcdefghijklmnop") == nil)
        #expect(KumoroWebBangs.fallbackGoogle("open") != nil)
        #expect(KumoroWebBangs.fallbackGoogle("a") == nil)
    }

    @Test func fileSearchParsesExplicitPrefixAndLauncherRanksHybridResults() {
        #expect(KumoroFileSearch.parseQuery("f report")?.query == "report")
        #expect(KumoroFileSearch.parseQuery("f report")?.isExplicit == true)
        #expect(KumoroFileSearch.parseQuery("report")?.isExplicit == false)
        #expect(KumoroFileSearch.parseQuery("f a") == nil)

        let convItems = KumoroLauncherIndex.search(query: "100 km to mi")
        #expect(convItems.first?.category == .local)
        #expect(convItems.first?.title == "62.1371 mi")
        #expect(!convItems.contains { $0.category == .web }) // no Google fallback on pure conversion

        let bangItems = KumoroLauncherIndex.search(query: "gh swift")
        #expect(bangItems.first?.category == .web)
        #expect(bangItems.first?.title == "Search GitHub for “swift”")

        let sampleFiles = [
            KumoroFileEntry(name: "Q4-Report.pdf", url: URL(fileURLWithPath: "/tmp/Q4-Report.pdf"), folderSummary: "~/Documents", isDirectory: false)
        ]
        let fileItems = KumoroLauncherIndex.search(query: "f report", files: sampleFiles)
        #expect(fileItems.first?.category == .files)
        #expect(fileItems.first?.title == "Q4-Report.pdf")

        let normalItems = KumoroLauncherIndex.search(query: "report", files: sampleFiles)
        #expect(normalItems.contains { $0.category == .files && $0.title == "Q4-Report.pdf" })
        #expect(normalItems.contains { $0.category == .web && $0.title.contains("Search Google") })
    }
}
