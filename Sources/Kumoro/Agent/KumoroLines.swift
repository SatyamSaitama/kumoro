import CoreGraphics
import Foundation

/// A newline commits one action. JSON remains an atomic, whole-turn alternative.
enum KumoroLines {
    static let sameFormat = "Use the same plain action lines (no fences). End with continue, done followed by the answer, or ask followed by one essential question (plain text, no brackets). Reply done as soon as the screen shows the goal met (a Complete/Done/Saved status counts); before that, while you can still act, keep acting instead of asking."

    static let instructions = """
    Use plain action lines, no fences. Each complete line runs immediately; send as many lines as the work needs. Use only listed ids.
    c e12 (click), t e7 Ada 512 (type), t - hello (at focus), r e7 hello (replace), k cmd+w (shortcut).
    For a [dropdown], t e9 Option name picks that option in one step (it opens the menu, chooses and checks). Click it only to see its options.
    With a screenshot, c 545,340 clicks in image pixels only when no listed id fits.
    g example.com opens a web address in the browser (faster than typing in the address bar). s e12 down 5 scrolls (s - down at the pointer). d e3 e8 drags. h 545,340 0.6 presses and holds the mouse there (one-button games, long-press). When the scene keeps moving on its own (a game in play), send a burst of 3–6 timed h lines in one reply (each runs right after the last), then continue, instead of one action per look.
    o App Name switches/opens an app (uses Spotlight index). cmd+space opens Spotlight for files, settings, or quick lookups. After switching, use f Exact Label or continue for new ids.
    \(KumoroSystemKey.guidance)
    Batch every predictable action in one reply, however many (a whole form, every row of a sheet, a full draft), then save with cmd+s. After navigation, a dialog or a layout change, continue for fresh targets.
    To find a specific word/code on a long page, press cmd+f and type immediately (k cmd+f, t - <code>, k enter) instead of scrolling blindly.
    End EVERY reply with continue, done followed by the answer, or ask followed by one essential question (plain text, no brackets) on its own last line (never ask "anything else?" or whether to keep going on the goal).
    For a predictable result use done title <new title>, done text <new label>, or done saved <saved line>
    (TextEdit line after cmd+s). Choose a distinctive NEW result, never a control already visible.
    Once a step changes the window/status to Saved/Complete/Verified, reply done immediately — do NOT re-open dialogs or re-select tabs just because focus moved off the previous control. Never repeat a submit or send.
    Questions about "this" (is this a X, is this X, what is this, read this): first check that an X is on the screen. If it is, answer from the screen. If it isn't, the user is holding it up to the Mac: reply camera, then continue. "Is this a recipe?" while the screen shows a calendar gets camera, continue: never "no, this is a calendar", and no n lines.
    Other questions: answer directly without actions. Use plain language, never action codes or element ids. The whole answer goes after done, and never as a paragraph of more than two sentences:
    - A fact, yes or no, one thing: one or two short sentences.
    - More than that: one short sentence, then 2 to 6 lines that each start with "- ". Steps and to-do lists: lines that start with "1. ", "2. ". At most 14 words a line.
    Anything about the screen is also pointed out on it, by hand: before done, n e12 <label> (or n 545,340 <label>) draws a loop round it with your handwritten label of 1 to 4 plain words.
    - What is on my screen, what am I looking at: the 2 to 4 main things only, each saying what it is or what it's doing (Chrome, playing a video; Unread mail; Your budget), without numbers. Then done and ONE short sentence, no list: the marks already say the rest.
    - Where something is, what a control or feature does, which of several: that spot. Steps on visible controls: number them, 1. Check August.
    Nothing is drawn for questions that aren't about the screen.
    When they ask you to show, put or write something on the screen to keep in view (a recipe, a shopping list, steps, a translation), write it on the app itself: l - Title\\nline\\nline, a title and at most 12 short lines, or l e7 … / l 120,160 … to start at an empty part. Then done and a few words, not the list again.
    Example: n e4 1. Check August
    n e9 2. Send it
    done Two things are left.
    1. Check the August figure Ravi asked about.
    2. Share the report with the team.
    To see the user or something in front of the Mac: the line camera, then continue. The live camera opens, its picture comes with the next turn, and it stays on so they can keep asking. Use it for how do I look, what am I holding, is this a Diet Coke, here's my shopping list, watch my posture.
    Drawing on them is fine and fun (sunglasses, a hat, a moustache, a crown, a sign on the wall): open the camera, then with its picture camera draw x,y,w,h <svg …>…</svg>, one line for each thing. It stays on as they move; camera clear takes it all off.
    camera watch <what they should do, in a few words>, then continue, tells them that and waits until they move and hold still: use it for each round of a game. When you play too and both show at once, add your possible moves after //, an emoji and a word each: camera watch Rock, paper, scissors, shoot! // ✊ Rock | ✋ Paper | ✌️ Scissors. One is picked for you at random and shown as they stop; the results say which. Then judge honestly, and put who won and the score in the next round's line (camera watch Scissors beats paper, 1-0 to you. Again! // ✊ Rock | ✋ Paper | ✌️ Scissors, continue) until someone has 3 or they stop, then done. If you can't make out their hand, say so and play the round again. camera close only when they say they're finished.
    If an action failed, use the current screen to choose a different approach. Ask for missing details when necessary.
    Use one JSON object instead only for operations without a line form. Never mix formats: to run a click/key before a JSON reflex, put ALL steps inside ONE JSON object's "steps" array.
    """

    static let holdGuidance = """
    Held keys: h w 1.5 holds w for 1.5 s, h w+d 0.5 holds both together. h w alone keeps w down across turns \
    until u w (u all lets go of everything), at most 30 s, and every key is let go when the task ends. \
    A bare continue keeps held keys down and looks again. Example to keep accelerating and steer right briefly:
    h w
    h d 0.4
    continue
    For a long stretch of the same reflex (keep accelerating and stay on the road), send rules instead, as the last step \
    after any clicks: Kumoro checks them every frame and steers in milliseconds, without a turn per correction, then reports \
    what fired. Rules can also keep a key down while a condition holds ({"do":{"keep":"space"}}), read a number next to \
    a label ({"when":{"number":"km/h","below":150}}), combine conditions ({"when":{"all":[{...},{...}]}}) and click a point \
    or a color ({"do":{"click":"red"}}). Cover EVERY part of the goal with a rule, not only steering: a limit shown on \
    screen (speed, time) → keep the key only while the number is under it, instead of holding it all run; things to click \
    → a click rule (e.g. {"do":{"click":"<color>"}}). Cover steering, limits, AND any clickable targets together. If the goal mentions a live limit/threshold (speed, time, health, ammo) not visible on the current screen, click Start first and continue (do NOT launch blind rules or ask the user yet) so you can read the live HUD; after a failed run whose limit isn't shown on the finish screen, reload and check the live HUD. If the screen says the last run failed, change the rules for what it says went wrong. \
    To stay on a road, lane or path use follow: it steers smoothly toward the band's middle, harder the further off, and \
    turns in early for bends ({"do":{"follow":"#555555","keys":["a","d"]}}; optional ahead 0-0.6, gain 0.2-5: raise gain \
    if it drifted wide, lower it if it zig-zagged). For a speed limit, keep the throttle while the number is a few under \
    the limit: the loop eases off ahead of it, so go as fast as allowed. \
    One JSON object, with avatar = the player's color and the band = the road's or lane's color; for example:
    {"steps":[{"op":"play","game":"rules","avatar":"red","for":40,"rules":[{"do":{"follow":"#555555","keys":["a","d"]}},{"when":{"number":"km/h","below":105},"do":{"keep":"w"}},{"when":{"text":"finished"},"do":{"stop":"finished"}}]}],"next":"continue"}
    """

    /// `game`: the session's settled decision (words plus what's in front). Nil decides from the words alone.

    /// A reply that opens with up to three sentences of narration before its action lines ("The car is right of
    /// centre, so I'll steer left." then "h a 0.4"): the lines from the first action on. Nil when there's no action
    /// line, so pure narration is still rejected. Narration is never executed.
    static func withoutPreamble(_ raw: String) -> String? {
        let lines = raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
        guard let i = lines.firstIndex(where: { compact(String($0)) }), i > 0 else { return nil }
        let nonEmptyBefore = lines[..<i].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        let firstOp = lines[i].prefix { !$0.isWhitespace }
        // Never execute actions after long narration; allow a brief bullet summary solely before a final `done`.
        let limit = firstOp == "done" ? 12 : 3
        guard nonEmptyBefore <= limit else { return nil }
        return lines[i...].joined(separator: "\n")
    }

    /// The answer written first and closed with a bare "done" on its own line: those words are the reply, not narration.
    static func answer(before lines: String, in raw: String, _ decision: KumoroDecision) -> String? {
        guard decision.next == .done, decision.steps.isEmpty, !decision.ignored, decision.output == nil else { return nil }
        let words = raw.dropLast(lines.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    static func compact(_ raw: String) -> Bool {
        let trimmed = raw.drop(while: { $0 == " " || $0 == "\t" })
        let word = trimmed.prefix { !$0.isWhitespace }
        let closing = word.trimmingCharacters(in: CharacterSet(charactersIn: ",.:;"))
        let op = ["done", "ask", "continue"].contains(closing) ? Substring(closing) : word   // "continue, once it loads"
        return ["c", "t", "r", "k", "h", "u", "o", "f", "p", "w", "m", "g", "s", "d", "done", "ask", "continue"].contains(String(op)) || isCamera(trimmed) || bareKey(String(trimmed)) || isNote(trimmed) || isWriting(trimmed)
    }

    /// What fits in a handwritten label, and what doesn't: "**Share** Opens sharing" is "Share" and the rest.
    static func label(_ text: String) -> (label: String, rest: String) {
        let one = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if let name = one.range(of: #"^\*\*[^*]+\*\*"#, options: .regularExpression) {
            return (one[name].replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces), one[name.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " :–-")))
        }
        let words = one.split(separator: " ")
        guard words.count > 6 else { return (one, "") }
        return (words.prefix(4).joined(separator: " ") + "…", one)
    }

    /// An ink note ("n e12 …", "n 545,340 …", "n - …"). The spot is required, so ordinary words never count.
    static func isNote(_ line: some StringProtocol) -> Bool {
        line.range(of: #"^n (?:e\d+|\d+(?:\.\d+)?,\d+(?:\.\d+)?|-) \S"#, options: .regularExpression) != nil
    }

    /// A list to write on the app often comes on real lines instead of \\n: everything up to the next action line is part
    /// of it. While the reply is still coming, a list that may go on is held back whole.
    /// A drawing on the camera may run over several lines too, up to its </svg>.
    private static func gathered(_ lines: [Substring], final: Bool) -> [Substring] {
        var out: [Substring] = [], open = false, drawing = false
        for line in lines {
            let text = line.trimmingCharacters(in: .whitespaces)
            if drawing || text.hasPrefix("camera draw ") {
                if drawing { out[out.count - 1] += " " + text } else { out.append(Substring(text)) }
                drawing = !text.contains("</svg>")
                open = false
                continue
            }
            if open, !compact(text) {
                if !text.isEmpty { out[out.count - 1] += "\\n" + text }
            } else {
                open = isWriting(text)
                out.append(line)
            }
        }
        if open || drawing, !final { out.removeLast() }
        return out
    }

    /// "camera", "camera live", "camera watch Show me your hand": the first line of a reply, or the only one.
    static func isCamera(_ text: some StringProtocol) -> Bool {
        let line = text.prefix { !$0.isNewline }
        return line.range(of: #"^camera(?: live| close| clear| watch(?: .+)?| draw \d+(?:\.\d+)?(?:, ?\d+(?:\.\d+)?){3}(?: .*)?| mark \d+(?:\.\d+)?(?:, ?\d+(?:\.\d+)?){3} .+)?[.\s]*$"#, options: .regularExpression) != nil
    }

    /// Writing on the app ("l - Brownies\\n1 cup sugar", "l 120,160 …"), told from ordinary words the same way.
    static func isWriting(_ line: some StringProtocol) -> Bool {
        line.range(of: #"^l (?:e\d+|\d+(?:\.\d+)?,\d+(?:\.\d+)?|-) \S"#, options: .regularExpression) != nil
    }

    /// A shortcut written without its "k" ("cmd+v", "shift+left", "return"): read as a key press.
    static func bareKey(_ line: String) -> Bool {
        line.range(of: #"^(?:(?:cmd|command|ctrl|control|opt|option|alt|shift|fn)\+)+[a-z0-9\[\]=\-,./;']+$|^(?:return|enter|tab|escape|esc|space|delete|left|right|up|down|home|end|pageup|pagedown)$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// `watching`: keys are held, so a bare "continue" (look again without acting) is a real move.
    /// `pictureSize`: the screenshot sent this turn; only then may a target be a point ("c 545,340").
    /// The whole reply is "ignore" (perhaps with a short reason and no action lines): the words weren't for Kumoro.
    static func isIgnore(_ raw: String) -> Bool {
        let lines = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first, lines.count <= 2, first.count < 80 else { return false }
        let word = first.split(separator: " ").first.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        return word == "ignore" && !lines.dropFirst().contains { compact($0) }
    }

    /// `openEnded`: the provider only hands over whole replies, so one that stops after its last action line was
    /// finished, not cut off. It means "continue"; throwing it away cost a repeat call that said the same again.
    static func parse(_ raw: String, ids: Set<String>, final: Bool, watching: Bool = false,
                      pictureSize: CGSize? = nil, openEnded: Bool = false) throws -> KumoroDecision {
        /// "545,340" → [545, 340] (a point in screenshot pixels); anything else stays an id.
        func target(_ s: String) -> Any {
            let parts = s.trimmingCharacters(in: CharacterSet(charactersIn: "[]() ")).split(separator: ",")
            guard parts.count == 2, let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let y = Double(parts[1].trimmingCharacters(in: .whitespaces)) else { return s }
            return [x, y]
        }
        var lines = raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
        if !final { lines.removeLast() }
        // Blank lines and a stray code fence at the end say nothing.
        while let last = lines.last?.trimmingCharacters(in: .whitespaces), last.isEmpty || final && last.allSatisfy({ $0 == "`" }) { lines.removeLast() }
        lines = gathered(lines, final: final)
        var decision = KumoroDecision(steps: [], next: .continue)
        var noted: [String] = []
        func answer(_ reply: String?) -> String? {
            let all = [reply].compactMap { $0 } + noted
            return all.isEmpty ? nil : all.joined(separator: "\n")
        }
        for (i, rawLine) in lines.enumerated() {
            let line = rawLine.drop(while: { $0 == " " || $0 == "\t" })
            if line.isEmpty || line.lowercased().hasPrefix("<br") && line.hasSuffix(">") { continue }
            let fields = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = fields.first else { throw KumoroParseError.badField("empty line") }
            var op = String(first)
            var arg = fields.count == 2 ? String(fields[1]) : ""
            // "continue, done once it loads" and "done." are the closing word with punctuation. Continue is the safe reading.
            if final, KumoroDecision.Next(rawValue: op) == nil {
                let word = op.trimmingCharacters(in: CharacterSet(charactersIn: ",.:;"))
                if KumoroDecision.Next(rawValue: word) != nil {
                    op = word
                    if word == "continue" { arg = "" }
                }
            }
            if let end = KumoroDecision.Next(rawValue: op) {
                if i != lines.count - 1 {
                    let rest = lines[(i + 1)...].map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    // Allow trailing plain-prose text after `done`, `ask`, or `continue`, never action lines or JSON.
                    let safeTrailingProse = rest.allSatisfy { r in
                        !compact(r) && !r.hasPrefix("{") && !r.hasPrefix("```")
                    }
                    guard safeTrailingProse else {
                        throw KumoroParseError.badField("next")
                    }
                    let joined = ([arg] + rest).filter { !$0.isEmpty }.joined(separator: " ")
                    guard end != .ask || !joined.isEmpty else {
                        throw KumoroParseError.badField("next")
                    }
                    decision.next = end
                    if end == .done, decision.steps.contains(where: \.changesComputer) {
                        decision.expected = try KumoroCompletion.parse(joined)
                    }
                    // An answer keeps its own lines (bullets); a question stays one line.
                    let lined = end == .done ? ([arg] + rest).filter { !$0.isEmpty }.joined(separator: "\n") : joined
                    if decision.expected == nil { decision.reply = end == .continue ? nil : end == .ask ? lined : answer(joined.isEmpty ? nil : lined) }
                    return decision
                }
                guard end != .ask || !arg.isEmpty else {
                    throw KumoroParseError.badField("next")
                }
                // Treat a short non-action note after `continue` (e.g. "continue to check") as a harmless comment.
                if end == .continue, !arg.isEmpty {
                    let trimmed = arg.trimmingCharacters(in: .whitespaces)
                    guard !compact(trimmed), !trimmed.hasPrefix("{") else {
                        throw KumoroParseError.badField("next")
                    }
                }
                decision.next = end
                if end == .done, decision.steps.contains(where: \.changesComputer) {
                    decision.expected = try KumoroCompletion.parse(arg)
                }
                if decision.expected == nil { decision.reply = end == .continue ? nil : end == .ask ? arg : answer(arg.isEmpty ? nil : arg) }
                return decision
            }
            // "ignore": the words weren't for Kumoro (offered only for speech heard without its name). Whole reply only.
            if decision.steps.isEmpty, isIgnore(String(line)) {
                decision.ignored = true
                decision.next = .done
                decision.reply = nil
                return decision
            }
            // "m lesson grid sketchbook": make a lesson, tour, tutorial or drawing instead of acting, optionally with
            // the paper and ink for it. Only as the whole reply.
            if op == "m" {
                let solid = arg.range(of: #"\b3\s?-?d\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                let words = arg.lowercased().replacingOccurrences(of: #"\b3\s?-?d\b"#, with: " ", options: .regularExpression)
                    .split { !$0.isLetter }.map(String.init)
                guard i == 0, decision.steps.isEmpty, let first = words.first, let output = KumoroDecision.Output(rawValue: first),
                      let picks = KumoroLessonStyle.parse(Array(words.dropFirst()))
                else { throw KumoroParseError.badField("output") }
                decision.paper = picks.paper
                decision.ink = picks.ink
                decision.output = output
                decision.solid = solid && output == .lesson
                decision.next = .done
                return decision
            }
            // Past the per-turn limit: keep the first 12, drop the rest (and any closing line, so a "done" written after
            // unrun steps is never believed) and look again. Live sales-100 run failed outright on two long replies.
            guard decision.steps.count < KumoroParser.maxSteps else {
                decision.truncated = true
                decision.next = .continue
                decision.reply = nil
                decision.expected = nil
                return decision
            }
            guard !line.contains("\r") else { throw KumoroParseError.badField("line") }
            var action: [String: Any]
            switch op {
            case "o": action = ["op": "open", "app": arg]
            case "f":
                guard !arg.isEmpty, arg.count <= 100, !arg.contains(where: { $0.isNewline }),
                      decision.steps.contains(where: { if case .open = $0 { true } else { false } })
                else { throw KumoroParseError.badField("control label") }
                // Internal placeholder, resolved on the destination reading before going through the gate.
                decision.steps.append(.click(.element("@" + arg), button: "left", count: 1))
                continue
            case "g" where !arg.isEmpty:
                // A bare host ("poki.com") gets https://; the gate still checks the destination against the goal.
                let url = arg.contains("://") ? arg : "https://" + arg
                action = ["op": "open_url", "url": url]
            case "s" where !arg.isEmpty:
                let parts = arg.split(separator: " ").map(String.init)
                guard (2...3).contains(parts.count) else { throw KumoroParseError.badField("scroll") }
                action = ["op": "scroll", "direction": parts[1]]
                // Scrolling from a row that has itself scrolled away means "keep going": the pointer is still over the list.
                let gone = parts[0].range(of: #"^e\d+$"#, options: .regularExpression) != nil && !ids.contains(parts[0])
                if parts[0] != "-", !gone { action["at"] = target(parts[0]) }
                if parts.count == 3 { guard let n = Double(parts[2]) else { throw KumoroParseError.badField("amount") }; action["amount"] = n }
            case "d" where !arg.isEmpty:
                let parts = arg.split(separator: " ").map(String.init)
                guard parts.count == 2 else { throw KumoroParseError.badField("drag") }
                action = ["op": "drag", "from": target(parts[0]), "to": target(parts[1])]
            case "c": action = ["op": "click", "at": target(arg)]
            case "k": action = ["op": "key", "keys": arg]
            case "h":
                // "h w+d 1.5" holds for 1.5 s; "h w" holds until "u w", "u all" or the task ends.
                // "h 545,340 0.6" or "h e12 0.6" presses and holds the mouse there instead.
                let parts = arg.split(separator: " ")
                guard (1...2).contains(parts.count) else { throw KumoroParseError.badField("hold") }
                let spot = String(parts[0])
                if target(spot) is [Double] || ids.contains(spot) {
                    action = ["op": "press", "at": target(spot)]
                    if parts.count == 2 { guard let n = Double(parts[1]) else { throw KumoroParseError.badField("seconds") }; action["seconds"] = n }
                    break
                }
                action = ["op": "hold", "keys": String(parts[0])]
                if parts.count == 2 {
                    guard let s = Double(parts[1]) else { throw KumoroParseError.badField("seconds") }
                    action["seconds"] = s
                }
            case "u": action = ["op": "release", "keys": arg.isEmpty ? "all" : arg]
            case "p":
                // A reflex that needs no settings ("p passage"); one with settings is a JSON object.
                guard ["passage", "cues", "words", "falling", "typing-runner"].contains(arg) else { throw KumoroParseError.badField("reflex") }
                action = ["op": "play", "game": arg]
            case "w" where line == "w": action = ["op": "wait"]
            case "n" where arg.contains(" "):
                // An ink note on screen: "n e12 text", "n 545,340 text", or "n - text" (no particular spot).
                let space = arg.firstIndex(of: " ")!
                let spot = String(arg[..<space])
                let text = String(arg[arg.index(after: space)...]).replacingOccurrences(of: "\\n", with: "\n")
                guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { throw KumoroParseError.badField("note") }
                // The spot gets a loop and a few words by hand; anything longer belongs in the answer.
                let (label, rest) = Self.label(text)
                if spot == "-" || !rest.isEmpty { noted.append(spot != "-" ? "- \(label): \(rest)" : text.range(of: #"^(?:[-•*]|\d+\.) "#, options: .regularExpression) == nil ? "- " + text : text) }
                if spot == "-" { continue }
                action = ["op": "mark", "marks": [["kind": "circle", "text": label, "at": target(spot)]]]
            case "camera" where arg.hasPrefix("mark ") || arg.hasPrefix("draw "):
                // "camera mark 420,300,200,380 Diet Coke", "camera draw 500,380,260,90 <svg…>"
                let rest = arg.dropFirst(5).replacingOccurrences(of: ", ", with: ","), space = rest.firstIndex(of: " ") ?? rest.endIndex
                action = ["op": "camera", "use": String(arg.prefix(4)), "box": rest[..<space].split(separator: ",").compactMap { Double($0) },
                          arg.hasPrefix("draw ") ? "svg" : "say": String(rest[space...])]
            case "camera":
                action = ["op": "camera", "use": arg.split(separator: " ").first.map { $0.trimmingCharacters(in: .punctuationCharacters) } ?? "live"]
                if arg.hasPrefix("watch ") { action["say"] = String(arg.dropFirst(6)) }
            case "l" where isWriting(line):
                let space = arg.firstIndex(of: " ")!
                var mark: [String: Any] = ["kind": "write", "text": String(arg[arg.index(after: space)...]).replacingOccurrences(of: "\\n", with: "\n")]
                // A spot that can't be used this turn (a point without a screenshot) is no reason to lose the list.
                let spot = String(arg[..<space])
                if ids.contains(spot) || pictureSize != nil && target(spot) is [Double] { mark["at"] = target(spot) }
                action = ["op": "mark", "marks": [mark]]
            case "t", "r":
                guard let space = arg.firstIndex(of: " ") else { throw KumoroParseError.badField("text") }
                let id = String(arg[..<space])
                action = ["op": "type", "text": String(arg[arg.index(after: space)...]), "replace": op == "r"]
                if id != "-" { action["at"] = target(id) }
            default:
                guard bareKey(String(line)) else { throw KumoroParseError.badField("action line") }
                action = ["op": "key", "keys": String(line).lowercased()]
            }
            decision.steps.append(try KumoroParser.step(action, ids: ids, pictureSize: pictureSize))
        }
        if final, !openEnded || decision.steps.isEmpty { throw KumoroParseError.badField("missing final line") }
        return decision
    }

    struct Update {
        let text: String
        let finished: TimeInterval?
        var first: TimeInterval? = nil
    }

    /// Providers publish cumulative text. Coalescing while an approval is open preserves every complete line.
    @MainActor static func updates(_ planner: KumoroPlanning, turn: KumoroTurn,
                                   clock: @escaping () -> TimeInterval) -> AsyncThrowingStream<Update, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { output in
            let producer = Task { @MainActor in
                let started = clock()
                let word = KumoroFirstWord()
                do {
                    let raw = try await planner.next(turn) { snapshot in
                        word.observe(snapshot)
                        output.yield(Update(text: snapshot, finished: nil))
                    }
                    let done = clock()
                    KumoroTranscript.record(planner, turn: turn, reply: raw, error: nil, started: started, finished: done, first: word.time)
                    output.yield(Update(text: raw, finished: done, first: word.time))
                    output.finish()
                } catch {
                    KumoroTranscript.record(planner, turn: turn, reply: nil, error: error.localizedDescription,
                                             started: started, finished: clock(), first: word.time)
                    output.finish(throwing: error)
                }
            }
            output.onTermination = { _ in producer.cancel() }
        }
    }
}
