import Foundation

/// The 3D lines of a lesson reply: one MODEL line with the scene, then a VIEW line in each step that uses it.
enum KumoroModelReply {
    /// The object after `word`, once all of it has arrived.
    static func object(after word: String, in text: String) -> String? {
        guard let w = text.range(of: word), let open = text[w.upperBound...].firstIndex(of: "{"),
              text[w.upperBound..<open].allSatisfy({ $0.isWhitespace || $0 == "`" || $0.isLetter }) else { return nil }
        return KumoroParser.balanced(text, from: open)
    }

    /// The scene's JSON. Only before the first step: that's where it belongs, and it saves searching the whole reply.
    static func scene(in text: String) -> String? {
        object(after: "MODEL:", in: text.components(separatedBy: "STEP:").first ?? text)
    }

    static func cue(in text: String) -> KumoroModelCue? {
        object(after: "VIEW:", in: text).flatMap(KumoroModelReader.cue)
    }

    /// A step that only turns the model: a line to say and a VIEW, with nothing drawn.
    static func step(in chunk: String) -> KumoroLessonStep? {
        guard let cue = cue(in: chunk.components(separatedBy: "<svg").first ?? chunk) else { return nil }
        let line = chunk.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first ?? ""
        let said = (line.components(separatedBy: "VIEW:").first ?? "").trimmingCharacters(in: .whitespaces)
        return said.isEmpty ? nil : KumoroLessonStep(line: said, svg: "", view: cue)
    }
}
