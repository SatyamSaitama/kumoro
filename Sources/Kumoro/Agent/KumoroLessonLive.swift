import Foundation
import Observation

/// A lesson while it's being taught: you can stop it to ask something, pause it, go back, or change the pace,
/// like with a teacher at a whiteboard.
@MainActor @Observable
final class KumoroLessonLive {
    /// Steps shown so far, in order.
    var shown: [KumoroLessonStep] = []
    /// Questions waiting to be answered before the lesson goes on.
    var questions: [String] = []
    /// Taken off the list, but not answered yet.
    var answering: String?
    /// Held by "pause" until "continue".
    var paused = false
    /// A step to say again (and point at) before going on: "again", "go back".
    var replay: Int?
    private(set) var position = -1
    var advance = false

    func present(_ step: KumoroLessonStep) {
        shown.append(step)
        position = shown.count - 1
        advance = false
    }

    func navigate(_ command: KumoroLessonCommand) {
        guard position >= 0 else { return }
        switch command {
        case .back: position = max(0, position - 1)
        case .again: break
        case .resume where position + 1 < shown.count: position += 1
        case .resume:
            replay = nil
            advance = true
            return
        default: return
        }
        advance = false
        replay = position
    }
    /// "Step 2": says it again, then goes on from there.
    func go(to index: Int) {
        guard !shown.isEmpty else { return }
        position = min(max(0, index), shown.count - 1)
        advance = false
        replay = position
    }
    /// When you last started talking: the lesson holds while you're mid-sentence.
    var heardAt: Date?
    /// Set when the "Paused" subtitle is up, so it's shown once.
    var pauseShown = false
    /// The artist is still writing the lesson (it takes one question at a time, so questions wait for it).
    var writing = true

    /// Something's waiting for the teacher: the current step should stop talking and let it through.
    var interrupted: Bool { paused || !questions.isEmpty || replay != nil || listening }
    var listening: Bool { heardAt.map { Date().timeIntervalSince($0) < 3 } ?? false }
}

/// What you can say to steer a lesson that's under way.
enum KumoroLessonCommand: Equatable {
    case pause, resume, again, back, slower, faster, stop
    /// Counted from 1.
    case step(Int)

    static func parse(_ raw: String) -> KumoroLessonCommand? {
        // Punctuation doesn't matter ("OK, continue." is "ok continue"); apostrophes stay.
        let kept = raw.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" ? $0 : " " }
        let t = String(kept).split(separator: " ").joined(separator: " ").replacingOccurrences(of: "’", with: "'")
        let s = t.hasPrefix("please ") ? String(t.dropFirst(7)) : t
        if let r = s.range(of: #"^(?:(?:go |jump |back |take me )*(?:back )?(?:to )?|repeat |show me |show )?step (?:number )?(\d{1,2}|one|two|three|four|five|six|seven|eight)(?: again)?$"#, options: .regularExpression),
           r == s.startIndex..<s.endIndex, let word = s.split(separator: " ").last(where: { $0 != "again" }) {
            let names = ["one", "two", "three", "four", "five", "six", "seven", "eight"]
            if let n = Int(word) ?? names.firstIndex(of: String(word)).map({ $0 + 1 }), n > 0 { return .step(n) }
        }
        // "Exit", "I'm done with this", "get me out of tutorial mode", "close the lesson": any plain way of leaving.
        if s.range(of: #"^(?:(?:ok|okay|alright|now|can you|could you|let's|lets|i want to|i wanna) )*(?:(?:stop|end|exit|quit|leave|close|finish|cancel|dismiss|turn off|(?:get|take|let) (?:me )?out(?: of)?|come out(?: of)?|(?:i'm|im|i am|we're|we are) (?:done|finished)(?: with)?|no more|enough(?: of)?|that's all|thats all))(?: (?:this|the|it|that|my))?(?: (?:whole|3d))?(?: (?:teaching|teacher|tutorial|lesson|lessons|learning|class|tour|guide|sheet|board|drawing|mode))*(?: (?:now|please|thanks|thank you))*$"#,
                   options: .regularExpression) != nil { return .stop }
        switch s {
        case "pause", "wait", "hold on", "hang on", "one sec", "one second", "pause the lesson", "wait a second", "wait a sec":
            return .pause
        case "continue", "go on", "carry on", "resume", "keep going", "next", "next step", "move on", "ok continue", "okay continue", "go ahead",
             "got it", "ok got it", "okay got it", "makes sense", "ok", "okay", "continue please", "done", "did it", "i did it", "done that", "ok done", "okay done":
            return .resume
        case "again", "repeat", "repeat step", "repeat this step", "repeat that", "say that again", "one more time", "come again", "sorry what", "what":
            return .again
        case "go back", "back", "previous", "previous step", "go back a step", "back one step":
            return .back
        case "slower", "slow down", "go slower", "too fast", "a bit slower":
            return .slower
        case "faster", "speed up", "go faster", "too slow", "a bit faster":
            return .faster
        case "stop", "stop the lesson", "cancel", "never mind", "nevermind", "end the lesson", "that's enough", "thats enough":
            return .stop
        default: return nil
        }
    }

    /// A new job for Kumoro, not a question about the lesson.
    private static func isNewJob(_ t: String) -> Bool {
        ["draw ", "open ", "go to ", "search ", "type ", "click ", "play ", "send ", "write an email", "teach me ", "explain ", "do this step"].contains { t.hasPrefix($0) }
    }

    /// Mid-lesson and without its name, is this for Kumoro at all: steering, a question or a new job?
    static func concerns(_ raw: String) -> Bool {
        parse(raw) != nil || isQuestion(raw) || isNewJob(raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Mid-lesson, is this a question about the lesson (answered on the sheet) rather than a new request?
    static func isQuestion(_ raw: String) -> Bool {
        let t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if isNewJob(t), !t.hasPrefix("explain ") { return false }
        if t.hasSuffix("?") { return true }
        let starts = ["what", "why", "how", "where", "when", "who", "which", "is ", "are ", "does ", "do ", "did ", "can ",
                      "could ", "should ", "would ", "will ", "so ", "but ", "wait", "hmm", "huh", "explain that", "explain this",
                      "explain the", "explain it", "explain step", "tell me more", "more about", "i don't", "i dont", "i didn't", "i didnt",
                      "i'm confused", "im confused", "i am confused", "isn't", "isnt", "what's", "whats", "give me an example",
                      "example", "show me"]
        if starts.contains(where: t.hasPrefix) { return true }
        return ["don't understand", "dont understand", "confused", "what does", "what do you mean", "mean by"].contains { t.contains($0) }
    }
}

extension KumoroArtist {
    /// "POINT: x y w h" lines: boxes in the lesson's viewBox.
    static func pointLines(in text: String) -> [CGRect] {
        var out: [CGRect] = []
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.uppercased().hasPrefix("POINT:") else { continue }
            let n = line.dropFirst(6).split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            guard n.count >= 4, n[2] > 4, n[3] > 4 else { continue }
            let r = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]).intersection(lessonViewBox)
            if !r.isNull, r.width > 4, r.height > 4 { out.append(r) }
            if out.count == 2 { break }
        }
        return out
    }

    /// You stopped the lesson to ask something. The artist drew the lesson in this same conversation, so it knows
    /// what's on the sheet and where.
    static func questionPrompt(_ question: String, after shown: [KumoroLessonStep], board: Bool) -> String {
        let steps = shown.enumerated().map { "\($0.offset + 1). \($0.element.line)" }.joined(separator: "\n")
        return """
        The learner stopped the lesson after step \(shown.count) to ask: "\(question)"
        Steps so far:
        \(steps)
        Answer like a teacher at the \(board ? "whiteboard" : "sheet"), then the lesson goes on. Reply with exactly:
        SAY: <the answer, spoken: 1 or 2 short sentences, at most 35 words, plain and warm>
        POINT: x y width height   (optional, at most 2: the parts of the drawing you're talking about, in the viewBox)
        and, only if a small sketch makes it clearer, ONE <svg viewBox="0 0 1000 700"> with at most 8 NEW shapes (an \\
        example, a zoom-in, a tiny diagram, a short label) in EMPTY space of the sheet next to what it explains, never \\
        on top of the drawing, in purple (#9c36b5) so it reads as an aside. Nothing else.
        """
    }

    /// The parts of a reply to a question.
    static func answer(in text: String) -> (say: String, points: [CGRect], svg: String?) {
        let say = AppState.sayLine(text + "\n") ?? text.components(separatedBy: "<svg").first?
            .trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first ?? ""
        let head = text.components(separatedBy: "<svg").first ?? text
        return (say, pointLines(in: head), svg(in: text).flatMap { $0.contains("</svg>") ? $0 : nil })
    }
}
