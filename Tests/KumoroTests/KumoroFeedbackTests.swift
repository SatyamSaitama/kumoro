import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroFeedbackTests {
    @Test func pageCarriesOnlyTheTwoVersions() {
        let url = KumoroFeedback.page(version: "1.0.0", system: .init(majorVersion: 26, minorVersion: 1, patchVersion: 0))
        #expect(url.absoluteString == "https://kumoro.app/feedback?kumoro=1.0.0&macos=26.1")
    }

    @Test func asksRarelyAndStopsWhenTold() throws {
        let name = "feedback-\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: name)); defer { d.removePersistentDomain(forName: name) }
        let start = Date(timeIntervalSince1970: 1_800_000_000), day: TimeInterval = 86_400
        func ask(_ days: Double, roll: Double = 0) -> Bool { KumoroFeedback.shouldAsk(now: start.addingTimeInterval(days * day), roll: roll, defaults: d) }
        for _ in 0..<20 { #expect(!ask(1)) }           // busy, but too new
        #expect(!ask(4, roll: 0.5))                    // most of the time, nothing
        #expect(ask(4, roll: 0.1))
        for _ in 0..<20 { #expect(!ask(20)) }          // not twice in a month
        #expect(ask(35))
        for _ in 0..<7 { #expect(!ask(80)) }           // a month later, but hardly used
        d.set(true, forKey: KumoroFeedback.offKey)
        for _ in 0..<20 { #expect(!ask(200)) }         // told to stop
    }
}
