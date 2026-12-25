import AppKit
import SwiftUI

/// Draw mode the way Kumoro draws: a dedicated artist prompt (Kumoro's own drawing rules), the picture written as plain
/// SVG and drawn stroke by stroke as it streams in, then a step back to look at it on the screen and fix what's wrong.
@MainActor
enum KumoroArtist {
    static var system: String {
        AppState.drawSystem.replacingOccurrences(of: "You are Companion.", with: "You are Kumoro's artist.") + """

        Draw like a skilled illustrator, not a diagram: plan the picture before the first stroke, build figures from \
        connected, overlapping shapes (the head sits on and overlaps the body, ears grow out of the head, legs and tail \
        attach to the body, nothing floats), keep proportions believable, then add the details that make it \
        recognisable (eyes with pupils, a nose and mouth, fur or texture strokes, a ground shadow). Draw in the order a \
        person would: big shapes first, then details, labels last. Fills are rendered as pencil hatching or soft colour.
        """
    }

    /// The first ask: the request, where it goes, and what's on screen.
    static func firstPrompt(goal: String, board: Bool, size: CGSize, elements: String) -> String {
        if board {
            return """
            Request: \(goal)
            It goes on a white Excalidraw whiteboard as real, editable hand-drawn shapes. Use viewBox="0 0 1000 700" and \
            fill it. Write ONE SVG for the whole drawing (it's pasted in one go).
            \(KumoroExcalidrawSkill.rules.map { "Excalidraw drawing rules (the excalidraw-sketch skill):\n" + $0 } ?? "Dark outlines (#1e1e1e) with colour fills where they help, dark text; never white or pale strokes.")
            \(KumoroAssets.catalog(for: goal, lesson: false))
            """
        }
        return """
        Request: \(goal)
        HEIGHT = \(Int(size.height)). Use viewBox="0 0 \(Int(size.width)) \(Int(size.height))": the whole screen, in the \
        screenshot's pixels. Place a picture in empty space unless the request says where; annotate on the things listed.
        \(KumoroAssets.catalog(for: goal, lesson: false))
        Screen elements (id, text, positions in the same pixels):
        \(elements.prefix(6000))
        """
    }

    static let fromLife = """
    The picture is the live camera: the user is sitting for you, or holding something up. If the request is about them or it, draw from THIS picture, \
    from the newest, large moment, not a face or object from memory. For a portrait: head and shoulders, filling the sheet. First judge the shape of \
    the head, then where the eyes, nose, mouth and ears really sit and how far apart; the hairline and hair as a mass with a few strands; brows, beard, \
    glasses and clothes only as they are. No construction lines, no background, no filters. The paper is the skin: \
    fill="none" on the face, neck, ears and clothes. Fill only the hair, brows, pupils and a few small shadow shapes (under the brow, beside the nose, \
    under the lip and chin). Never dashes, hatching or loose strokes on the skin: they read as scars. The neck joins the head to the shoulders. Use 40 to 90 shapes with smooth curves, thicker outlines than \
    details. Kind and honest: a likeness, not a caricature. No labels.
    """

    static func reviewPrompt(board: Bool) -> String {
        """
        \(board ? "Here is your drawing, rendered on its own exactly as it will go on the board (nothing is pasted until it's right)." : "Here is the screen now with your drawing on it.") Step back and check it \
        against the request like an artist would: are the parts joined where they belong (head on the body, ears on the \
        head, legs and tail attached), proportions and placement right, nothing overlapping by mistake, faces and \
        details recognisable, labels readable and off the drawing? If it's right, reply exactly "SAY: Done." and nothing \
        else. If not, reply SAY: <what you fixed, a few words> and then the WHOLE corrected <svg> (same viewBox); it \
        replaces the old drawing.
        """
    }

    /// The <svg>…</svg> part of a reply (or what's arrived of it).
    static func svg(in text: String) -> String? {
        guard let start = text.range(of: "<svg") else { return nil }
        if let end = text.range(of: "</svg>", options: .backwards), end.lowerBound > start.lowerBound {
            return KumoroAssets.expand(String(text[start.lowerBound..<end.upperBound]))
        }
        return KumoroAssets.expand(String(text[start.lowerBound...]))
    }
}

/// Where a streamed drawing has got to (partial callbacks can arrive out of order: only longer text counts).
@MainActor
final class KumoroArtistStream {
    var drawn = 0
    var started = false
    private var seen = 0
    func advance(_ length: Int) -> Bool {
        guard length > seen else { return false }
        seen = length
        return true
    }
}

// MARK: Lessons

/// One step of a whiteboard lesson: what's said while it's drawn, and the shapes it adds.
struct KumoroLessonStep: Equatable {
    var line: String
    var svg: String
    /// Parts drawn earlier that this step talks about (lesson viewBox units): pointed at while it's said.
    var points: [CGRect] = []
    /// How the 3D model is shown while it's said, in a lesson that has one.
    var view: KumoroModelCue? = nil
}

extension KumoroArtist {
    static let lessonViewBox = CGRect(x: 0, y: 0, width: 1000, height: 700)

    /// "Explain transformers": a short lesson drawn and narrated one step at a time.
    static func lessonPrompt(goal: String, board: Bool) -> String {
        """
        Request: \(goal)
        Teach this as a short whiteboard lesson, like a great teacher sketching while talking. Plan the whole layout \
        first in ONE viewBox="0 0 1000 700"\(board ? " (a white Excalidraw board)" : " (one sheet of paper, described at the end)"), then \
        write 3 to 6 steps in reading order (left to right, top to bottom): a title with the first idea, one idea per \
        step, and a one-line takeaway in the last step. For each step write exactly:
        STEP: <what you say while it's drawn: ONE spoken sentence, at most 18 words, plain and warm>
        POINT: x y width height   (optional, at most 2: when the sentence talks about something drawn in an EARLIER \
        step, the box around that earlier drawing, in the viewBox, so it's pointed at while you say it)
        <svg viewBox="0 0 1000 700">only this step's NEW shapes: a small diagram with a short label, and an arrow \
        from the previous step</svg>
        Rules: never repeat earlier shapes; labels at most 5 words, inside their box or clearly beside their shape; \
        keep every label at least 30 units from every other label and inside the viewBox with a 30 unit margin; give \
        each step its own region so nothing overlaps; dark ink only (#1e1e1e #1971c2 #e03131 #2f9e44 #f08c00 #9c36b5) \
        with light fills (#a5d8ff #ffc9c9 #b2f2bb #ffec99 #eebefa); no paragraphs, no text outside STEP lines. Make \
        each step concrete with an asset where one fits (a server icon for a server, a heart for the heart), sized \
        60 to 120, with your own label and arrows around it.
        \(KumoroAssets.catalog(for: goal, lesson: true))
        \(board ? (KumoroExcalidrawSkill.rules.map { "Excalidraw drawing rules (the excalidraw-sketch skill):\n" + $0 } ?? "") : "")
        """
    }

    /// The finished steps in what's arrived so far (a step counts once its </svg> is in).
    static func lessonSteps(in text: String) -> [KumoroLessonStep] {
        var out: [KumoroLessonStep] = []
        for chunk in text.components(separatedBy: "STEP:").dropFirst() {
            if let step = KumoroModelReply.step(in: chunk) { out.append(step); continue }
            guard let start = chunk.range(of: "<svg"), let end = chunk.range(of: "</svg>"), end.lowerBound > start.lowerBound else { continue }
            let head = String(chunk[..<start.lowerBound])
            let line = head.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first ?? ""
            out.append(KumoroLessonStep(line: line, svg: KumoroAssets.expand(String(chunk[start.lowerBound..<end.upperBound])),
                                         points: pointLines(in: head)))
        }
        return out
    }
}

/// Lesson steps as they stream in, handed one at a time to whoever presents them.
@MainActor
final class KumoroLessonQueue {
    private(set) var steps: [KumoroLessonStep] = []
    var finished = false
    /// Waiting for a 3D scene: no step is shown before there's a model to show it on.
    private(set) var awaitsModel: Bool
    private(set) var model: KumoroModelScene?
    private(set) var problem: String?
    init(awaitsModel: Bool = false) { self.awaitsModel = awaitsModel }
    private var seen = 0
    func update(_ text: String) {
        if awaitsModel, problem == nil, let json = KumoroModelReply.scene(in: text) {
            do { model = try KumoroModelReader.light(KumoroModelReader.scene(json)); awaitsModel = false } catch { problem = error.localizedDescription }
        }
        guard !awaitsModel else { return }
        guard text.count > seen else { return }
        seen = text.count
        let found = KumoroArtist.lessonSteps(in: text)
        if found.count > steps.count { steps.append(contentsOf: found[steps.count...]) }
    }
}
