import Testing
@testable import Kumoro

@Suite @MainActor struct TrailingSayTests {
    @Test func wordsAfterTheJSONJoinSay() {
        let raw = #"{"observe":"x","say":"Two plus two is four.","marks":[],"walkthrough":null,"actions":[],"done":true,"confirm":null,"task":null,"clarify":false} Ahoy"#
        let out = AppState.normalizeTalkJSON(raw)
        #expect(out.contains("Two plus two is four. Ahoy"))
    }
}
