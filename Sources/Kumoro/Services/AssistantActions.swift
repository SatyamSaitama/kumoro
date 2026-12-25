import AppKit
import ApplicationServices

/// A spoken request being worked through over several looks at the screen.
struct AssistantLoop {
    static let maxRounds = 15
    var goal: String
    var round = 0
    var done: [String] = []
    /// The screen before the last round's actions, to tell the model what changed.
    var before: ScreenGist?
    /// What the last round clicked, so a click that already worked isn't repeated (it would pause the video, undo it…).
    var lastClicks: [String] = []
    /// The final step was confirmed and done: this round only looks and reports, it never acts.
    var verifyOnly = false
    /// The checklist it made for the request, and which steps the screen has shown to be done (0-based).
    var plan: [String] = []
    var stepsDone: Set<Int> = []
    /// Rounds in a row with no progress (no actions and no newly finished step); two means it's stuck.
    var stalls = 0
    /// What each recent round did, to catch it going round in circles.
    var recent: [String] = []
    /// A close-up it asked for, attached to the next round.
    var zoom: CGRect?
    /// The immediate step it just took and what it expected to see — checked against the screen next round.
    var lastStep: String?
    var lastExpect: String?
    /// A step the user said yes to ("press “Commit changes…”"): its follow-up confirm button (the dialog's own
    /// "Commit changes") may be clicked without asking again.
    var confirmed: String?
    /// Rounds spent on the same step without evidence it worked (rule 8: after two failed tries, ask).
    var stepAttempts = 0
    /// What the last round said it was doing, to tell a retry of the same step from a new one.
    var lastIntent: String?
    /// The last round's real results (read back from the screen), shown to the model next round.
    var lastResults: [String] = []

    var planOpen: Bool { !plan.isEmpty && stepsDone.count < plan.count }
    var nextStep: Int? { plan.indices.first { !stepsDone.contains($0) } }

    /// The checklist as the model sees it each round.
    var checklist: String {
        plan.enumerated().map { i, s in "\(i + 1). \(stepsDone.contains(i) ? "[done]" : i == nextStep ? "[NOW]" : "[ ]") \(s)" }.joined(separator: "\n")
    }
}

/// Just enough of a screen to see what an action changed.
struct ScreenGist {
    var window: String
    var url: String?
    var texts: [String]

    /// "Window “YouTube” → “Song – YouTube”; appeared: …; disappeared: …" — empty when nothing changed.
    func changes(to now: ScreenGist) -> String {
        var parts: [String] = []
        if window != now.window { parts.append("window “\(window.prefix(80))” → “\(now.window.prefix(80))”") }
        if url != now.url, let u = now.url { parts.append("page \(url ?? "none") → \(u)") }
        let was = Set(texts), isNow = Set(now.texts)
        let appeared = now.texts.filter { !was.contains($0) }.prefix(12)
        let gone = texts.filter { !isNow.contains($0) }.prefix(8)
        if !appeared.isEmpty { parts.append("appeared: " + appeared.map { "“\($0.prefix(40))”" }.joined(separator: ", ")) }
        if !gone.isEmpty { parts.append("disappeared: " + gone.map { "“\($0.prefix(40))”" }.joined(separator: ", ")) }
        return parts.joined(separator: "; ")
    }

    static let errorWords = ["error", "failed", "failure", "couldn't", "could not", "can't be", "cannot", "invalid", "denied",
                             "not allowed", "try again", "went wrong", "unable to", "problem", "required", "already exists"]

    /// Error-looking text that appeared since `self` (a red banner, "Something went wrong", "Name is required").
    func newErrors(in now: ScreenGist) -> [String] {
        let was = Set(texts)
        return now.texts.filter { t in !was.contains(t) && Self.errorWords.contains { t.lowercased().contains($0) } }.prefix(4).map { String($0.prefix(120)) }
    }
}

/// The last step of a request (send, submit, delete…), held back until the user says yes.
struct PendingConfirm {
    var loop: AssistantLoop
    var actions: [[String: Any]]
    var elements: [ScreenElement]
    var screen: NSScreen
    var moment: ScreenMoment
    var what: String
    var at: Date
}

/// The voice assistant's hands: what it can do itself, right away, on the screen it's looking at — type at your
/// cursor, click, press keys, scroll, drag, draw, change Mac settings, open apps and pages, make a file when you ask
/// for one. No hand-off, no agent: it sees the screen, decides, and does it.
@MainActor
enum AssistantActions {
    struct Outcome {
        var done: [String] = []
        var problems: [String] = []
        /// Multi-screen work to finish (commit on GitHub, a file on some website): Operator takes it from here.
        var handoff: String?
        /// The step that can't be undone (Send, Submit, Delete…) and everything after it, held back for the user's yes.
        var heldBack: [[String: Any]] = []
        var heldWhat = ""
        /// What it read (page text, a file) — carried into the next round so it can use it.
        var notes: [String] = []
        /// It asked for a close-up of part of the screen (normalized rect): next round gets it as a second image.
        var zoom: CGRect?
        /// Code work for the user's coding agent: what to do, and "new" / "change" / "question".
        var code: (request: String, kind: String)?
        /// It stopped after a step that changes the screen to look before doing the rest (one step at a time).
        var rest: [[String: Any]] = []
    }

    /// Models sometimes escape twice, so code arrives as one line full of literal "\n". Text with no real line breaks
    /// but literal \n / \t is turned back into real ones.
    static func unescaped(_ s: String) -> String {
        guard !s.contains("\n"), s.contains("\\n") || s.contains("\\t") else { return s }
        return s.replacingOccurrences(of: "\\r\\n", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "\t").replacingOccurrences(of: "\\\"", with: "\"")
    }

    /// A tidy file name from speech: "binary search.PY" → "binary_search.py" for code files; extensions lowercased.
    static func fileName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return name.isEmpty ? "Untitled.txt" : name }
        var base = (name as NSString).deletingPathExtension
        let code: Set<String> = ["py", "js", "ts", "tsx", "jsx", "swift", "java", "kt", "go", "rs", "c", "cpp", "h", "rb", "php", "sh", "cs", "json", "yml", "yaml", "toml"]
        if code.contains(ext.lowercased()) { base = base.replacingOccurrences(of: " ", with: "_") }
        name = base + "." + ext.lowercased()
        return name
    }

    /// Text confirmed in place, per request, so a later round can't type it a second time.
    nonisolated(unsafe) private static var typed: (request: String, keys: Set<String>) = ("", [])

    private static func typedKey(_ text: String) -> String {
        String(text.lowercased().components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").prefix(80))
    }

    static func rememberTyped(_ text: String, for request: String) {
        if typed.request != request { typed = (request, []) }
        typed.keys.insert(typedKey(text))
    }

    static func alreadyTyped(_ text: String, for request: String) -> Bool {
        typed.request == request && typed.keys.contains(typedKey(text))
    }

    private nonisolated static let codeExtensions: Set<String> = ["html", "htm", "css", "scss", "sass", "less", "js", "jsx", "mjs", "cjs", "ts", "tsx", "py", "rb", "go", "rs",
                                                      "swift", "java", "kt", "c", "cc", "cpp", "h", "hpp", "m", "mm", "sh", "bash", "zsh", "php", "sql", "vue", "svelte",
                                                      "lua", "pl", "dart", "cs", "scala", "ipynb", "jsonc"]

    /// A source file (by extension), which Kumoro never writes itself.
    nonisolated static func isCodeFile(_ name: String) -> Bool { codeExtensions.contains((name as NSString).pathExtension.lowercased()) }

    /// Runs the model's actions in order. `elements` are the ids it saw (rects normalized, top-left origin).
    static func run(_ list: [[String: Any]], elements: [ScreenElement], screen: NSScreen, moment: ScreenMoment, request: String,
                    allowSensitive: Bool = false, confirmed: String? = nil) async -> Outcome {
        var out = Outcome()
        let driver = ScreenDriver()
        var focused = false
        let asked = request.lowercased()

        func needsScreen() async -> Bool {
            guard AXIsProcessTrusted() else {
                out.problems.append("I need Accessibility permission to click and type for you (Settings › Computer control).")
                return false
            }
            if !focused {
                focused = true
                // The user's app gets the keyboard back (our bubble or panel may have it).
                if NSApp.isActive || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Bundle.main.bundleIdentifier {
                    ScreenContextService.shared.lastExternalApp?.activate()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            return !ScreenPrivacy.paused && !Task.isCancelled && AppState.shared.userStoppedAt <= started
        }
        /// An element id, or an [x, y] point on the 0–1000 grid → normalized point on the screen.
        /// A control by its label ("Edit this file", "Commit changes"): real controls first, exact before partial.
        func named(_ name: String) -> ScreenElement? {
            let n = name.lowercased().trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { return nil }
            func bare(_ e: ScreenElement) -> String { e.text.lowercased().replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression) }
            let controls = elements.filter { $0.text.hasPrefix("[") }
            return controls.first { bare($0) == n } ?? controls.first { bare($0).contains(n) }
                ?? elements.first { bare($0) == n } ?? elements.first { bare($0).contains(n) }
        }
        func point(_ v: Any?) -> CGPoint? {
            if let id = (v as? Int) ?? (v as? String).flatMap({ Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }),
               let e = elements.first(where: { $0.id == id }) {
                return CGPoint(x: e.rect.midX, y: e.rect.midY)
            }
            let n = (v as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue ?? ($0 as? String).flatMap { Double($0) } }
            return n.count == 2 ? CGPoint(x: n[0] / 1000, y: n[1] / 1000) : nil
        }
        func label(_ v: Any?) -> String? {
            let id = (v as? Int) ?? (v as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
            return id.flatMap { i in elements.first { $0.id == i }?.text }
        }
        /// Normalized screen point → global Quartz coordinates.
        func global(_ n: CGPoint) -> CGPoint {
            let f = screen.frame
            let primaryHeight = NSScreen.screens.first?.frame.height ?? f.height
            return CGPoint(x: f.minX + n.x * f.width, y: primaryHeight - f.maxY + n.y * f.height)
        }
        func mouse(_ type: CGEventType, _ p: CGPoint, button: CGMouseButton = .left, clicks: Int = 1) {
            guard ScreenPrivacy.allows(type, at: p) else { return }
            let e = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: p, mouseButton: button)
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
            e?.setIntegerValueField(.eventSourceUserData, value: ScreenDriver.eventTag)
            e?.post(tap: .cghidEventTap)
        }
        func click(_ n: CGPoint, button: CGMouseButton = .left, count: Int = 1, flags: CGEventFlags = []) async {
            // Glide there (hover menus and tooltips see the pointer arrive), settle, press.
            await Pointer.click(global(n), button: button, count: count, flags: flags)
        }
        /// A normalized rect for an element id, or a [x1,y1,x2,y2] box on the 0–1000 grid → global Quartz rect.
        func globalRect(_ v: Any?) -> CGRect? {
            var r: CGRect?
            if let id = (v as? Int) ?? (v as? String).flatMap({ Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }),
               let e = elements.first(where: { $0.id == id }) { r = e.rect }
            let n = (v as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue ?? ($0 as? String).flatMap { Double($0) } }
            if n.count == 4 { r = CGRect(x: min(n[0], n[2]) / 1000, y: min(n[1], n[3]) / 1000, width: abs(n[2] - n[0]) / 1000, height: abs(n[3] - n[1]) / 1000) }
            guard let r else { return nil }
            let a = global(CGPoint(x: r.minX, y: r.minY)), b = global(CGPoint(x: r.maxX, y: r.maxY))
            return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        }
        /// Send/submit/delete/buy-type steps always wait for the user's yes (unless they just gave it).
        func allowed(_ target: String?) -> Bool {
            if allowSensitive { return true }
            guard let t = target else { return true }
            if !ComputerControl.isSensitive(t) { return true }
            // The dialog's own confirm button for the step the user already said yes to.
            if let c = confirmed?.lowercased() {
                let words = ComputerControl.sensitiveWords.filter { t.lowercased().contains($0) }
                if words.contains(where: { c.contains($0) }) { return true }
            }
            return false
        }
        let all = Array(list.prefix(25))
        func holdBack(from index: Int, _ what: String, replacing first: [String: Any]? = nil) {
            out.heldBack = (first.map { [$0] } ?? []) + Array(all[(first == nil ? index : index + 1)...])
            out.heldWhat = what
        }

        let started = Date()
        actionLoop: for (index, a) in all.enumerated() {
            // You said stop (or pressed Esc) while these ran: don't do the rest.
            if Task.isCancelled || ScreenPrivacy.paused || AppState.shared.userStoppedAt > started { break actionLoop }
            let kind = ((a["do"] ?? a["action"] ?? a["type"]) as? String ?? "").lowercased()
            let doneBefore = out.done.count
            var undoThis: UndoStep?
            do {
                switch kind {
                case "type", "write", "insert", "paste":
                    let text = Self.unescaped(a["text"] as? String ?? "")
                    guard !text.isEmpty, await needsScreen() else { continue }
                    // Already typed and confirmed in place for this request: typing it again would duplicate it.
                    if a["replace"] as? Bool != true, Self.alreadyTyped(text, for: request) {
                        out.problems.append("that text is already typed in and was confirmed on screen — don't type it again; do the next step")
                        continue
                    }
                    if let p = point(a["element"] ?? a["at"]) {
                        await click(p)
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                    if ScreenControls.focusedIsEditable() == false {
                        // A read-only page: typing would vanish. Report it so the next round opens it for editing.
                        out.problems.append("nothing editable had keyboard focus, so I didn't type — open it for editing first (Edit button / pencil icon, or click into the field)")
                        break actionLoop
                    }
                    if a["replace"] as? Bool == true { try await driver.key("cmd+a") }
                    guard TextInserter.insert(text) else { out.problems.append("I couldn't type there."); continue }
                    try? await Task.sleep(for: .milliseconds(450))
                    // Read it back: a count alone left the model guessing, so it kept “continuing to type”.
                    switch ScreenControls.checkTyped(text, request: request) {
                    case .landed(let field, let total):
                        Self.rememberTyped(text, for: request)
                        undoThis = UndoStep(kind: .keys, value: "cmd+z", app: AppState.shared.frontAppBundle)
                        out.done.append("typed \(text.count) characters — confirmed: it's all in \(field) now (\(total) characters there). "
                                        + "Don't type it again; do the next step")
                    case .wrongPlace(let field):
                        out.problems.append("the text went into \(field), not where it belongs — undo it there (cmd+z or clear it), "
                                            + "click into the right field or editor, then type it")
                        break actionLoop
                    case .missing(let field):
                        out.problems.append("I typed, but the text isn't in \(field) — click into the right field or editor and type it once more")
                        break actionLoop
                    case .unknown:
                        undoThis = UndoStep(kind: .keys, value: "cmd+z", app: AppState.shared.frontAppBundle)
                        out.done.append("typed \(text.count) characters (couldn't read the field back — check the screen before typing more)")
                    }
                    if a["submit"] as? Bool == true {
                        // Searching and going places just happen; sending a message or submitting a form waits for a yes.
                        let harmless = ["search", "find", "look up", "google", "go to", "open", "navigate"].contains { asked.contains($0) }
                        if harmless || allowSensitive || (confirmed?.lowercased().contains("send") ?? false) {
                            try await driver.key("return")
                        } else {
                            holdBack(from: index, "send it", replacing: ["do": "key", "keys": "return"])
                            break actionLoop
                        }
                    }
                case "click", "double_click", "right_click", "triple_click":
                    let byName = (a["name"] as? String).flatMap(named)
                    guard let p = byName.map({ CGPoint(x: $0.rect.midX, y: $0.rect.midY) }) ?? point(a["element"] ?? a["at"]) else {
                        out.problems.append("I couldn't find \((a["name"] as? String).map { "“\($0)”" } ?? "what to click") on screen.")
                        continue
                    }
                    let target = byName?.text ?? label(a["element"])
                    guard allowed(target) else {
                        holdBack(from: index, "press “\((target ?? "that").replacingOccurrences(of: "[button] ", with: "").prefix(40))”")
                        break actionLoop
                    }
                    guard await needsScreen() else { continue }
                    guard ScreenPrivacy.allowsPress(at: global(p)) else {
                        out.problems.append("I couldn’t safely reach that control.")
                        break actionLoop
                    }
                    let flags = Gestures.flags(a["modifiers"] ?? a["with"])
                    let id = (a["element"] as? Int) ?? (a["element"] as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
                    let box = byName?.rect ?? id.flatMap { i in elements.first { $0.id == i }?.rect }
                    Router.shared.cursorHighlight(screen, box ?? CGRect(x: p.x - 0.012, y: p.y - 0.02, width: 0.024, height: 0.04))
                    // Native buttons, checkboxes, tabs and menu items: press them through Accessibility — exact, and immune to
                    // a few pixels of error. Web pages and everything else get a real click.
                    if kind == "click", flags.isEmpty {
                        await Pointer.glide(to: global(p))
                        guard !Task.isCancelled, AppState.shared.userStoppedAt <= started else { break actionLoop }
                        if ScreenControls.press(at: global(p)) {
                            try? await Task.sleep(for: .milliseconds(300))
                            out.done.append("pressed \(target.map { "“\($0.prefix(40))”" } ?? "it")")
                            break
                        }
                    }
                    await click(p, button: kind == "right_click" ? .right : .left, count: kind == "double_click" ? 2 : kind == "triple_click" ? 3 : 1, flags: flags)
                    try? await Task.sleep(for: .milliseconds(300))
                    out.done.append("clicked \(target.map { "“\($0.prefix(40))”" } ?? "there")")
                case "key", "keys", "press":
                    guard let keys = (a["keys"] ?? a["key"] ?? a["text"]) as? String, await needsScreen() else { continue }
                    let k = keys.lowercased()
                    if ["cmd+return", "cmd+enter", "cmd+delete", "cmd+backspace"].contains(k), !allowSensitive {
                        holdBack(from: index, k.contains("delete") || k.contains("backspace") ? "delete it" : "send it")
                        break actionLoop
                    }
                    try await driver.key(keys)
                    try? await Task.sleep(for: .milliseconds(200))
                    out.done.append("pressed \(keys)")
                case "scroll":
                    guard await needsScreen() else { continue }
                    let at = point(a["element"] ?? a["at"]).map(global)
                    let dir = (a["direction"] as? String ?? "down").lowercased()
                    let amount = (a["amount"] as? NSNumber)?.doubleValue ?? 5
                    // Jump to the very top or bottom through Accessibility when the app supports it, else keys.
                    if let to = (a["to"] as? String)?.lowercased(), ["top", "bottom", "start", "end"].contains(to) {
                        let top = to == "top" || to == "start"
                        if let area = ScrollAreas.area(at: at ?? Pointer.location), ScrollAreas.jump(area, to: top ? 0 : 1) {
                            out.done.append("scrolled to the \(top ? "top" : "bottom")")
                        } else {
                            if let at { await Pointer.glide(to: at) }
                            try await driver.key(top ? "cmd+up" : "cmd+down")
                            out.done.append("pressed \(top ? "cmd+up" : "cmd+down") to reach the \(top ? "top" : "bottom")")
                        }
                        break
                    }
                    // Look for something while scrolling: stop as soon as it's on screen.
                    if let wanted = (a["until"] as? String)?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
                        var found: ScreenElement?
                        for _ in 0..<12 {
                            await Pointer.scroll(dy: dir == "up" ? -400 : 400, at: at)
                            try? await Task.sleep(for: .milliseconds(350))
                            guard let img = try? await ScreenContextService.shared.captureDisplay(screen) else { break }
                            found = await ScreenGuide.elements(from: img).first { $0.text.lowercased().contains(wanted.lowercased()) }
                            if found != nil { break }
                            if let area = ScrollAreas.area(at: at ?? Pointer.location), let pos = ScrollAreas.position(area),
                               dir == "up" ? pos <= 0.001 : pos >= 0.999 { break }   // reached the end
                        }
                        if let f = found {
                            out.done.append("scrolled until “\(wanted)” showed up (at [\(Int(f.rect.midX * 1000)), \(Int(f.rect.midY * 1000))])")
                        } else {
                            out.problems.append("scrolled but didn't find “\(wanted)”")
                        }
                        break
                    }
                    // Units: "amount" in notches (~60 px each) or "pages" (a screen height).
                    let px = (a["pages"] as? NSNumber).map { Int($0.doubleValue * Double(screen.frame.height) * 0.85) } ?? Int(amount * 60)
                    switch dir {
                    case "up": await Pointer.scroll(dy: -px, at: at)
                    case "left": await Pointer.scroll(dx: -px, dy: 0, at: at)
                    case "right": await Pointer.scroll(dx: px, dy: 0, at: at)
                    default: await Pointer.scroll(dy: px, at: at)
                    }
                    var where_ = ""
                    if let area = ScrollAreas.area(at: at ?? Pointer.location), let pos = ScrollAreas.position(area) {
                        where_ = pos >= 0.999 ? " — at the bottom now" : pos <= 0.001 ? " — at the top now" : " — now \(Int(pos * 100))% of the way down"
                    }
                    out.done.append("scrolled \(dir)\(where_)")
                case "hover", "move":
                    guard let p = point(a["element"] ?? a["at"]), await needsScreen() else { continue }
                    await Pointer.glide(to: global(p))
                    try? await Task.sleep(for: .milliseconds(Int(((a["seconds"] as? NSNumber)?.doubleValue ?? 0.8) * 1000)))
                    out.done.append("hovering there")
                case "long_press":
                    guard let p = point(a["element"] ?? a["at"]), await needsScreen() else { continue }
                    let g = global(p)
                    await Pointer.glide(to: g)
                    Pointer.post(.leftMouseDown, g, pressure: 1)
                    try? await Task.sleep(for: .milliseconds(Int(((a["seconds"] as? NSNumber)?.doubleValue ?? 1) * 1000)))
                    Pointer.post(.leftMouseUp, g, pressure: 0)
                    out.done.append("long-pressed there")
                case "drag":
                    guard let from = point(a["from"]), let to = point(a["to"]), await needsScreen() else {
                        out.problems.append("I didn't get where to drag from and to."); continue
                    }
                    await Pointer.dragDrop(from: global(from), to: global(to), flags: Gestures.flags(a["modifiers"] ?? a["with"]),
                                           hold: (a["hold"] as? NSNumber)?.doubleValue ?? 0.15)
                    out.done.append("dragged it")
                    undoThis = UndoStep(kind: .keys, value: "cmd+z", app: AppState.shared.frontAppBundle)
                case "draw", "shape":
                    guard await needsScreen() else { continue }
                    let flags = Gestures.flags(a["modifiers"] ?? a["with"])
                    var strokes: [[CGPoint]] = []
                    if let name = a["shape"] as? String {
                        // A named shape inside a box, an element, or around a center.
                        var box = globalRect(a["box"] ?? a["element"])
                        if box == nil, let c = point(a["center"]) {
                            let r = (a["radius"] as? NSNumber)?.doubleValue ?? 80
                            let g = global(c), rr = CGFloat(r) / 1000 * screen.frame.width
                            box = CGRect(x: g.x - rr, y: g.y - rr, width: rr * 2, height: rr * 2)
                        }
                        guard let b = box, let s = Gestures.shape(name, in: b, sides: a["sides"] as? Int ?? 6, points: a["points"] as? Int ?? 5,
                                                                  turns: (a["turns"] as? NSNumber)?.doubleValue ?? 3,
                                                                  waves: (a["waves"] as? NSNumber)?.doubleValue ?? 3,
                                                                  degrees: (a["degrees"] as? NSNumber)?.doubleValue ?? 180) else {
                            out.problems.append("I need a known shape and a box ([x1,y1,x2,y2]) or center + radius to draw it."); continue
                        }
                        strokes = s.map { Gestures.resample($0, spacing: 3) }
                    } else {
                        // Freehand: "points" for one stroke, "strokes" for several; curves are smoothed unless "corners": true.
                        let raw: [[Any]] = (a["strokes"] as? [[Any]]) ?? [(a["points"] as? [Any]) ?? []]
                        let keepCorners = a["corners"] as? Bool == true
                        strokes = raw.map { $0.compactMap { point($0) }.map(global) }.filter { $0.count >= 2 }
                            .map { Gestures.resample(keepCorners ? $0 : Gestures.smooth($0), spacing: 3) }
                    }
                    guard !strokes.isEmpty else { out.problems.append("I didn't get the points to draw."); continue }
                    for st in strokes.prefix(40) {
                        await Pointer.stroke(st, flags: flags, speed: (a["speed"] as? NSNumber)?.doubleValue ?? 900)
                        try? await Task.sleep(for: .milliseconds(60))
                    }
                    out.done.append(strokes.count == 1 ? "drew \(a["shape"] as? String ?? "a stroke")" : "drew \(strokes.count) strokes\((a["shape"] as? String).map { " (\($0))" } ?? "")")
                    undoThis = UndoStep(kind: .keys, value: "cmd+z", app: AppState.shared.frontAppBundle)
                case "mac":
                    guard let action = a["action"] as? String ?? a["name"] as? String else { continue }
                    let value = (a["value"] as? String) ?? (a["value"] as? Int).map { String($0) }
                    if SystemControls.consequential.contains(action), !["lock_screen", "sleep_display", "wifi_off", "bluetooth_off"].contains(action) {
                        out.problems.append("That one (\(action.replacingOccurrences(of: "_", with: " "))) needs your OK — ask Operator or use the menu.")
                        continue
                    }
                    out.done.append(try await SystemControls.run(action, value: value))
                case "open":
                    if let url = a["url"] as? String { out.done.append(try BrowserControl.navigate(url)) }
                    else if let app = a["app"] as? String { out.done.append(try await SystemControls.openApp(app)) }
                case "code":
                    let req = (a["request"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    out.code = (req.isEmpty ? request : req, (a["kind"] as? String ?? "").lowercased())
                    out.done.append("handed this to your coding agent")
                case "create_file", "file":
                    let rawName = Self.fileName(a["name"] as? String ?? "Untitled.txt")
                    // Code isn't written here: that's the coding agent's job (Claude Code, Codex), however the model got to it.
                    if Self.isCodeFile(rawName) {
                        out.code = ("Create \(rawName): \(request)", "")
                        out.done.append("handed the code file to your coding agent instead of writing it")
                        continue
                    }
                    let content = Self.unescaped(a["content"] as? String ?? "")
                    // In a browser, a "file" belongs on the website (GitHub repo, Drive…), not on the Mac — unless they said so.
                    let local = ["on my mac", "desktop", "downloads", "documents", "locally", "local file", "in finder"].contains { asked.contains($0) }
                    if let page = moment.pageURL, !local {
                        if let url = WebAppHints.githubNewFileURL(page: page, name: rawName, content: content) {
                            _ = try BrowserControl.navigate(url.absoluteString)
                            // It carries on itself next round: check the name and code, then commit (asking first).
                            out.done.append("opened GitHub's new-file page with the name \(rawName) and the code ALREADY FILLED IN — don't type the code again; check the name box and editor, then click “Commit changes…” and the dialog's “Commit changes” (the app asks the user first)")
                        } else {
                            out.notes.append("Make the file on this website (\(page)) with its own New/Create button: name \(rawName), content:\n\(content.prefix(3_000))")
                        }
                        continue
                    }
                    let name = rawName.replacingOccurrences(of: "/", with: "-")
                    let folder = moment.workFolder ?? URL(fileURLWithPath: NSHomeDirectory() + "/Desktop", isDirectory: true)
                    var url = folder.appendingPathComponent(name)
                    var n = 2
                    while FileManager.default.fileExists(atPath: url.path) {
                        url = folder.appendingPathComponent("\((name as NSString).deletingPathExtension) \(n)" + ((name as NSString).pathExtension.isEmpty ? "" : "." + (name as NSString).pathExtension))
                        n += 1
                    }
                    try (a["content"] as? String ?? "").write(to: url, atomically: true, encoding: .utf8)
                    undoThis = UndoStep(kind: .trashFile, value: url.path)
                    out.done.append("created \(url.lastPathComponent) in \((folder.path as NSString).abbreviatingWithTildeInPath)")
                case "zoom":
                    let r = (a["area"] as? [Any] ?? a["region"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
                    guard r.count == 4 else { continue }
                    out.zoom = CGRect(x: r[0] / 1000, y: r[1] / 1000, width: max(0.02, (r[2] - r[0]) / 1000), height: max(0.02, (r[3] - r[1]) / 1000))
                    out.done.append("zoomed in to look closer")
                case "read_page":
                    let page = try BrowserControl.readPage(limit: 8_000)
                    out.notes.append("PAGE TEXT:\n" + page)
                    out.done.append("read the page")
                case "read_file":
                    guard let raw = a["path"] as? String ?? a["file"] as? String else { continue }
                    let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
                    guard !AppState.touchesSensitive(url.path) else { out.problems.append("that file looks like passwords or keys — I won't read it without you opening it"); continue }
                    guard let text = await DocumentReader.text(url, limit: 8_000) else { out.problems.append("I couldn't read \(url.lastPathComponent)"); continue }
                    out.notes.append("FILE \(url.lastPathComponent):\n" + text)
                    out.done.append("read \(url.lastPathComponent)")
                case "search", "web_search":
                    guard let q = (a["query"] ?? a["text"]) as? String, !q.isEmpty,
                          let url = URL(string: "https://www.google.com/search?q=" + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)) else { continue }
                    out.done.append(try BrowserControl.navigate(url.absoluteString))
                case "screen", "display", "switch_screen":
                    let n = (a["display"] as? Int) ?? (a["screen"] as? Int) ?? (a["display"] as? String).flatMap { Int($0) } ?? 0
                    guard NSScreen.screens.indices.contains(n - 1) else { out.problems.append("there's no display \(n)"); continue }
                    let f = NSScreen.screens[n - 1].frame
                    let primaryHeight = NSScreen.screens.first?.frame.height ?? f.height
                    let center = CGPoint(x: f.midX, y: primaryHeight - f.midY)   // Quartz coordinates
                    mouse(.mouseMoved, center)
                    CGWarpMouseCursorPosition(center)
                    out.done.append("moved to display \(n) — the next look shows that screen")
                    out.rest = Array(all[(index + 1)...])
                    break actionLoop
                case "wait":
                    try? await Task.sleep(for: .milliseconds(Int(min(5, max(0.2, (a["seconds"] as? NSNumber)?.doubleValue ?? 1)) * 1000)))
                default:
                    continue
                }
            } catch {
                out.problems.append(error.localizedDescription)
                break actionLoop   // don't carry on blind after a failure
            }
            // Activity log (with undo where possible) for everything that changed something.
            if out.done.count > doneBefore, let what = out.done.last, !["read_page", "read_file", "wait"].contains(kind) {
                AppState.shared.logActivity(what.prefix(1).uppercased() + what.dropFirst(), undo: undoThis)
            }
            // One step at a time: after anything that changes the screen, stop and look before doing the rest — except
            // clicking into a text field and typing straight into it.
            let changesScreen = ["click", "double_click", "right_click", "triple_click", "key", "keys", "press", "drag",
                                 "open", "search", "web_search", "scroll", "create_file", "file", "long_press"].contains(kind)
                // Drawing several strokes or shapes in a row on the same canvas doesn't need a look between them.
                && !(["draw", "shape"].contains(kind))
            if changesScreen, index < all.count - 1 {
                let next = all[index + 1]
                let nextKind = ((next["do"] ?? next["action"]) as? String ?? "").lowercased()
                let target = (label(a["element"]) ?? (a["name"] as? String) ?? "").lowercased()
                let intoField = ["[text field]", "[text box]", "[search field]", "[combo box]"].contains { target.hasPrefix($0) }
                    || ["field", "box", "editor", "search"].contains { target.contains($0) }
                if !(kind == "click" && intoField && ["type", "write", "insert", "paste"].contains(nextKind)) {
                    out.rest = Array(all[(index + 1)...])
                    break actionLoop
                }
            }
        }
        return out
    }
}
