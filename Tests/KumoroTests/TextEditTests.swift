import Testing
@testable import Kumoro

@Suite struct TextEditTests {
    @Test func recognizesTextEdits() {
        for t in ["fix the grammar", "Fix the grammar in this", "can you fix my spelling", "proofread this", "proofread", "correct the grammar",
                  "check my grammar", "fix typos", "fix the punctuation", "grammar check", "hey kumoro fix the grammar please",
                  "make this more professional", "make it shorter", "make this sound friendlier".replacingOccurrences(of: "friendlier", with: "friendly"),
                  "make it a bit more polite", "shorten this", "rewrite this", "reword it", "rephrase this sentence", "simplify this", "improve my writing",
                  "translate this to French", "translate it into Spanish", "make my email more concise"] {
            #expect(AppState.textEditRequest(t) != nil, "\(t) is a text edit")
        }
    }

    @Test func leavesCodeAndOtherRequestsAlone() {
        for t in ["fix this code", "fix the bug", "rewrite this function", "refactor this", "make it green", "make this button bigger", "fix this",
                  "translate", "what's the grammar rule for commas", "explain grammar", "make a todo app", "improve the performance", "rewrite the whole app in Rust"] {
            #expect(AppState.textEditRequest(t) == nil, "\(t) is not a text edit")
        }
    }

    @Test func cleansTheModelsAnswer() {
        #expect(AppState.cleanEditReply("Here is the corrected text:\nHello there.", original: "hello their") == "Hello there.")
        #expect(AppState.cleanEditReply("```\nHello there.\n```", original: "hello their") == "Hello there.")
        #expect(AppState.cleanEditReply("\"Hello there.\"", original: "hello their") == "Hello there.")
        #expect(AppState.cleanEditReply("\"Hello\" she said.", original: "\"hello\" she sed.") == "\"Hello\" she said.")
        #expect(AppState.cleanEditReply("  Fine as is.  ", original: "Fine as is.") == "Fine as is.")
    }

    @Test func refusesAnswersThatAreClearlyWrong() {
        let text = String(repeating: "This is a sentence. ", count: 6)
        #expect(!AppState.plausibleEdit(original: text, revised: "", keepsLength: true))
        #expect(!AppState.plausibleEdit(original: text, revised: "Sure!", keepsLength: true))
        #expect(!AppState.plausibleEdit(original: text, revised: text + text + text, keepsLength: true))
        #expect(AppState.plausibleEdit(original: text, revised: text.replacingOccurrences(of: "is", with: "was"), keepsLength: true))
        #expect(AppState.plausibleEdit(original: text, revised: "This is a sentence. This is a sentence.", keepsLength: false))
    }

    @Test func countsChangedWords() {
        #expect(AppState.wordChanges("I has a apple", "I have an apple") == 2)
        #expect(AppState.wordChanges("same text", "same text") == 0)
    }
}
