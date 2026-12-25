import Foundation
import CoreGraphics

// KUMORO: a hands-free session. You state a goal by voice or text; Kumoro watches the screen, operates the
// mouse and keyboard, draws on screen, pauses before consequential actions and yields to clicks, drags, scrolling or typing.
// The app owns perception and control. Headless Claude (`claude -p`) proposes validated steps as JSON or compact lines.

/// Where a session is. Pause and Stop work from every phase.
enum KumoroPhase: String, Equatable {
    case off, ready, listening, thinking, working, pointing, awaitingApproval, paused

    /// The word on the pill under the orb.
    var pill: String {
        switch self {
        case .off: "Off"
        case .ready: "Ready"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .working: "Working"
        case .pointing: "Showing"
        case .awaitingApproval: "Needs you"
        case .paused: "Paused"
        }
    }
}

/// What the session is allowed to do. The composer's permission control.
/// How Kumoro helps with a request. Auto picks per request from what was asked.
enum KumoroMode: String, CaseIterable, Identifiable, Codable {
    case auto
    /// Does it for you (hands-free computer use).
    case act
    /// Kumoro's tutorial: numbered steps drawn on the screen; you click, it waits and shows the next one. Never acts.
    case teach
    /// Kumoro's pen: sketches, annotates and explains on the screen in ink. Never acts.
    case draw
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "Auto"
        case .act: "Do it"
        case .teach: "Teach me"
        case .draw: "Draw"
        }
    }
    var symbol: String {
        switch self {
        case .auto: "sparkles"
        case .act: "cursorarrow.click.2"
        case .teach: "graduationcap"
        case .draw: "pencil.and.scribble"
        }
    }
    /// Whether Kumoro may click, type or open things in this mode.
    var acts: Bool { self == .act || self == .auto }

    /// How Teach mode teaches this request.
    enum TeachStyle { case tutorial, tour, lesson }

    /// tour: annotate the screen one part at a time. lesson: a drawn, narrated lesson on a topic.
    /// tutorial: point at each control and wait while you do it. The model picks one (see KumoroDecision.Output).
    /// Teach mode explaining the screen (a tour).
    static let tourNote = """
    MODE: TEACH, EXPLAINING THE SCREEN. Explain what's on screen like a tutor pointing at it: ONE part per reply, the \
    most important first. Never click, type, scroll or act. Each reply: ONE mark step whose first mark is \
    {"kind":"step","at":<that part's element>,"text":"<its name, at most 4 words>"} (add a box or highlight around a \
    bigger area only when it helps), "say" = ONE spoken sentence of at most 18 words explaining that part, \
    "next":"continue". Earlier marks stay on screen: never repeat a part. After 3 to 6 parts, "next":"done" with no \
    steps and a one-line takeaway "reply" of at most 14 words.
    """

    /// Extra instructions for the planner in this mode (nil when acting).
    var note: String? {
        switch self {
        case .auto, .act: nil
        case .teach: """
            MODE: TEACH (a tutorial). The user wants to learn to do this themselves. Never click, type, press keys, scroll, \
            drag or open anything for them. Each reply: ONE mark step whose first mark is {"kind":"step","at":<the one control \
            to use next>,"text":"<what to do, under 6 words>"} (add an arrow or highlight only when it helps), "say" = that \
            instruction, "next":"continue". The host waits until the user does it, then gives you a fresh look. If they did \
            something else, guide them back. Typing: tell them what to type in the step text. When the goal is reached on \
            screen, "next":"done" with a one-line "reply".
            """
        case .draw: """
            MODE: DRAW. Answer by drawing on the screen, like a person with a pen on a clear sheet laid over it. Never click \
            or type. Use {"op":"sketch","svg":"<svg viewBox=\\"0 0 W H\\" xmlns=\\"http://www.w3.org/2000/svg\\">…</svg>"} \
            with W and H = the screenshot size and coordinates in screenshot pixels. Use path, circle, ellipse, line, polyline, \
            polygon, rect and text (one <text> per line, font-size 16–48); stroke-width 3–8, stroke-linecap round; see-through \
            fills (fill-opacity 0.15–0.35). Pictures: clear and recognizable. Annotating or explaining the screen: use the \
            element positions; numbered circles beside controls, arrows to them, boxes around areas, short labels in nearby \
            empty space, never over the text they describe. Adding to what's on screen: draw only the new part, exactly on it. \
            Colors that show over the screen, e.g. #FF4D6D #FFD166 #06D6A0 #4CC9F0 #FFFFFF #B388FF. No style, defs, \
            gradients, filters, images or scripts. It is rendered as a sketchbook: outlines are inked by hand and gone \
            over twice, any fill becomes pencil hatching, translucent strokes become highlighter, and each <text> is \
            written on a paper note. So draw like an illustrator: confident outlines, a few hatched fills for shading \
            and depth, short labels. "say" = one short spoken sentence, "next":"done".
            """
        }
    }
}

enum KumoroPermission: String, CaseIterable, Identifiable, Codable {
    /// Act freely; pause with a countdown before send, delete, purchase and other consequential steps.
    case pauseOnRisk
    /// Ask before every action.
    case askEveryTime
    /// Look, answer, point and draw on screen only. Never clicks or types.
    case observeOnly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pauseOnRisk: "Pause before risky steps"
        case .askEveryTime: "Ask for approval"
        case .observeOnly: "Watch and point only"
        }
    }
    var symbol: String {
        switch self {
        case .pauseOnRisk: "hand.raised"
        case .askEveryTime: "checkmark.shield"
        case .observeOnly: "eye"
        }
    }
}

/// Speed tiers, mapped to Claude models run through `claude -p`.
enum KumoroSpeed: String, CaseIterable, Identifiable, Codable {
    case fastest, standard, deep
    var id: String { rawValue }
    /// The CLI alias; the CLI resolves it to the newest model of that family and reports the exact id.
    var modelAlias: String {
        switch self {
        case .fastest: "haiku"
        case .standard: "sonnet"
        case .deep: "opus"
        }
    }
    var title: String {
        switch self {
        case .fastest: "Fastest"
        case .standard: "Default"
        case .deep: "Deep"
        }
    }
    var family: String {
        switch self {
        case .fastest: "Claude Haiku"
        case .standard: "Claude Sonnet"
        case .deep: "Claude Opus"
        }
    }
}

/// The Claude models Claude Code can run for Kumoro: a family, where Claude Code decides the version, or an exact one.
enum KumoroClaudeModels {
    /// Exact versions, each tried with the CLI (2.1.346). Its family names lag: "sonnet" still ran Sonnet 5.5.
    static let exact = ["claude-haiku-5-5", "claude-sonnet-5-6", "claude-sonnet-5-5", "claude-opus-5-6", "claude-opus-5-5"]

    /// The speed an exact version belongs to, for the rules and labels that go by speed.
    static func speed(of id: String) -> KumoroSpeed {
        id.contains("haiku") ? .fastest : id.contains("sonnet") ? .standard : .deep
    }

    /// "claude-sonnet-5-6" → "Sonnet 5.6"
    static func name(_ id: String) -> String {
        let full = KumoroSession.pretty(id)
        return full.hasPrefix("Claude ") ? String(full.dropFirst(7)) : full
    }

    /// A family's menu line, with the version Claude Code last ran for it once that's known.
    static func title(_ speed: KumoroSpeed, versions: [String: String]) -> String {
        let family = speed.family.replacingOccurrences(of: "Claude ", with: "")
        let what = switch speed { case .fastest: "fastest"; case .standard: "balanced"; case .deep: "deepest" }
        return "\(family) · \(what)" + (versions[speed.modelAlias].map { " (now \(name($0)))" } ?? "")
    }
}

/// Where a step acts: a host-issued element id ("e12") or a point in the screenshot it was given.
enum KumoroTarget: Equatable {
    case element(String)
    case point(CGPoint)
}

/// An on-screen drawing (overlay), never a change to the app.
struct KumoroMark: Equatable {
    enum Kind: String { case circle, arrow, highlight, underline, text, box, check, step, write }
    var kind: Kind
    var target: KumoroTarget?
    var text: String?
}

/// One step the model proposes. The host validates and runs it; the model never runs anything itself.
enum KumoroStep: Equatable {
    case click(KumoroTarget, button: String, count: Int)
    case type(KumoroTarget?, text: String, replace: Bool)
    case key(String)
    /// Holds keys down together ("w+d"): for `seconds`, or until released when nil (see KumoroHeldKeys).
    case hold(String, seconds: Double?)
    /// Lets go of held keys ("w", "w+d" or "all").
    case release(String)
    case scroll(KumoroTarget?, direction: String, amount: Int)
    case drag(from: KumoroTarget, to: KumoroTarget)
    /// Press and hold the left mouse button at a target (one-button games, long-press menus), 0.05–3 s.
    case press(KumoroTarget, seconds: Double)
    case draw(points: [CGPoint])
    case open(String)
    case openURL(String)
    case screenshot(CGRect?)
    case copyScreenshot
    case pasteScreenshot
    case wait(Double)
    case mark([KumoroMark])
    /// A free drawing in Kumoro's ink over the screen: SVG in screenshot pixels.
    case sketch(String)
    /// The Mac's live camera; its picture goes with the next turn. `say`: what to tell the user before watching.
    case camera(KumoroCameraUse, say: String? = nil)
    /// Circle and name something in the camera picture (its pixels); the mark follows it.
    case cameraMark(CGRect, String)
    /// Draw something on them in the camera view (sunglasses, a hat); it stays on as they move.
    case cameraDraw(CGRect, svg: String)
    case clearMarks
    case style(background: String?, text: String?)
    case speed(Double)
    case rule(trigger: String, then: String)
    /// A local controller and its validated playfield.
    case play(String, setup: KumoroGamePlan = .init())

    var isScreenshotAction: Bool {
        switch self {
        case .screenshot, .copyScreenshot, .pasteScreenshot: true
        default: false
        }
    }

    /// Games the real-time engine can play.
    static let realtimeGames = Set(KumoroGamePlan.Kind.allCases.map(\.rawValue))

    /// Steps that change the app or computer (everything except drawing, waiting and session settings).
    var changesComputer: Bool {
        switch self {
        case .mark, .sketch, .camera, .cameraMark, .cameraDraw, .clearMarks, .wait, .style, .speed, .rule: false
        default: true
        }
    }

    /// Mouse or keyboard input that lands wherever the screen reading said it would.
    /// Opening an app or a link starts somewhere new and is checked by its own path.
    var sendsInput: Bool {
        switch self {
        case .screenshot, .pasteScreenshot, .click, .type, .key, .hold, .scroll, .drag, .draw: true
        default: false   // releasing held keys must always go through
        }
    }

    /// The step's kind for logs, without its text or target.
    var kindName: String {
        switch self {
        case .screenshot: "screenshot"
        case .copyScreenshot: "copy screenshot"
        case .pasteScreenshot: "paste screenshot"
        case .click: "click"
        case .type: "type"
        case .key: "key"
        case .hold: "hold"
        case .release: "release"
        case .scroll: "scroll"
        case .drag: "drag"
        case .press: "press"
        case .draw: "draw"
        case .open: "open app"
        case .openURL: "open link"
        case .wait: "wait"
        default: "other"
        }
    }
}

/// The whole reply for one turn.
struct KumoroDecision: Equatable {
    enum Next: String { case `continue`, done, ask }
    /// Short narration shown on the pill and spoken if voice is on ("Opening Gmail").
    var say: String?
    /// The answer or on-screen text reply for the user.
    var reply: String?
    var steps: [KumoroStep]
    var next: Next
    var expected: KumoroCompletion? = nil
    /// The reply had more action lines than one turn allows; only the first `KumoroParser.maxSteps` are kept.
    var truncated = false
    /// The model judged that the words weren't for it (only offered for overheard speech).
    var ignored = false
    /// The model's choice of what to make instead of acting: a lesson, a screen tour, a tutorial or a drawing.
    var output: Output? = nil
    /// With an output, the model may pick the look for this request: a lesson paper and an ink style.
    var paper: KumoroPaper? = nil
    var ink: DrawingStyle? = nil
    /// "m lesson 3d": taught around a 3D model.
    var solid = false

    /// Some providers echo the optional reply delimiters. Preserve literal arrays and links.
    static func plainReply(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "[", text.last == "]" else { return text }
        let body = text.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.contains("["), !body.contains("]"), body.first?.isLetter == true,
              body.contains(" "), body.last.map({ ".?!…".contains($0) }) == true else { return text }
        return body
    }

    /// Detect a request for manual input without ever turning model prose into executable actions.
    static func requestsManualAction(_ text: String) -> Bool {
        let windowRequest = #"(?i)\b(?:bring|move|switch|focus|activate|open|show)\b.{0,90}\b(?:to (?:the )?front|forward|yourself|for me|window into view)\b|\b(?:can you|could you|please|you need to|you'll need to) (?:switch to|focus|activate|bring|open (?:the )?\w+ window)\b"#
        if text.range(of: windowRequest, options: .regularExpression) != nil { return true }
        let lead = #"(?i)(?:^|[.!?\n:,]\s*|\b(?:can you|could you|would you|you can|you should|you need to|you['’]ll need to|I need you to|please|then|now|go ahead and)\s+)"#
        let action = #"(?:please\s+)?(?:double[- ]|right[- ])?(?:click|tap|press|scroll|select|type|drag|hover|open the (?:menu|three dots|more options))\b"#
        return text.range(of: lead + action, options: .regularExpression) != nil
    }

    var requestsManualAction: Bool {
        if [say, reply].compactMap({ $0 }).contains(where: Self.requestsManualAction) { return true }
        return steps.contains { step in
            guard case .mark(let marks) = step else { return false }
            return marks.compactMap(\.text).contains(where: Self.requestsManualAction)
        }
    }

    enum Output: String, CaseIterable { case lesson, tour, tutorial, draw, live }
}

enum KumoroParseError: Error, Equatable, LocalizedError {
    case notJSON, notObject, unknownKey(String), badField(String), unknownOp(String), tooManySteps, empty
    var errorDescription: String? {
        switch self {
        case .notJSON: "The model's reply wasn't JSON."
        case .notObject: "The model's reply wasn't one JSON object."
        case .unknownKey(let k): "The model used an unknown field “\(k)”."
        case .badField(let f): "The model gave a bad value for “\(f)”."
        case .unknownOp(let o): "The model asked for an unsupported step “\(o)”."
        case .tooManySteps: "The model proposed too many steps at once."
        case .empty: "The model's reply was empty."
        }
    }
}

/// Strict parser for the model's reply. Unknown fields, unknown ops, bad ids and truncated output are rejected,
/// so nothing is ever run from a partial or malformed turn.
enum KumoroParser {
    /// Long-horizon replies are welcome (a whole form, a sheet of rows): every step still passes the gate and the
    /// stale-target checks as it runs. This is only a backstop; past it the reply is cut and Kumoro looks again.
    static let maxSteps = 200
    static let topKeys: Set<String> = ["say", "reply", "steps", "next", "expect", "output", "paper", "ink", "model"]

    /// The JSON object in a reply: the whole text, or the first complete object when the model wrapped it in
    /// prose or a code fence. Trailing commas are dropped. Anything else stays rejected.
    static func objectText(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        func object(_ s: String) -> Bool {
            guard let d = s.data(using: .utf8) else { return false }
            return (try? JSONSerialization.jsonObject(with: d)) is [String: Any]
        }
        if t.hasPrefix("{"), t.hasSuffix("}"), object(t) { return t }
        var start = t.startIndex
        while let a = t[start...].firstIndex(of: "{") {
            if let candidate = balanced(t, from: a) {
                if object(candidate) { return candidate }
                let repaired = withoutTrailingCommas(candidate)
                if object(repaired) { return repaired }
            }
            start = t.index(after: a)
        }
        // Old behavior for diagnostics: the outermost braces (the parser then reports it isn't valid JSON).
        guard let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}"), a < b else { return nil }
        return String(t[a...b])
    }

    /// The `{…}` that starts at `a`, matching braces outside JSON strings.
    static func balanced(_ t: String, from a: String.Index) -> String? {
        var depth = 0, inString = false, escaped = false
        var i = a
        while i < t.endIndex {
            let c = t[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            } else if c == "\"" { inString = true }
            else if c == "{" { depth += 1 }
            else if c == "}" {
                depth -= 1
                if depth == 0 { return String(t[a...i]) }
            }
            i = t.index(after: i)
        }
        return nil
    }

    /// `[1, 2,]` → `[1, 2]`, outside strings only.
    static func withoutTrailingCommas(_ t: String) -> String {
        var out = "", inString = false, escaped = false, pendingComma = false, gap = ""
        for c in t {
            if inString {
                out.append(c)
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            if pendingComma {
                if c.isWhitespace { gap.append(c); continue }
                if c != "}" && c != "]" { out.append(",") }
                out += gap
                pendingComma = false
                gap = ""
            }
            if c == "," { pendingComma = true; continue }
            if c == "\"" { inString = true }
            out.append(c)
        }
        if pendingComma { out.append(",") }
        return out + gap
    }

    /// A reply that is only prose: no JSON object and no action line. It can be shown to the user as a reply
    /// (and never executed). Nil when it looks like a broken action reply.
    static func prose(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 2000, !t.contains("{"), !t.contains("```") else { return nil }
        let lines = t.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !lines.contains(where: { KumoroLines.compact($0) }) else { return nil }
        let joined = lines.filter { !$0.isEmpty }.joined(separator: " ")
        return joined.count > 600 ? String(joined.prefix(600)) + "…" : joined
    }

    /// Element ids the host issued for this turn; `points` is the screenshot size when a picture was sent (points
    /// may be used only then, and only inside it).
    static func parse(_ raw: String, ids: Set<String>, pictureSize: CGSize?) throws -> KumoroDecision {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw KumoroParseError.empty }
        guard let text = objectText(raw), let data = text.data(using: .utf8) else { throw KumoroParseError.notJSON }
        guard let any = try? JSONSerialization.jsonObject(with: data) else { throw KumoroParseError.notJSON }
        guard let o = any as? [String: Any] else { throw KumoroParseError.notObject }
        for k in o.keys where !topKeys.contains(k) { throw KumoroParseError.unknownKey(k) }
        func str(_ v: Any?, _ name: String) throws -> String? {
            guard let v, !(v is NSNull) else { return nil }
            guard let s = v as? String else { throw KumoroParseError.badField(name) }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let say = try str(o["say"], "say")
        let reply = try str(o["reply"], "reply")
        let nextRaw = try str(o["next"], "next") ?? "done"
        guard let next = KumoroDecision.Next(rawValue: nextRaw) else { throw KumoroParseError.badField("next") }
        let rawSteps = o["steps"] ?? []
        guard let list = rawSteps as? [Any] else { throw KumoroParseError.badField("steps") }
        guard list.count <= maxSteps else { throw KumoroParseError.tooManySteps }
        let steps = try list.map { try step($0, ids: ids, pictureSize: pictureSize) }
        if steps.count > 1, steps.contains(where: {
            switch $0 { case .screenshot, .copyScreenshot, .pasteScreenshot: true; default: false }
        }) { throw KumoroParseError.badField("screenshot requires a separate turn") }
        var decision = KumoroDecision(say: say, reply: reply, steps: steps, next: next)
        if let raw = try str(o["output"], "output") {
            guard let output = KumoroDecision.Output(rawValue: raw.lowercased()), steps.isEmpty else { throw KumoroParseError.badField("output") }
            decision.output = output
            let shape = try str(o["model"], "model")
            decision.solid = output == .lesson && shape?.lowercased().replacingOccurrences(of: "-", with: "").contains("3d") == true
            if let p = try str(o["paper"], "paper") {
                guard let paper = KumoroPaper.named(p) ?? (p.lowercased() == "sketchbook" ? .sketchpad : nil) else { throw KumoroParseError.badField("paper") }
                decision.paper = paper
            }
            if let i = try str(o["ink"], "ink") {
                guard let ink = DrawingStyle.named(i) else { throw KumoroParseError.badField("ink") }
                decision.ink = ink
            }
        } else if o["paper"] != nil || o["ink"] != nil { throw KumoroParseError.badField("output") }
        // Only useful with steps to check. On a plain "done" it's a spare note: Codex adds one to every finish, and
        // refusing the whole reply for it failed every task at the last word. The ordinary final look still applies.
        if let raw = try str(o["expect"], "expect"), next == .done, steps.contains(where: \.changesComputer) {
            decision.expected = (try? KumoroCompletion.parse(raw)) ?? nil
        }
        return decision
    }

    static func target(_ v: Any?, _ field: String, ids: Set<String>, pictureSize: CGSize?) throws -> KumoroTarget? {
        guard let v, !(v is NSNull) else { return nil }
        if let s = v as? String {
            let id = s.hasPrefix("#") ? "e" + s.dropFirst() : s
            guard ids.contains(id) else { throw KumoroParseError.badField(field) }
            return .element(id)
        }
        if let a = v as? [Any], a.count == 2, let x = (a[0] as? NSNumber)?.doubleValue, let y = (a[1] as? NSNumber)?.doubleValue {
            guard let size = pictureSize, x >= 0, y >= 0, x <= size.width, y <= size.height else { throw KumoroParseError.badField(field) }
            return .point(CGPoint(x: x, y: y))
        }
        throw KumoroParseError.badField(field)
    }

    static func step(_ v: Any, ids: Set<String>, pictureSize: CGSize?) throws -> KumoroStep {
        guard let s = v as? [String: Any], let op = s["op"] as? String else { throw KumoroParseError.badField("op") }
        func allow(_ keys: Set<String>) throws {
            for k in s.keys where k != "op" && !keys.contains(k) { throw KumoroParseError.unknownKey(k) }
        }
        func t(_ k: String) throws -> KumoroTarget? { try target(s[k], k, ids: ids, pictureSize: pictureSize) }
        func need(_ k: String) throws -> KumoroTarget {
            guard let v = try t(k) else { throw KumoroParseError.badField(k) }
            return v
        }
        func text(_ k: String) throws -> String {
            guard let v = s[k] as? String else { throw KumoroParseError.badField(k) }
            return v
        }
        func num(_ k: String) -> Double? { (s[k] as? NSNumber)?.doubleValue }
        switch op {
        case "screenshot":
            try allow(["rect"])
            guard let size = pictureSize else { throw KumoroParseError.badField("picture") }
            guard let raw = s["rect"] else { return .screenshot(nil) }
            guard let a = raw as? [Double], a.count == 4, a[2] > 0, a[3] > 0 else {
                throw KumoroParseError.badField("rect")
            }
            let rect = CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
            guard CGRect(origin: .zero, size: size).contains(rect) else { throw KumoroParseError.badField("rect") }
            return .screenshot(rect)
        case "copy_screenshot":
            try allow([])
            return .copyScreenshot
        case "paste_screenshot":
            try allow([])
            return .pasteScreenshot
        case "click":
            try allow(["at", "button", "count"])
            let button = (s["button"] as? String) ?? "left"
            guard ["left", "right"].contains(button) else { throw KumoroParseError.badField("button") }
            let count = Int(num("count") ?? 1)
            guard (1...3).contains(count) else { throw KumoroParseError.badField("count") }
            return .click(try need("at"), button: button, count: count)
        case "type":
            try allow(["at", "text", "replace"])
            let value = try text("text")
            guard !value.isEmpty, value.count <= 4000 else { throw KumoroParseError.badField("text") }
            return .type(try t("at"), text: value, replace: (s["replace"] as? Bool) ?? false)
        case "key":
            try allow(["keys"])
            let k = try text("keys")
            guard !k.isEmpty, k.count <= 60 else { throw KumoroParseError.badField("keys") }
            return .key(k)
        case "hold":
            try allow(["keys", "seconds"])
            let k = try text("keys")
            guard KumoroHoldKeys.parse(k) != nil else { throw KumoroParseError.badField("keys") }
            // Out-of-range times are clamped, not rejected: a small model shouldn't lose a turn over "h w 20".
            var seconds = num("seconds")
            if let s = seconds {
                guard s.isFinite, s > 0 else { throw KumoroParseError.badField("seconds") }
                seconds = min(max(s, KumoroHoldKeys.timedRange.lowerBound), KumoroHoldKeys.timedRange.upperBound)
            }
            return .hold(k.lowercased(), seconds: seconds)
        case "release":
            try allow(["keys"])
            let k = ((s["keys"] as? String) ?? "all").lowercased()
            guard k == "all" || KumoroHoldKeys.parse(k) != nil else { throw KumoroParseError.badField("keys") }
            return .release(k)
        case "scroll":
            try allow(["at", "direction", "amount"])
            let d = try text("direction").lowercased()
            guard ["up", "down", "left", "right"].contains(d) else { throw KumoroParseError.badField("direction") }
            return .scroll(try t("at"), direction: d, amount: Int((num("amount") ?? 5).clampedScroll))
        case "drag":
            try allow(["from", "to"])
            return .drag(from: try need("from"), to: try need("to"))
        case "press":
            try allow(["at", "seconds"])
            let secs = num("seconds") ?? 0.5
            guard secs.isFinite, secs > 0 else { throw KumoroParseError.badField("seconds") }
            return .press(try need("at"), seconds: min(max(secs, 0.05), 3))
        case "draw":
            try allow(["points"])
            guard let pts = s["points"] as? [Any], (2...400).contains(pts.count), let size = pictureSize else { throw KumoroParseError.badField("points") }
            let points = try pts.map { p -> CGPoint in
                guard case .point(let c)? = try target(p, "points", ids: [], pictureSize: size) else { throw KumoroParseError.badField("points") }
                return c
            }
            return .draw(points: points)
        case "open":
            try allow(["app"])
            let a = try text("app")
            guard !a.isEmpty, a.count <= 80 else { throw KumoroParseError.badField("app") }
            return .open(a)
        case "open_url":
            try allow(["url"])
            let u = try text("url")
            guard let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw KumoroParseError.badField("url") }
            return .openURL(u)
        case "wait":
            try allow(["seconds"])
            return .wait(max(0.1, min(10, num("seconds") ?? 1)))
        case "mark":
            try allow(["marks"])
            guard let ms = s["marks"] as? [Any], (1...12).contains(ms.count) else { throw KumoroParseError.badField("marks") }
            return .mark(try ms.map { m in
                guard let d = m as? [String: Any], let kind = (d["kind"] as? String).flatMap(KumoroMark.Kind.init) else { throw KumoroParseError.badField("marks") }
                for k in d.keys where !["kind", "at", "text"].contains(k) { throw KumoroParseError.unknownKey(k) }
                let at = try target(d["at"], "at", ids: ids, pictureSize: pictureSize)
                let label = (d["text"] as? String).map { String($0.prefix(kind == .write ? 900 : kind == .text ? 600 : 240)) }
                if at == nil && kind != .text && kind != .write { throw KumoroParseError.badField("at") }
                return KumoroMark(kind: kind, target: at, text: label)
            })
        case "sketch":
            try allow(["svg"])
            guard let svg = s["svg"] as? String, svg.contains("<svg"), svg.count <= 60_000 else { throw KumoroParseError.badField("svg") }
            return .sketch(svg)
        case "camera":
            try allow(["use", "say", "box", "svg"])
            let b = (s["box"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
            if s["use"] as? String == "draw" {
                guard b.count == 4, b[2] > 0, b[3] > 0, let svg = (s["svg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), svg.contains("<svg"), svg.contains("</svg>"), svg.count <= 30_000 else { throw KumoroParseError.badField("svg") }
                return .cameraDraw(CGRect(x: b[0], y: b[1], width: b[2], height: b[3]), svg: svg)
            }
            if s["use"] as? String == "mark" {
                guard b.count == 4, b[2] > 0, b[3] > 0,
                      let label = (s["say"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { throw KumoroParseError.badField("box") }
                return .cameraMark(CGRect(x: b[0], y: b[1], width: b[2], height: b[3]), String(label.prefix(60)))
            }
            guard let use = KumoroCameraUse(rawValue: s["use"] as? String ?? "live") else { throw KumoroParseError.badField("use") }
            return .camera(use, say: (s["say"] as? String).map { String($0.prefix(200)) })
        case "clear_marks":
            try allow([])
            return .clearMarks
        case "style":
            try allow(["background", "text"])
            return .style(background: s["background"] as? String, text: s["text"] as? String)
        case "mouse_speed":
            try allow(["value"])
            guard let v = num("value"), v >= 0.2, v <= 4 else { throw KumoroParseError.badField("value") }
            return .speed(v)
        case "play":
            try allow(["game", "area", "player", "controls", "signals", "moves", "avatar", "target", "wall", "rules", "hold", "for"])
            let g = try text("game").lowercased()
            guard let kind = KumoroGamePlan.Kind(rawValue: g) else { throw KumoroParseError.badField("game") }
            return .play(g, setup: try KumoroGamePlan.parse(s, kind: kind, pictureSize: pictureSize))
        case "rule":
            try allow(["when", "then"])
            let w = try text("when"), th = try text("then")
            guard !w.isEmpty, !th.isEmpty, w.count <= 120, th.count <= 400 else { throw KumoroParseError.badField("rule") }
            return .rule(trigger: w, then: th)
        default:
            throw KumoroParseError.unknownOp(op)
        }
    }

    /// The "say" text while the reply is still streaming, for the pill (never used to act).
    static func partialSay(_ raw: String) -> String? {
        ModelGateway.partialJSONString(raw, key: "say")
    }
}

private extension Double {
    /// 1 to 30; infinity and "not a number" would crash the conversion to a whole number.
    var clampedScroll: Double { isNaN ? 5 : Swift.max(1, Swift.min(30, self)) }
}
