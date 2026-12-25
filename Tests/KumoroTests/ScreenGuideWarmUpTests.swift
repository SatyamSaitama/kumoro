import Testing
@testable import Kumoro

@MainActor @Suite struct ScreenGuideWarmUpTests {
    @Test func theFirstLookWaitsForTextRecognitionButLaterOnesDont() {
        #expect(KumoroSession.lookLimit(15, ready: false) == 60)
        #expect(KumoroSession.lookLimit(15, ready: true) == 15)
        #expect(KumoroSession.lookLimit(3, ready: false) == 3)
    }

    @Test func warmingUpReadsRealWords() async throws {
        let words = await ScreenGuide.elements(from: try #require(ScreenGuide.warmUpPicture()))
        #expect(words.map(\.text).joined(separator: " ").contains("Getting ready"))
    }
}
