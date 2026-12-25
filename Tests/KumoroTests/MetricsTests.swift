import Foundation
import Testing
@testable import Kumoro

@MainActor @Suite struct MetricsTests {
    let now = Date()
    func e(_ name: String, _ detail: String = "", ago: Double = 60) -> AuditEvent {
        AuditEvent(date: now.addingTimeInterval(-ago), event: name, detail: detail)
    }

    @Test func reportsMediansFailuresAndTour() {
        let events = [e("ux.reaction", "ms=40 kind=keys"), e("ux.reaction", "ms=80 kind=typed"), e("ux.reaction", "ms=60 kind=keys"),
                      e("ux.first_word", "ms=2400 kind=keys"), e("request.failed", "model=x"), e("request.failed"), e("wake.unavailable"),
                      e("hang", "ms=900 during=talk.heard"), e("onboarding.next", "screen")]
        let r = AppState.uxReport(events, now: now)
        #expect(r.contains("Reacting: 60 ms typically"))
        #expect(r.contains("First word of an answer: 2.4 s"))
        #expect(r.contains("request 2") && r.contains("wake 1"))
        #expect(r.contains("Froze 1 time (longest 900 ms)"))
        #expect(r.contains("Tour reached: screen"))
    }

    @Test func onlyTheLastWeekCounts() {
        let r = AppState.uxReport([e("request.failed", ago: 10 * 86_400), e("ux.reaction", "ms=50")], now: now)
        #expect(r.contains("No failures."))
    }

    @Test func emptyLogSaysSo() {
        #expect(AppState.uxReport([], now: now).hasPrefix("Not enough"))
    }

    @Test func reportPhrasesSkipSmallTalk() {
        #expect(AppState.isReportRequest("How am I doing?"))
        #expect(AppState.isReportRequest("kumoro, show me your stats"))
        #expect(!AppState.isReportRequest("how are you doing"))
    }
}
