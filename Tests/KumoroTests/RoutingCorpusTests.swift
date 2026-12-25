import Testing
@testable import Kumoro

/// Many ways of saying the same thing must reach the same feature. Each list is a feature; a miss prints the phrase.
@Suite @MainActor struct RoutingCorpusTests {
    typealias K = CodingAgents.Kind

    /// Circled something on your own page and asked for a change.
    static let pageChanges = [
        "make it green", "Circle that and make it green", "make this green", "can you make this green", "could you please make this green",
        "change this to green", "turn this green", "make that bigger", "make this button blue", "this should be green", "I want this green",
        "paint this red", "round the corners", "move this to the left", "remove this", "delete this", "hide this", "add a cat here",
        "put a button next to this", "center this", "make it bigger", "make the text bold", "increase the font size", "fix the spacing",
        "fix this", "change this text to Hello", "rename this to Buy now", "make it look nicer", "make it more modern", "make this pop",
        "hey kumoro make this green", "make this a little smaller", "give this a shadow", "add padding here", "swap the colors",
        "make this red and bigger", "use a different font here", "align this with that", "this needs to be wider", "get rid of this",
    ]
    /// Questions about what's circled: answered, never changed.
    static let pageQuestions = [
        "what is this", "why is this red", "explain this", "what does this do", "is this centered", "what color is this",
        "how does this work", "tell me about this", "describe this",
    ]
    static let tutorials = [
        "teach me how to do this", "how do I do this", "show me how to do this", "walk me through this", "guide me through this",
        "how do I export this as a PDF", "teach me how to remove the background in Photoshop", "show me how to crop this",
        "walk me through creating a repository on GitHub", "tutorial for this", "I want to learn how to do this", "how can I do this",
        "step by step show me how to save this", "help me learn how to use this",
    ]
    static let explanations = [
        "explain how OAuth works", "explain recursion", "how does DNS work", "teach me recursion", "walk me through the TCP handshake",
        "explain what a closure is", "explain patient finder",
    ]
    static let findAll = [
        "find every Save button", "highlight every Save button", "circle all the Save buttons", "find all Save buttons", "show me every Save button",
        "where are all the Save buttons", "highlight all the buttons that say Save", "point out every Save", "mark every save button",
        "find all the save buttons on this page", "find the word Save", "highlight Save everywhere", "underline every Save",
    ]
    static let draws = [
        "draw this", "draw a cat", "draw a circle around this", "sketch this", "doodle a rocket", "draw an arrow to the button",
        "annotate this", "draw a diagram of this", "illustrate this", "draw what I'm describing", "draw me a house", "can you draw this for me",
        "mark up this screen",
    ]
    static let editorFixes = [
        "fix this code", "fix this bug", "fix this error", "fix the bug in this function", "debug this", "refactor this function",
        "add logging here", "write a test for this", "optimize this", "rename this variable", "add error handling", "why is this crashing",
    ]

    @Test func circledChangesOnYourPageGoToTheCodingAgent() {
        var misses: [String] = []
        for t in Self.pageChanges where AppState.codingIntent(t, onDevPage: true, inEditor: false, hasRecentJob: false, onWebPage: true, circled: true) != .page { misses.append(t) }
        #expect(misses.isEmpty, "not a page change: \(misses)")
    }

    @Test func questionsAboutWhatsCircledAreNotChanges() {
        var misses: [String] = []
        for t in Self.pageQuestions where AppState.codingIntent(t, onDevPage: true, inEditor: false, hasRecentJob: false, onWebPage: true, circled: true) != nil { misses.append(t) }
        #expect(misses.isEmpty, "taken as a change: \(misses)")
    }

    @Test func tutorialsAreTutorialsAndNothingElse() {
        var misses: [String] = []
        for t in Self.tutorials {
            let ok = AppState.isWalkthroughRequest(t) && AppState.explainTopic(t) == nil && AppState.findAllRequest(t) == nil
                && AppState.codingIntent(t, onDevPage: false, inEditor: false, hasRecentJob: false) == nil
            if !ok { misses.append(t) }
        }
        #expect(misses.isEmpty, "not a tutorial: \(misses)")
    }

    @Test func explanationsAreExplanations() {
        var misses: [String] = []
        for t in Self.explanations where !(AppState.explainTopic(t) != nil && !AppState.isWalkthroughRequest(t)) { misses.append(t) }
        #expect(misses.isEmpty, "not an explanation: \(misses)")
    }

    @Test func findAllReachesTheFinder() {
        var misses: [String] = []
        for t in Self.findAll where !AppState.isDrawRequest(t) && AppState.findAllRequest(t) == nil { misses.append(t) }
        // Whether it's the literal finder or the screen assistant, it must not become a tutorial, an explanation or coding.
        for t in Self.findAll where AppState.isWalkthroughRequest(t) || AppState.explainTopic(t) != nil
            || AppState.codingIntent(t, onDevPage: true, inEditor: false, hasRecentJob: false, onWebPage: true, circled: false) != nil { misses.append("wrong feature: " + t) }
        #expect(misses.isEmpty, "\(misses)")
    }

    @Test func drawingRequestsDraw() {
        var misses: [String] = []
        for t in Self.draws where !AppState.isDrawRequest(t) { misses.append(t) }
        for t in Self.draws where AppState.isWalkthroughRequest(t) || AppState.explainTopic(t) != nil { misses.append("wrong feature: " + t) }
        #expect(misses.isEmpty, "\(misses)")
    }

    static let textEdits = ["fix the grammar", "fix my spelling", "proofread this", "make this more professional", "shorten this", "translate this to French"]

    @Test func textEditsStayOutOfTheOtherFeatures() {
        var misses: [String] = []
        for t in Self.textEdits {
            if AppState.textEditRequest(t) == nil { misses.append("not an edit: " + t) }
            if AppState.isWalkthroughRequest(t) || AppState.explainTopic(t) != nil || AppState.isDrawRequest(t)
                || AppState.codingIntent(t, onDevPage: false, inEditor: false, hasRecentJob: false, onWebPage: true, circled: false) != nil { misses.append("wrong feature: " + t) }
        }
        #expect(misses.isEmpty, "\(misses)")
    }

    @Test func codeFixesInAnEditorGoToTheCodingAgent() {
        var misses: [String] = []
        for t in Self.editorFixes where AppState.codingIntent(t, onDevPage: false, inEditor: true, hasRecentJob: false) == nil { misses.append(t) }
        #expect(misses.isEmpty, "not coding: \(misses)")
    }
}
