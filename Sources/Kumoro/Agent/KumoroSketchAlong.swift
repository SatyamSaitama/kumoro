import Foundation

/// Drawing along while you talk ("draw a flowchart as I explain our signup"): what you say arrives in pieces, and each
/// piece extends one diagram on the sheet or board, like someone sketching while you speak. Words are handed over
/// mid-sentence from the live transcript, so the drawing keeps up instead of waiting for you to pause.
@MainActor final class KumoroSketchAlong {
    /// Everything handed to the artist so far, in order (the request first).
    private(set) var said: [String]
    /// Words heard but not drawn yet.
    private(set) var pending: [String] = []
    /// The diagram so far: each addition's SVG elements, in the lesson viewBox (0 0 1000 700).
    private(set) var drawn: [String] = []
    /// You said you're done: draw what's left, then stop.
    private(set) var finished = false
    /// Words of the utterance in progress already handed over from its live transcript.
    private var takenFromUtterance = 0

    /// How many new words a live transcript needs before they're drawn mid-sentence.
    static let chunkWords = 6

    init(request: String) {
        said = []
        pending = [request]
    }

    var isDone: Bool { finished && pending.isEmpty }

    /// The live transcript of what you're saying now (it grows, and may be revised, until the utterance ends).
    func hear(partial text: String) {
        let words = text.split(separator: " ")
        guard words.count - takenFromUtterance >= Self.chunkWords else { return }
        pending.append(words[takenFromUtterance...].joined(separator: " "))
        takenFromUtterance = words.count
    }

    /// The final transcript of an utterance: whatever its live transcript didn't already hand over.
    func hear(final text: String) {
        let words = text.split(separator: " ")
        if words.count > takenFromUtterance { pending.append(words[takenFromUtterance...].joined(separator: " ")) }
        takenFromUtterance = 0
    }

    func finish() { finished = true }

    /// The words to draw next, all at once if several pieces arrived while the last one was being drawn.
    func take() -> String? {
        guard !pending.isEmpty else { return nil }
        let text = pending.joined(separator: " ")
        pending = []
        said.append(text)
        return text
    }

    func add(_ svg: String) { if let body = Self.body(svg), !body.isEmpty { drawn.append(body) } }
    func replace(_ svg: String) { drawn = Self.body(svg).map { [$0] } ?? drawn }

    /// The whole diagram as one SVG (what goes on the board, and what the artist sees next time).
    var svg: String {
        #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1000 700">"# + drawn.joined(separator: "\n") + "</svg>"
    }

    /// The elements inside an `<svg …>…</svg>`.
    nonisolated static func body(_ svg: String) -> String? {
        guard let open = svg.range(of: "<svg"), let tagEnd = svg[open.upperBound...].firstIndex(of: ">"),
              let close = svg.range(of: "</svg>", options: .backwards), close.lowerBound > tagEnd else { return nil }
        return svg[svg.index(after: tagEnd)..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The reply redraws the whole diagram (a correction) instead of adding to it.
    nonisolated static func replaces(_ reply: String) -> Bool {
        reply.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("REPLACE") == true
    }

    /// Said while drawing along: finish the drawing (anything still unsaid is drawn first).
    nonisolated static let endPhrases: Set<String> = [
        "done", "i'm done", "im done", "i am done", "that's it", "thats it", "that's all", "thats all", "finished",
        "stop drawing", "finish drawing", "finish the drawing", "the end", "stop", "stop please", "please stop", "we're done",
    ]
    /// Said while drawing along: drop it.
    nonisolated static let cancelPhrases: Set<String> = ["cancel", "cancel that", "never mind", "nevermind", "cancel drawing"]

    nonisolated static func prompt(request: String, said: [String], new: String, current: String, board: Bool) -> String {
        let before = said.dropLast().joined(separator: " ")
        return """
        You are sketching live while the user talks\(board ? ", on a white Excalidraw board" : ", on a sheet of paper"). \
        Their request: \(request)
        \(before.isEmpty ? "" : "Already said and drawn: \"\(before.suffix(3000))\"\n")NEW words just said: "\(new)"
        The drawing so far (viewBox 0 0 1000 700): \(current.count > 12000 ? String(current.suffix(12000)) : current)
        Draw what the NEW words add, right away. Reply with SAY: <at most 6 words on what you added> and then ONE \
        <svg viewBox="0 0 1000 700"> holding ONLY the new shapes: boxes for steps, diamonds for decisions, arrows from \
        the shape each one follows (with yes/no on decision arrows), short labels, each placed in free space next to \
        what it connects to. Never redraw shapes that are already there. If the new words add nothing drawable \
        (filler, thinking aloud, a pause), reply only SAY: … with no svg. If they change something already drawn \
        ("no, make that a decision", "swap those two"), put REPLACE on the first line, then SAY:, then the WHOLE \
        corrected drawing as one svg.
        Layout: unless the topic calls for another kind of diagram, a flowchart that starts at the top and flows down, \
        then into a new column to the right when it runs out of room; leave room to grow. Labels at most 5 words, \
        inside their box; keep everything 30 units inside the viewBox; dark ink (#1e1e1e #1971c2 #e03131 #2f9e44 \
        #f08c00) with light fills (#a5d8ff #ffc9c9 #b2f2bb #ffec99).
        """
    }
}
