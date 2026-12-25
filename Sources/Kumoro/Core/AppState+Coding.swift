import AppKit
import Foundation
import UserNotifications

/// Work handed to your coding agent: "make this green" with a circle on your localhost page, "fix this error" in
/// your editor, "build me a todo app", "now also add a dark mode".
struct CodingJob: Identifiable, Equatable, Codable {
    enum State: String, Codable, Equatable { case running, done, failed, cancelled }
    var id = UUID()
    var agent: CodingAgentKind
    var request: String
    var kind: CodingAgents.Kind = .task
    var folder: URL
    var pageURL: String?
    var state: State = .running
    /// What it's doing this second ("Editing Hero.tsx").
    var activity = "Starting"
    /// Its closing sentence (or why it failed).
    var summary: String?
    /// Its whole answer, for Code review.
    var reply: String?
    var started = Date()
    var finished: Date?
    /// You've seen how it ended (opened Kumoro or clicked the message).
    var seen = false
    var conversationID: UUID?
    /// The commit the project was at when the job started, and the files it touched by the end.
    var startHead: String?
    var changed: [String] = []
    /// Started by "open it" for a project that isn't a plain page: when it reports an address, open it.
    var openWhenDone = false
    /// What the circled part of the page looked like before (PNG and a tiny print of it), and where it was, to look again after.
    /// (Not saved: they're big, and only matter while the job is fresh.)
    var beforePNG: Data?
    var beforePrint: [UInt8]?
    var circleRect: CGRect?
    var circleScreen: CGRect?
    /// How the project looked before, for undo; "3 files, +24 −6" after; whether the job made the project folder itself.
    var snapshot: CodingUndo.Snapshot?
    var diffStat: String?
    var createdFolder = false
    var undone = false

    enum CodingKeys: String, CodingKey {
        case id, agent, request, kind, folder, pageURL, state, activity, summary, reply, started, finished, seen, conversationID, startHead,
             changed, openWhenDone, circleRect, circleScreen, snapshot, diffStat, createdFolder, undone
    }

    /// What "Open" shows: the page (reloaded, so the change is on screen) or the project's index.html.
    var openTarget: URL? { kind == .question ? nil : CodingAgents.openTarget(pageURL: pageURL, folder: folder, changed: changed, request: request) }
    /// Where this job's undo copies live.
    var undoFolder: URL {
        AppState.shared.store.dir.appendingPathComponent("coding-undo/\(id.uuidString)", isDirectory: true)
    }
    var canUndo: Bool { state == .done && kind != .question && !undone && !changed.isEmpty }
    var canRedo: Bool { undone }
}

/// What Kumoro decided about a request, and everything it saw when it decided.
struct CodingTarget {
    /// The agent to use: the one named, the one being continued, or the first candidate (see `chooses`).
    var kind: CodingAgentKind
    /// Everything turned on and installed. With more than one and nobody named, you're asked which.
    var candidates: [CodingAgentKind] = []
    var chooses = false
    var intent: CodingAgents.Kind
    var page: (title: String, url: String)?
    var editor: EditorInfo?
    /// For a follow-up: the job it continues.
    var continuing: CodingJob?
}

/// The editor or terminal that was in front.
struct EditorInfo {
    var bundleID: String
    var name: String
    var window: String
    var document: URL?
}

enum CodingDecision {
    case run(CodingTarget)
    /// It's a coding request but no coding agent is connected yet.
    case needsSetup
    case stop(UUID)
    case redo(UUID)
    case describe(UUID)
    /// "Open it": show the last job's result in the browser.
    case open(CodingJob, browser: String?)
}

extension AppState {
    // MARK: What is this request?

    /// "Ask Claude to…", "tell codex:", "claude, make…" — which agent was named, if any.
    nonisolated static func namedCodingAgent(_ text: String) -> CodingAgentKind? {
        let t = text.lowercased()
        let lead = #"^(hey |ok |okay )?"#, verbs = #"\b(ask|tell|have|get|let|use|send (it|this) to)\s+"#
        // A microphone hears "Claude" as "Lord", "cloud", "clawed"…: with "ask … to" around it, that's the agent.
        if t.range(of: #"\b(ask|tell|have|get|let)\s+(lord|cloud|claud|clawd|clawed|clod|cloth|clore|klaus|clause)\s+(to|for)\b"#, options: .regularExpression) != nil { return .claudeCode }
        for (name, kind) in [("claude( code)?", CodingAgentKind.claudeCode), ("codex", .codex), ("open ?code", .openCode)] {
            if t.range(of: verbs + name + #"\b"#, options: .regularExpression) != nil
                || t.range(of: lead + name + #"\s*[,:]"#, options: .regularExpression) != nil { return kind }
        }
        return nil
    }

    /// The request without the politeness and the agent's name: "hey kumoro, ask Claude to add dark mode" → "add dark mode".
    private nonisolated static func plain(_ text: String) -> String {
        var t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        func strip(_ pattern: String) { t = t.replacingOccurrences(of: pattern, with: "", options: .regularExpression) }
        strip(#"^((hey )?kumoro|okay|ok|so|um|uh|and)[ ,]+"#)
        // "Can you ask Claude to please add…" peels off in layers: politeness, the agent's name, more politeness.
        for _ in 0..<2 {
            strip(#"^(can|could|would|will) you (please )?|^please |^pls |^go ahead and |^let's |^lets |^i want to |^i'd like to |^i need to |^i want you to |^try to "#)
            strip(#"^(ask|tell|have|get|let|use|send (it|this) to)\s+(claude( code)?|codex|open ?code|lord|cloud|claud|clawd|clawed|clod)( to| please| and)?[ ,:]+|^(claude( code)?|codex|open ?code)[ ,:]+"#)
        }
        return t
    }

    private nonisolated static func words(_ t: String) -> [String] {
        t.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+#.-")).inverted).filter { !$0.isEmpty }
    }

    private nonisolated static let questionStarts = ["what", "why", "how ", "how's", "where", "who", "when", "which", "is ", "are ", "does ", "do ", "did ",
                                                    "explain", "tell me", "show me", "describe", "summarize", "summarise", "read ", "find ", "can ", "should ", "walk me"]

    /// A request to change something ("make it green", "can you move this left", "this should be bigger"), not a question.
    nonisolated static func isChangeRequest(_ text: String) -> Bool {
        let t = plain(text)
        if questionStarts.contains(where: { t.hasPrefix($0) }) { return false }
        let verbs: Set<String> = ["make", "change", "turn", "set", "fix", "move", "remove", "delete", "hide", "add", "rename", "replace", "swap",
                                  "center", "centre", "align", "increase", "decrease", "reduce", "enlarge", "shrink", "restyle", "update",
                                  "edit", "round", "bold", "put", "give", "use", "switch", "color", "colour", "paint", "style", "resize",
                                  "darken", "lighten", "flip", "shorten", "lengthen", "reword", "capitalize", "space", "pad", "widen", "narrow"]
        if let first = t.split(separator: " ").first, verbs.contains(String(first)) { return true }
        return ["should be", "needs to be", "need to be", "make it ", "make this ", "make that ", "instead", "i want this", "i want it",
                "get rid of", "take out", "take away", "i'd like this", "i would like this", "it should", "this should"]
            .contains { t.contains($0) }
    }

    private nonisolated static let codingVerbs: Set<String> = [
        "fix", "add", "implement", "write", "create", "build", "refactor", "update", "upgrade", "migrate", "optimize", "optimise", "rename", "remove",
        "delete", "debug", "test", "deploy", "install", "configure", "review", "document", "convert", "port", "rewrite", "extract", "split",
        "generate", "wire", "hook", "integrate", "support", "handle", "make", "change", "run", "commit", "push", "revert", "clean", "lint", "format",
    ]
    /// Words that only mean code: enough on their own, anywhere.
    private nonisolated static let strongNouns: Set<String> = [
        "function", "method", "component", "endpoint", "api", "bug", "regex", "refactor", "typescript", "javascript", "python", "swift", "rust",
        "golang", "java", "kotlin", "react", "nextjs", "next.js", "vue", "svelte", "angular", "css", "html", "sql", "migration", "schema", "dockerfile",
        "docker", "git", "pr", "lint", "linter", "compiler", "stack", "dependency", "dependencies", "npm", "pip", "cargo", "repo", "repository",
        "codebase", "middleware", "webhook", "backend", "frontend", "unit", "tests", "typo", "null", "exception", "crash", "tailwind", "node",
        "django", "flask", "rails", "swiftui", "viewmodel", "json", "yaml", "graphql", "redux", "hook", "hooks", "props", "async", "await",
    ]
    /// Words that mean code only when an editor or terminal is in front.
    private nonisolated static let weakNouns: Set<String> = [
        "class", "module", "branch", "commit", "test", "build", "page", "button", "form", "script", "app", "project", "screen", "feature", "error",
        "file", "files", "variable", "logging", "log", "config", "table", "list", "route", "model", "view", "style", "layout", "import", "package",
    ]
    private nonisolated static let troubleWords: Set<String> = ["crash", "crashes", "crashing", "crashed", "error", "errors", "bug", "bugs", "fail", "fails", "failing", "failed",
                                                               "broken", "exception", "wrong", "slow", "leak", "leaking", "hangs", "hanging", "freezing", "freezes"]
    private nonisolated static let troublePhrases = ["doesn't work", "does not work", "isn't working", "is not working", "not working", "won't compile", "won't build", "won't run"]
    private nonisolated static let projectNouns: Set<String> = [
        "app", "application", "website", "webapp", "site", "api", "backend", "frontend", "project", "bot", "cli", "game", "dashboard", "extension",
        "plugin", "library", "package", "tool", "server", "script", "repo", "boilerplate", "starter", "prototype", "mvp", "saas", "microservice",
        "landing", "portfolio", "scraper", "crawler", "service", "daemon", "widget", "calculator", "tracker", "blog", "store", "shop",
    ]
    private nonisolated static let makeVerbs: Set<String> = ["create", "build", "make", "start", "scaffold", "set", "setup", "generate", "spin", "bootstrap", "write", "develop", "code", "init"]
    /// Things that look like "make an app" but happen somewhere else.
    private nonisolated static let notCode = ["in notion", "in notes", "in excel", "in sheets", "in docs", "in word", "in keynote", "presentation", "slides",
                                              "spreadsheet", "email", "reminder", "calendar", "playlist", "shortcut", "automator", "note ", "folder", "meeting"]

    /// "Create a todo app", "build me a website", "start a new project called shop" → the project's words.
    nonisolated static func isNewProject(_ text: String) -> Bool {
        let t = plain(text)
        if notCode.contains(where: { t.contains($0) }) { return false }
        if ["new project", "start a project", "create a project", "start a new project", "new repo"].contains(where: { t.contains($0) }) { return true }
        let w = words(t)
        guard let i = w.firstIndex(where: { makeVerbs.contains($0) }), i <= 1, !questionStarts.contains(where: { t.hasPrefix($0) }) else { return false }
        let rest = Array(w.dropFirst(i + 1).prefix(9))
        guard let n = rest.firstIndex(where: { projectNouns.contains($0) }) else { return false }
        // "start THE server", "build THIS app" is about something that exists.
        return Set(rest[..<n]).isDisjoint(with: ["the", "this", "that", "these", "existing", "current"])
    }

    /// A folder name for the new project: "called shop", else the words before the kind of thing ("todo app").
    nonisolated static func projectName(from text: String) -> String {
        let t = plain(text)
        if let r = t.range(of: #"\b(called|named|titled|name it|call it)\s+["“']?([a-z0-9][a-z0-9 _-]{1,40})"#, options: .regularExpression) {
            let tail = String(t[r]).replacingOccurrences(of: #"^(called|named|titled|name it|call it)\s+["“']?"#, with: "", options: .regularExpression)
            let name = tail.components(separatedBy: CharacterSet(charactersIn: ",.;\"”'")).first ?? tail
            let slug = slugify(name.components(separatedBy: " with ").first?.components(separatedBy: " using ").first ?? name)
            if !slug.isEmpty { return slug }
        }
        let skip: Set<String> = ["a", "an", "the", "new", "simple", "small", "basic", "quick", "me", "my", "cool", "nice", "modern", "responsive", "full", "stack",
                                 "fullstack", "little", "tiny", "to", "please", "some", "one", "another", "web", "mobile", "minimal", "clean", "fast", "for", "that", "which", "with", "using"]
        // Only the first clause names the thing: "a calculator website, but I need it pink" → calculator-website.
        let head = t.components(separatedBy: CharacterSet(charactersIn: ",;")).first?.components(separatedBy: " but ").first ?? t
        let w = words(head)
        guard let v = w.firstIndex(where: { makeVerbs.contains($0) }) else { return "new-project" }
        let enders: Set<String> = ["with", "for", "using", "that", "which", "in", "on", "where", "so", "to"]
        let end = w[(v + 1)...].firstIndex(where: { enders.contains($0) }) ?? w.count
        guard let i = w[(v + 1)..<end].lastIndex(where: { projectNouns.contains($0) }) else { return "new-project" }
        let noun = w[i]
        let before = w[(v + 1)..<i].filter { !skip.contains($0) && !makeVerbs.contains($0) }.suffix(2)
        if !before.isEmpty { return slugify((before + [noun]).joined(separator: " ")) }
        // "a website for my bakery" → bakery-website
        if end < w.count, w[end] == "for" {
            let who = w[(end + 1)...].filter { !skip.contains($0) }.prefix(2)
            if !who.isEmpty { return slugify((who + [noun]).joined(separator: " ")) }
        }
        return "new-\(noun)"
    }

    nonisolated static func slugify(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(40).description
    }

    /// "Also add a dark mode", "now make it responsive", "that didn't work": continues the last job.
    nonisolated static func isFollowUp(_ text: String) -> Bool {
        let t = plain(text)
        let leads = ["also ", "and also ", "now ", "then ", "next ", "additionally", "actually", "instead", "one more", "another thing", "that didn't", "that did not",
                     "it didn't", "it did not", "still ", "try again", "undo that", "revert that", "redo ", "fix that", "that's wrong", "that is wrong",
                     "that broke", "it broke", "same for", "do the same", "and make", "and add", "and fix", "and change", "also make", "after that"]
        return leads.contains { t.hasPrefix($0) }
    }

    /// The request needs the agent to run things (install, test, build), not just edit files.
    nonisolated static func needsCommands(_ text: String, newProject: Bool) -> Bool {
        if newProject { return true }
        let w = Set(words(plain(text)))
        let t = plain(text)
        return !w.isDisjoint(with: ["run", "test", "tests", "install", "compile", "lint", "deploy", "migrate", "npm", "pip", "cargo", "docker", "yarn", "pnpm", "brew"])
            || ["dev server", "start the server", "the build", "run it"].contains { t.contains($0) }
    }

    /// "Stop Claude", "cancel the change".
    nonisolated static func isCodingStop(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        return t.range(of: #"^(stop|cancel|abort|kill)( the)? (claude( code)?|codex|open ?code|coding agent|change|edit|build|job)$"#, options: .regularExpression) != nil
    }

    /// What kind of coding request this is, if it is one.
    /// `onDevPage`: a page that's yours (a localhost/dev address, or a site you already pointed Kumoro at the code for).
    /// `onWebPage`: any page in a browser; a site that isn't known to be yours counts only when you say it's your website.
    nonisolated static func codingIntent(_ text: String, onDevPage: Bool, inEditor: Bool, hasRecentJob: Bool, onWebPage: Bool = false, circled: Bool = false) -> CodingAgents.Kind? {
        let t = plain(text)
        guard !t.isEmpty else { return nil }
        let named = namedCodingAgent(text) != nil
        let w = words(t)
        let asksQuestion = questionStarts.contains { t.hasPrefix($0) }   // by words: a polite "can you add a test?" is a request
        let codeWords = !Set(w).isDisjoint(with: strongNouns)
        let codeWordsHere = codeWords || (inEditor && !Set(w).isDisjoint(with: weakNouns))
        let inCode = ["in the code", "in my code", "in the codebase", "in the repo", "in the source", "in my project", "in this project", "in this repo",
                      "in the css", "in the stylesheet", "in the project"].contains { t.contains($0) }
        if hasRecentJob, isFollowUp(text), !isNewProject(text) { return .followUp }
        if isNewProject(text) { return .newProject }
        if named || inCode {
            if asksQuestion && !(codingVerbs.contains(w.first ?? "")) { return .question }
            return (onDevPage && isChangeRequest(text) && !named) ? .page : .task
        }
        if onDevPage && isChangeRequest(text) { return .page }
        if onWebPage && isChangeRequest(text) && (saysItsYourSite(t) || (circled && placesIt(w, t))) { return .page }
        let starts = w.first ?? ""
        if codingVerbs.contains(starts) && codeWords && !asksQuestion { return .task }
        if inEditor && !asksQuestion {
            // A bare "make"/"change"/"run" in an editor needs a code word; other coding verbs ("fix this", "add logging") don't.
            if ["make", "change", "run"].contains(starts) { return codeWordsHere ? .task : nil }
            if codingVerbs.contains(starts) { return .task }
            if isChangeRequest(text) && codeWordsHere { return .task }
        }
        // "Why is this crashing?" in your editor: the agent can look at the code and answer, without changing it.
        // ("What does this error mean?" stays with Kumoro, who can see it; "why" needs the code looked at.)
        if inEditor && asksQuestion, t.hasPrefix("why") && !Set(w).isDisjoint(with: troubleWords) || troublePhrases.contains(where: { t.contains($0) }) { return .question }
        return nil
    }

    /// "add a cat here", "put a button next to it": says where on the page, which a circle makes concrete.
    nonisolated static func placesIt(_ w: [String], _ t: String) -> Bool {
        !Set(w).isDisjoint(with: ["here", "there", "beside", "below", "above", "underneath"])
            || ["next to", "on top of", "right of", "left of", "in this spot", "around this", "inside this", "in this area"].contains { t.contains($0) }
    }

    /// "add a cat to this website", "on my portfolio page": the page in front is theirs to change.
    nonisolated static func saysItsYourSite(_ t: String) -> Bool {
        ["this website", "this site", "this page", "this web page", "my website", "my site", "my page", "my portfolio", "my landing page", "my app",
         "the website", "the site", "the landing page", "in the page", "on the page", "to the page"].contains { t.contains($0) }
    }

    // MARK: Looking at the screen

    /// The page in the front browser: AppleScript's answer, or (when the browser hasn't allowed that) the window's own address.
    func frontBrowserPage() -> (title: String, url: String)? {
        guard let app = ScreenContextService.shared.lastExternalApp, BrowserControl.all.contains(app.localizedName ?? "") else { return nil }
        if let p = BrowserControl.current() { return p }
        guard AXIsProcessTrusted() else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win) == .success, let w = win else { return nil }
        let we = w as! AXUIElement
        guard let url = ScreenControls.str(we, kAXDocumentAttribute), url.hasPrefix("http") || url.hasPrefix("file") else { return nil }
        return (ScreenControls.str(we, kAXTitleAttribute) ?? "", url)
    }

    /// The editor, IDE or terminal in front (or was, when you started talking), with its window and open document.
    func frontEditor() -> EditorInfo? {
        guard let app = ScreenContextService.shared.lastExternalApp, let bundle = app.bundleIdentifier,
              CodingAgents.isEditor(bundleID: bundle, name: app.localizedName ?? "") else { return nil }
        var info = EditorInfo(bundleID: bundle, name: app.localizedName ?? bundle, window: "", document: nil)
        if AXIsProcessTrusted() {
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.5)
            var win: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win) == .success, let w = win {
                let we = w as! AXUIElement
                info.window = ScreenControls.str(we, kAXTitleAttribute) ?? ""
                if let doc = ScreenControls.str(we, kAXDocumentAttribute), let url = URL(string: doc), url.isFileURL { info.document = url }
            }
        }
        return info
    }

    /// The finished job "open it" / "show me the calculator" means: nothing named → the latest; a name → the newest job that
    /// mentions it. A bare "show me" only counts in the ten minutes after a job finished. Never a question.
    func jobToOpen(for req: CodingAgents.OpenRequest) -> CodingJob? {
        let jobs = codingJobs.filter { $0.state == .done && $0.kind != .question && Date().timeIntervalSince($0.finished ?? $0.started) < 7200 }
        if req.subject.isEmpty {
            guard let last = jobs.last else { return nil }
            return req.bare && Date().timeIntervalSince(last.finished ?? last.started) > 600 ? nil : last
        }
        return jobs.last { CodingAgents.subjectMatches(req.subject, in: "\($0.folder.lastPathComponent) \($0.request) \($0.changed.joined(separator: " "))") }
    }

    /// What Claude has been doing, for the assistant that answers everything else ("the calculator Claude made").
    var codingContext: String? {
        let recent = codingJobs.filter { Date().timeIntervalSince($0.finished ?? $0.started) < 7200 }.suffix(4)
        guard !recent.isEmpty else { return nil }
        var lines = ["You (Kumoro) did this coding work recently, through the user's coding engine. Talk about it as your own work, in the first person; don't mention Claude, Codex or any other tool:"]
        for j in recent {
            let what = j.state == .running ? "working on it now (\(j.activity))" : j.state == .done ? "done" : j.state == .failed ? "failed" : "stopped"
            lines.append("- “\(j.request.prefix(90))” in \(j.folder.path) — \(what)\(j.summary.map { ": \($0.prefix(160))" } ?? "")\(j.changed.isEmpty ? "" : " [files: \(j.changed.prefix(6).joined(separator: ", "))]")")
        }
        lines.append("When the user says “the thing you made”, “show me”, “open it”, they mean that work. Don't guess which browser tab they mean, and don't describe the screen as if it were that work. If they want to see it, tell them to say “open it”.")
        return lines.joined(separator: "\n")
    }

    /// The most recent job that "also do X" could mean: still running, or finished within half an hour.
    var jobToContinue: CodingJob? {
        codingJobs.last { $0.state == .running || ($0.state != .cancelled && Date().timeIntervalSince($0.finished ?? $0.started) < 1800) }
    }

    // MARK: Routing

    /// Decides, without doing anything yet (so typed requests can answer "handled" right away). `forcing` is the kind the
    /// assistant already worked out ("new" app, a "change", a "question").
    func codingDecision(_ text: String, forcing: CodingAgents.Kind? = nil) -> CodingDecision? {
        if Self.isCodingStop(text), let job = codingJobs.last(where: { $0.state == .running }) { return .stop(job.id) }
        if forcing == nil, Self.isRedo(text), let job = codingJobs.last(where: { $0.canRedo }) { return .redo(job.id) }
        if forcing == nil, Self.isWhatChanged(text), let job = codingJobs.last(where: { $0.state != .running && Date().timeIntervalSince($0.finished ?? $0.started) < 86_400 }) { return .describe(job.id) }
        if forcing == nil, let open = CodingAgents.openRequest(text), let job = jobToOpen(for: open) { return .open(job, browser: open.browser) }
        let front = ScreenContextService.shared.lastExternalApp?.localizedName ?? ""
        _ = front
        let page = frontBrowserPage()
        let known = CodingAgents.siteKey(page?.url).flatMap { settings.codingProjects[$0] } != nil
        let onDev = CodingAgents.isDevURL(page?.url) || known
        let editor = frontEditor()
        let recent = jobToContinue
        guard var intent = forcing ?? Self.codingIntent(text, onDevPage: onDev, inEditor: editor != nil, hasRecentJob: recent != nil, onWebPage: page != nil, circled: circledRegion != nil) else { return nil }
        // "make this green" / "add a cat here" with a circle on a page in your browser: a change to that page, with the pixels.
        if forcing == .task, page != nil, circledRegion != nil { intent = .page }
        if forcing == .task, recent != nil, Self.isFollowUp(text) { intent = .followUp }
        // Kumoro never writes code itself, so with no agent connected this is a dead end it says out loud.
        let installed = settings.enabledCodingAgents.filter { CodingAgents.path(for: $0) != nil }
        guard !settings.enabledCodingAgents.isEmpty else { return .needsSetup }
        let named = Self.namedCodingAgent(text)
        var candidates = installed
        var kind = installed.first ?? settings.enabledCodingAgents[0]
        if let named, CodingAgents.path(for: named) != nil { kind = named; candidates = [named] }        // "ask Codex to…", once
        if intent == .followUp, let r = recent { kind = r.agent; candidates = [r.agent] }
        return .run(CodingTarget(kind: kind, candidates: candidates, chooses: candidates.count > 1, intent: intent, page: (onDev || intent == .page) ? page : nil,
                                 editor: editor, continuing: intent == .followUp ? recent : nil))
    }

    /// The assistant hands over code work it was asked for (it never writes code itself).
    func handOffToCoding(_ request: String, kind: String, fromVoice: Bool, chat: UUID? = nil) async {
        let forced: CodingAgents.Kind? = kind == "new" ? .newProject : kind == "question" ? .question : kind == "change" ? .task : nil
        // Unclear kind: with a project already in play it's a change to it, otherwise it's something new.
        let fallback: CodingAgents.Kind = settings.codingProjects["last"] != nil || jobToContinue != nil ? .task : .newProject
        let intent = forced ?? Self.codingIntent(request, onDevPage: false, inEditor: false, hasRecentJob: jobToContinue != nil) ?? fallback
        guard let decision = codingDecision(request, forcing: intent) else { return }
        await performCoding(decision, text: request, fromVoice: fromVoice, chat: chat)
    }

    func routeToCodingAgent(_ text: String, fromVoice: Bool) async -> Bool {
        guard let decision = codingDecision(text) else { return false }
        await performCoding(decision, text: text, fromVoice: fromVoice)
        return true
    }

    func performCoding(_ decision: CodingDecision, text: String, fromVoice: Bool, chat: UUID? = nil) async {
        switch decision {
        case .stop(let id):
            cancelCodingJob(id)
            respond("Okay, stopped.", fromVoice: fromVoice)
        case .open(let job, let browser):
            // Already open in a tab (the page you circled, say): bring that tab forward rather than open another copy.
            if browser == nil, job.openTarget?.isFileURL != true,
               BrowserControl.show(matching: CodingAgents.pagePrefixes(pageURL: job.pageURL, folder: job.folder, projects: settings.codingProjects, openTarget: job.openTarget)) {
                reloadPages(for: job)
                respond("Here it is.", fromVoice: fromVoice)
                record("coding.open", "existing_tab")
            } else if let target = job.openTarget {
                CodingAgents.open(target, browser: browser)
                respond("Opening it.", fromVoice: fromVoice)
                record("coding.open", "target=\(target.isFileURL ? "file" : "url")")
            } else if let url = CodingAgents.runningServerURL(folder: job.folder, projects: settings.codingProjects) {
                // Its dev server is already up: just open it. Nothing for Claude to do.
                CodingAgents.open(url, browser: browser)
                respond("Opening it.", fromVoice: fromVoice)
                record("coding.open", "running")
            } else {
                // An app that needs its server (Vite, Next…): running it is the coding agent's job. It starts it detached and
                // reports the address, and Kumoro opens that in your browser.
                var t = CodingTarget(kind: job.agent, intent: .task, page: nil, editor: nil, continuing: nil)
                t.continuing = job
                await sendToCodingAgent("Start this project so I can see it in the browser. If its dev server is already running, use that. Otherwise start it detached (for example `nohup npm run dev > /tmp/dev.log 2>&1 &`), so it keeps running after you finish, and wait until it prints its local address. Finish with just that address, like http://localhost:5173/.",
                                        target: t, fromVoice: fromVoice, folder: job.folder, openWhenDone: true, browser: browser)
            }
        case .redo(let id):
            respond(await redoCodingJob(id), fromVoice: fromVoice)
        case .describe(let id):
            if let job = codingJobs.first(where: { $0.id == id }) {
                let said = describeCodingJob(job)
                if fromVoice { say(said) } else if let convID = job.conversationID ?? currentConversationID {
                    mutateConversation(convID) { $0.messages.append(Message(role: .coordinator, authorName: "Kumoro", text: said)) }
                    showBubble(said, seconds: 8)
                }
            }
        case .needsSetup:
            let have = CodingAgents.installed.first
            respond(have.map { "I don't write code myself. Connect \($0.title) in Settings › Integrations and I'll hand this to it." }
                        ?? "I don't write code myself: it goes to Claude Code or Codex. Install one, then connect it in Settings › Integrations.", fromVoice: fromVoice)
            if let chat {   // typed in the chat: say it there too, so the reply doesn't just vanish
                let note = Message(role: .coordinator, authorName: "Kumoro",
                                   text: "I don't write code myself. Connect Claude Code or Codex in **Settings › Integrations** and I'll hand this to it.")
                mutateConversation(chat) { $0.messages.append(note) }
            }
            Router.shared.openSettings(.integrations)
        case .run(let target):
            await sendToCodingAgent(text, target: target, fromVoice: fromVoice)
        }
    }

    func sendToCodingAgent(_ text: String, target inTarget: CodingTarget, fromVoice: Bool, folder preset: URL? = nil, openWhenDone: Bool = false,
                           browser: String? = nil) async {
        var target = inTarget
        guard !target.candidates.isEmpty || CodingAgents.path(for: target.kind) != nil else {
            respond("\(target.kind.title) isn't installed. Pick another in Settings › Integrations.", fromVoice: fromVoice)
            return
        }
        // Where: the job it continues, a new folder, the page's project, the editor's project, or the last one.
        let folder: URL?
        var isNew = false
        switch target.intent {
        case _ where preset != nil: folder = preset
        case .followUp: folder = target.continuing?.folder
        case .newProject:
            folder = await newProjectFolder(name: Self.projectName(from: text))
            isNew = folder != nil
        default: folder = await codingFolder(for: target.page?.url, editor: target.editor)
        }
        guard let folder else {
            respond("Okay, I won't send it.", fromVoice: fromVoice)
            circledRegion = nil
            return
        }
        if let busy = codingJobs.first(where: { $0.state == .running && $0.folder == folder }) {
            _ = busy
            respond("I'm still working on \(folder.lastPathComponent). Say “stop” to cancel, or give me a moment.", fromVoice: fromVoice)
            circledRegion = nil
            return
        }
        // Several agents turned on and none named: ask which (remembered per project if you say so).
        guard let chosen = await chooseAgent(for: target, folder: folder) else {
            respond("Okay, I won't send it.", fromVoice: fromVoice)
            circledRegion = nil
            return
        }
        target.kind = chosen
        let kind = chosen
        let readOnly = target.intent == .question
        let wantsCommands = !readOnly && Self.needsCommands(text, newProject: isNew)
        // Claude asks per command, in the notch, so there's no upfront question; the notch is also how "freely" keeps the serious ones safe.
        let bridgeUp = kind == .claudeCode ? await CodingBridge.shared.ensureStarted() : false
        guard let mode = await commandMode(kind: kind, readOnly: readOnly, wantsCommands: wantsCommands, canAskLater: bridgeUp) else {
            respond("Okay, I won't send it.", fromVoice: fromVoice)
            circledRegion = nil
            return
        }
        await startCodingJob(text, target: target, folder: folder, mode: mode, folderName: isNew ? folder.lastPathComponent : nil, fromVoice: fromVoice,
                             openWhenDone: openWhenDone, browser: browser)
    }

    /// Which agent for this request: the only one, the one remembered for the project, or whatever you pick.
    private func chooseAgent(for target: CodingTarget, folder: URL) async -> CodingAgentKind? {
        guard target.chooses else { return target.kind }
        if let saved = settings.codingAgentByProject[folder.path], target.candidates.contains(saved) { return saved }
        let alert = NSAlert()
        alert.messageText = "Which coding agent?"
        alert.informativeText = "You've turned on \(target.candidates.map(\.title).joined(separator: " and ")). Use which one for “\(folder.lastPathComponent)”?"
        for k in target.candidates { alert.addButton(withTitle: k.title) }
        alert.addButton(withTitle: "Cancel")
        let remember = NSButton(checkboxWithTitle: "Use it for this project from now on", target: nil, action: nil)
        remember.state = .on
        alert.accessoryView = remember
        NSApp.activate(ignoringOtherApps: true)
        let r = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard r >= 0, r < target.candidates.count else { return nil }
        let pick = target.candidates[r]
        if remember.state == .on { settings.codingAgentByProject[folder.path] = pick }
        return pick
    }

    private func respond(_ text: String, fromVoice: Bool) {
        if fromVoice { say(text) } else { showBubble(text, seconds: 5) }
    }

    /// Files only, or commands too. The setting decides; when a request needs commands and the setting says files only,
    /// it asks once: this time, always, or files only.
    private func commandMode(kind: CodingAgentKind, readOnly: Bool, wantsCommands: Bool, canAskLater: Bool = false) async -> CodingAgents.RunMode? {
        if readOnly { return .readOnly }
        if settings.codingAgentAccess == .editsAndCommands { return .commands }
        guard wantsCommands, !canAskLater else { return .edits }
        let alert = NSAlert()
        alert.messageText = "Can I run commands for this?"
        alert.informativeText = "This one needs to install packages or run your project (npm, tests, the build). I'll run them in the project's folder without asking each time."
        alert.addButton(withTitle: "Allow this time")
        alert.addButton(withTitle: "Always allow")
        alert.addButton(withTitle: "Files only")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .commands
        case .alertSecondButtonReturn: settings.codingAgentAccess = .editsAndCommands; return .commands
        default: return .edits
        }
    }

    /// The project folder: remembered for this site, found from the dev server or the editor, or asked once.
    func codingFolder(for pageURL: String?, editor: EditorInfo? = nil) async -> URL? {
        let key = CodingAgents.siteKey(pageURL) ?? "last"
        if let saved = settings.codingProjects[key], FileManager.default.fileExists(atPath: saved) { return URL(fileURLWithPath: saved) }
        // Only a local address can be traced to a folder by its port; a live site asks once where its code is.
        if let pageURL, CodingAgents.isDevURL(pageURL), let found = await Task.detached(operation: { CodingAgents.projectFolder(forDevURL: pageURL) }).value {
            record("coding.folder.found", "site=\(key)")
            settings.codingProjects[key] = found.path
            return found
        }
        if pageURL == nil, let editor, let found = editorFolder(editor) {
            record("coding.folder.found", "editor=\(editor.name)")
            settings.codingProjects["last"] = found.path
            return found
        }
        if pageURL == nil, let last = settings.codingProjects["last"], FileManager.default.fileExists(atPath: last) { return URL(fileURLWithPath: last) }
        // Not found (a server in Docker, a remote box): ask once, remember for this site.
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use This Folder"
        // Start where your projects are: the last one used, else the most recent job's folder.
        if let last = settings.codingProjects["last"] ?? codingJobs.last?.folder.path {
            panel.directoryURL = URL(fileURLWithPath: last, isDirectory: true).deletingLastPathComponent()
        }
        panel.message = pageURL.map { "Where's the code for \(CodingAgents.siteKey($0) ?? $0)? I'll work there." }
            ?? "Which project should I work in?"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        settings.codingProjects[key] = url.path
        return url
    }

    /// The project open in the editor or terminal: its document's repo, the terminal's folder, or the window title's name.
    private func editorFolder(_ e: EditorInfo) -> URL? {
        if let doc = e.document { return CodingAgents.projectRoot(from: doc.deletingLastPathComponent()) }
        if CodingAgents.terminalBundles.contains(e.bundleID) { return CodingAgents.terminalFolder(bundleID: e.bundleID) }
        let known = settings.codingProjects.values.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        for name in CodingAgents.projectNames(fromTitle: e.window, app: e.name) {
            if let hit = settings.codingProjects.values.first(where: { URL(fileURLWithPath: $0).lastPathComponent == name }) { return URL(fileURLWithPath: hit) }
            if let f = CodingAgents.findProject(named: name, extraRoots: known) { return f }
        }
        return nil
    }

    /// Where new projects go: your projects folder (asked once), a fresh folder named for the project.
    func newProjectFolder(name: String) async -> URL? {
        let fm = FileManager.default
        var root = settings.codingWorkspace.isEmpty ? nil : URL(fileURLWithPath: (settings.codingWorkspace as NSString).expandingTildeInPath, isDirectory: true)
        if root == nil || !fm.fileExists(atPath: root!.path) {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Put New Projects Here"
            panel.message = "Where should new projects go? Each one gets its own folder."
            let home = fm.homeDirectoryForCurrentUser
            panel.directoryURL = ["projects", "Developer", "Code", "dev"].map { home.appendingPathComponent($0) }.first { fm.fileExists(atPath: $0.path) } ?? home
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            root = url
            settings.codingWorkspace = url.path
        }
        guard let root else { return nil }
        var dir = root.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: dir.path) {
            dir = root.appendingPathComponent("\(name)-\(n)", isDirectory: true)
            n += 1
        }
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            showBubble("Couldn't create \(dir.lastPathComponent): \(error.localizedDescription)", seconds: 6)
            return nil
        }
        return dir
    }

    // MARK: Running

    func startCodingJob(_ said: String, target: CodingTarget, folder: URL, mode: CodingAgents.RunMode, folderName: String?, fromVoice: Bool,
                        openWhenDone: Bool = false, browser: String? = nil) async {
        let kind = target.kind
        let intent = target.intent
        let region = circledRegion
        circledRegion = nil
        // What they circled and the whole screen it's on, as files the agent can open.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KumoroChanges/\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var request = CodingAgents.Request(said: said, kind: intent, pageURL: target.page?.url, pageTitle: target.page?.title)
        var beforePNG: Data?, beforePrint: [UInt8]?
        request.folderName = folderName
        request.editorApp = target.editor?.name
        request.editorWindow = target.editor?.window
        if target.editor != nil, intent == .task || intent == .page { request.selection = ScreenContextService.shared.selectedText()?.text }
        // A screenshot helps when something on screen is the point (a circle, a page, an error in the editor).
        let wantsScreen = region != nil || intent == .page || (intent == .task && target.editor != nil)
        let screen = region?.screen ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        if wantsScreen, permissions.state(.screenRecording) == .allowed, let full = try? await ScreenContextService.shared.captureDisplay(screen) {
            if let png = ScreenContextService.png(full, maxSide: 1800) {
                let url = dir.appendingPathComponent("page.png")
                if (try? png.write(to: url)) != nil { request.pageImage = url }
            }
            if let r = region {
                let f = screen.frame
                let k = CGFloat(full.width) / f.width
                let px = CGRect(x: (r.rect.minX - f.minX) * k, y: (f.maxY - r.rect.maxY) * k, width: r.rect.width * k, height: r.rect.height * k).integral
                if let crop = full.cropping(to: px), let png = ScreenContextService.png(crop, maxSide: 1400) {
                    beforePNG = png
                    beforePrint = Self.screenPrint(crop)
                    let url = dir.appendingPathComponent("circled.png")
                    if (try? png.write(to: url)) != nil { request.circledImage = url }
                    request.textInCircle = await ScreenGuide.elements(from: crop).map(\.text).filter { $0.count > 1 }
                }
            }
        }
        if let r = region, target.page != nil {
            // The element under the circle's center, in top-left screen points (only when the browser allows JavaScript).
            let top = NSScreen.screens.first?.frame.maxY ?? r.screen.frame.maxY
            request.element = BrowserControl.element(atScreen: CGPoint(x: r.rect.midX, y: top - r.rect.midY))
        }
        let prompt = CodingAgents.prompt(request)
        let images = [request.circledImage, request.pageImage].compactMap { $0 }
        let convID = ensureConversation()
        var job = CodingJob(agent: kind, request: said, kind: intent, folder: folder, pageURL: target.page?.url)
        job.activity = "Reading your request"
        job.conversationID = convID
        job.startHead = CodingAgents.headCommit(in: folder)
        job.openWhenDone = openWhenDone
        job.createdFolder = folderName != nil
        // How the project looks right now, so the change can be taken back (questions change nothing).
        if intent != .question {
            let copyDir = job.undoFolder.appendingPathComponent("before", isDirectory: true)
            job.snapshot = await Task.detached { CodingUndo.snapshot(of: folder, copyDir: copyDir) }.value
        }
        if region != nil { job.beforePNG = beforePNG; job.beforePrint = beforePrint; job.circleRect = region?.rect; job.circleScreen = region?.screen.frame }
        if let browser { codingBrowsers[job.id] = browser }
        codingJobs.append(job)
        if codingJobs.count > 30 { codingJobs.removeFirst(codingJobs.count - 30) }
        settings.codingProjects["last"] = folder.path
        if intent == .newProject { settings.codingProjects[folder.lastPathComponent] = folder.path }
        record("coding.start", "agent=\(kind.rawValue) intent=\(intent) mode=\(mode) circled=\(region != nil) editor=\(target.editor != nil) dev=\(target.page != nil)")
        // Short: the notch already shows who is working, and it says when it's done.
        respond(openWhenDone ? "Starting it. I'll open it as soon as it's up." : intent == .question ? "Checking." : "Working on it.", fromVoice: fromVoice)
        let id = job.id
        let resume = intent == .followUp
        // Claude gets Kumoro's tools for this job: look at your screen, point, say. (Codex doesn't, yet.)
        var mcp: (config: String, allowed: [String])?
        if kind == .claudeCode, await CodingBridge.shared.ensureStarted() {
            let bridgeJob = CodingBridge.Job(id: id, folder: folder, circleRect: region?.rect, circleScreen: region?.screen.frame, freeCommands: mode == .commands)
            if let cfg = CodingBridge.shared.mcpConfig(for: bridgeJob) { mcp = (cfg, CodingBridge.allowedTools) }
        }
        var promptText = prompt
        if mcp != nil, intent == .page || request.circledImage != nil {
            request.canLook = true
            promptText = CodingAgents.prompt(request)
        }
        codingRuns[id] = Task { [weak self] in
            defer { Task { @MainActor in CodingBridge.shared.finish(id) } }
            for await event in CodingAgents.run(kind, mode: mode, resume: resume, prompt: promptText, folder: folder, extraDir: dir, images: kind == .claudeCode ? [] : images, mcp: mcp) {
                guard let self else { return }
                switch event {
                case .progress(let s): self.mutateCodingJob(id) { $0.activity = s }
                case .text(let s): self.mutateCodingJob(id) { $0.activity = CodingAgents.headline(s) }
                case .finished(let summary): self.codingJobEnded(id, ok: true, summary: summary)
                case .failed(let why): self.codingJobEnded(id, ok: false, summary: why)
                }
            }
            self?.codingRuns[id] = nil
        }
    }

    func mutateCodingJob(_ id: UUID, _ change: (inout CodingJob) -> Void) {
        guard let i = codingJobs.firstIndex(where: { $0.id == id }) else { return }
        change(&codingJobs[i])
    }

    /// Reloads the browser tabs that show this job's project.
    func reloadPages(for job: CodingJob) {
        guard settings.codingReloadPages else { return }
        let prefixes = CodingAgents.pagePrefixes(pageURL: job.pageURL, folder: job.folder, projects: settings.codingProjects, openTarget: job.openTarget)
        let n = BrowserControl.reload(matching: prefixes)
        if n > 0 { record("coding.reload", "tabs=\(n)") }
    }

    // MARK: Undo and redo

    /// "Undo that" for a coding job: puts every file it touched back the way it was, after asking if that would also
    /// throw away something you edited since (or move a whole new project to the Trash). Returns what to say.
    func undoCodingJob(_ id: UUID) async -> String {
        guard let job = codingJobs.first(where: { $0.id == id }) else { return "I can't find that change any more." }
        if job.undone { return "That's already undone." }
        guard job.canUndo, let snap = job.snapshot else { return "There's nothing to undo there." }
        if codingJobs.contains(where: { $0.state == .running && $0.folder == job.folder }) { return "I'm still working in \(job.folder.lastPathComponent). Say “stop” first." }
        let name = job.folder.lastPathComponent
        if job.createdFolder {
            let alert = NSAlert()
            alert.messageText = "Move “\(name)” to the Trash?"
            alert.informativeText = "I made this project, so undoing it takes the whole folder away. You can put it back from the Trash."
            alert.addButton(withTitle: "Move to Trash"); alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return "Okay, I left it." }
            do { try FileManager.default.trashItem(at: job.folder, resultingItemURL: nil) } catch { return "I couldn't move it to the Trash: \(error.localizedDescription)" }
            mutateCodingJob(id) { $0.undone = true }
            record("coding.undo", "project")
            return "Moved \(name) to the Trash."
        }
        let edited = CodingUndo.editedSince(folder: job.folder, files: job.changed, date: job.finished ?? job.started)
        if !edited.isEmpty {
            let alert = NSAlert()
            alert.messageText = "You've edited \(edited.count == 1 ? edited[0] : "\(edited.count) of these files") since"
            alert.informativeText = "Undoing brings them back to how they were before my change, so your own edits go too."
            alert.addButton(withTitle: "Undo anyway"); alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return "Okay, I left it." }
        }
        let backup = job.undoFolder.appendingPathComponent("after", isDirectory: true)
        let outcome = await Task.detached { CodingUndo.undo(folder: job.folder, snapshot: snap, changed: job.changed, backupDir: backup) }.value
        switch outcome {
        case .failed(let why): return why
        case .done(let restored, let removed, let kept):
            mutateCodingJob(id) { $0.undone = true }
            record("coding.undo", "restored=\(restored.count) removed=\(removed.count) kept=\(kept.count)")
            reloadPages(for: job)
            let n = restored.count + removed.count
            return "Undone: put \(n) file\(n == 1 ? "" : "s") back the way \(n == 1 ? "it was" : "they were")." + (kept.isEmpty ? "" : " I left \(kept.joined(separator: ", ")) alone, since there's no earlier copy.")
        }
    }

    /// "Redo that": puts back what the last undo took away.
    func redoCodingJob(_ id: UUID) async -> String {
        guard let job = codingJobs.first(where: { $0.id == id }), job.canRedo, !job.createdFolder else {
            return "Put it back from the Trash: I moved that whole project there."
        }
        let backup = job.undoFolder.appendingPathComponent("after", isDirectory: true)
        let outcome = await Task.detached { CodingUndo.redo(folder: job.folder, backupDir: backup) }.value
        switch outcome {
        case .failed(let why): return why
        case .done(let restored, _, _):
            mutateCodingJob(id) { $0.undone = false }
            record("coding.redo", "files=\(restored.count)")
            reloadPages(for: job)
            return "Done: my change is back (\(restored.count) file\(restored.count == 1 ? "" : "s"))."
        }
    }

    /// A `kumoro://undo/<job>` or `kumoro://redo/<job>` link in a chat reply. True when it was one of ours.
    @discardableResult
    func handleKumoroLink(_ url: URL) -> Bool {
        guard url.scheme == "kumoro", let id = UUID(uuidString: url.lastPathComponent) else { return false }
        let convID = codingJobs.first { $0.id == id }?.conversationID
        Task {
            let said: String
            switch url.host {
            case "undo": said = await undoCodingJob(id)
            case "redo": said = await redoCodingJob(id)
            default: return
            }
            mutateCodingJob(id) { $0.summary = said }   // Code review shows how it went
            showBubble(said, seconds: 6)
            if let convID {
                mutateConversation(convID) { $0.messages.append(Message(role: .coordinator, authorName: "Kumoro", text: said)) }
                scheduleSave()
            }
        }
        return true
    }

    /// "What did you change?", "what changed?", "what did you just do?" — about the latest coding job.
    nonisolated static func isWhatChanged(_ text: String) -> Bool {
        let t = plain(text)
        return ["what did you change", "what did you just change", "what changed", "what have you changed", "what did you do", "what did you just do", "what did you edit",
                "which files did you change", "which files changed", "show me what you changed", "what files did you change", "how much did you change"].contains { phrase in
            guard t.hasPrefix(phrase) else { return false }
            // Only harmless trailing words: "what changed in the French revolution" is a different question.
            return ["", "just now", "just then", "there", "here", "today", "in there", "in that", "in the project", "last time"].contains(String(t.dropFirst(phrase.count)).trimmingCharacters(in: .whitespaces))
        }
    }

    /// A plain summary of a job from what was recorded (no round trip to the agent).
    func describeCodingJob(_ job: CodingJob) -> String {
        var parts: [String] = []
        if let s = job.summary, !s.isEmpty { parts.append(s.hasSuffix(".") ? s : s + ".") }
        if job.changed.isEmpty { parts.append(job.kind == .question ? "I didn't change anything; that was a question." : "No files changed.") }
        else {
            let names = job.changed.prefix(5).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            parts.append("\(job.diffStat ?? "\(job.changed.count) files"): \(names)\(job.changed.count > 5 ? " and \(job.changed.count - 5) more" : "").")
        }
        if job.undone { parts.append("You've undone it.") } else if job.canUndo { parts.append("Say “undo that” to take it back.") }
        return parts.joined(separator: " ")
    }

    /// "Redo that", "put it back".
    nonisolated static func isRedo(_ text: String) -> Bool {
        let t = plain(text)
        return ["redo", "redo that", "redo it", "put it back", "put that back", "bring it back", "bring that back", "undo the undo", "actually keep it", "i want it back"].contains(t)
    }

    /// Shows the result in your normal browser: the page it changed or the project's index.html.
    func openCodingResult(_ job: CodingJob) {
        if let target = job.openTarget { CodingAgents.open(target); return }
        // Needs its server: same as saying "open it".
        Task { await performCoding(.open(job, browser: nil), text: "open it", fromVoice: false) }
    }

    func cancelCodingJob(_ id: UUID) {
        dismissQuestions(forJob: id)
        codingRuns[id]?.cancel()
        codingRuns[id] = nil
        mutateCodingJob(id) { $0.state = .cancelled; $0.finished = Date(); $0.activity = "Stopped"; $0.seen = true }
        record("coding.cancel", "")
    }

    /// Finished: the full answer goes in the chat, the red message drops out of the notch, a notification if you're
    /// elsewhere, and a line out loud.
    func codingJobEnded(_ id: UUID, ok: Bool, summary: String) {
        guard let job = codingJobs.first(where: { $0.id == id }), job.state == .running else { return }
        dismissQuestions(forJob: id)
        let asked = job.kind == .question
        let line = !ok ? "Couldn't finish: \(CodingAgents.headline(summary))" : asked ? CodingAgents.opening(summary) : CodingAgents.headline(summary)
        mutateCodingJob(id) { $0.state = ok ? .done : .failed; $0.summary = line; $0.reply = summary.trimmingCharacters(in: .whitespacesAndNewlines); $0.finished = Date(); $0.activity = ok ? "Done" : "Failed" }
        record(ok ? "coding.done" : "coding.failed", "agent=\(job.agent.rawValue) kind=\(job.kind) secs=\(Int(Date().timeIntervalSince(job.started)))")
        if ok { celebrateUntil = Date().addingTimeInterval(1.5) } else { lastErrorAt = Date() }
        // Claude changed something: reload the pages that show this project, so you see it without touching anything.
        if ok, job.kind != .question, !job.openWhenDone { reloadPages(for: job) }
        if ok, job.openWhenDone {
            if let url = CodingAgents.firstLocalURL(in: summary) {
                CodingAgents.open(url, browser: codingBrowsers[id])
                // That address is this project: a later "make this green" on that page finds it even after the server stops.
                if let key = CodingAgents.siteKey(url.absoluteString) { settings.codingProjects[key] = job.folder.path }
                record("coding.open", "served")
            } else {
                showBubble("It started, but didn't say where. Ask it for the address.", seconds: 6)
            }
        }
        // What it touched, so you can see the change and not only read about it.
        let base = job.snapshot?.stash ?? job.snapshot?.head ?? job.startHead
        let changed: [String] = job.kind == .question ? []
            : job.snapshot.map { CodingUndo.changedFiles(folder: job.folder, snapshot: $0, startedAt: job.started) } ?? CodingAgents.changedFiles(in: job.folder, since: job.startHead)
        let stat = CodingUndo.describe(CodingUndo.diffStat(folder: job.folder, since: base, changed: changed))
        mutateCodingJob(id) { $0.changed = changed; $0.diffStat = stat.isEmpty ? nil : stat }
        if ok, !changed.isEmpty, job.snapshot != nil {
            logActivity("Changed \(changed.count) file\(changed.count == 1 ? "" : "s") in \(job.folder.lastPathComponent): \(job.request.prefix(60))", who: "Kumoro",
                        undo: UndoStep(kind: .codingJob, value: id.uuidString))
        }
        // The whole reply, where you can read it, so a one-line notification isn't all there is.
        let convID = job.conversationID ?? ensureConversation()
        var body = ok ? summary.trimmingCharacters(in: .whitespacesAndNewlines) : "Couldn't finish: \(summary)"
        if !changed.isEmpty {
            body += "\n\n**Changed:** " + changed.prefix(8).map { "`\($0)`" }.joined(separator: ", ") + (changed.count > 8 ? " and \(changed.count - 8) more" : "")
                + (stat.isEmpty ? "" : " · \(stat)")
        }
        if ok, let open = CodingAgents.openTarget(pageURL: job.pageURL, folder: job.folder), job.kind != .question {
            body += "\n\n[Open it](\(open.absoluteString))"
        }
        if ok, !changed.isEmpty, job.snapshot != nil { body += (body.contains("[Open it]") ? " · " : "\n\n") + "[Undo](kumoro://undo/\(id.uuidString))" }
        // One voice: it's Kumoro's answer. Who did the work is a quiet footnote (code does leave your Mac for that service).
        let reply = Message(role: .coordinator, authorName: "Kumoro",
                            text: "\(body)\n\n_\(job.folder.lastPathComponent) · via \(job.agent.title)_")
        mutateConversation(convID) { $0.messages.append(reply) }
        if ok, job.beforePNG != nil { Task { await self.observeChange(job, convID: convID, messageID: reply.id) } }
        scheduleSave()
        postNotchMessage(NotchMessage(from: "Kumoro", symbol: "sparkles", eye: true, text: line, kind: ok ? .done : .failed,
                                      target: .conversation(convID)),
                         notification: (ok ? "Done" : "Couldn't finish", "“\(job.request.prefix(80))”"))
        announce(line, spoken: ok ? line : "I couldn't finish that.")
    }

    /// Looks at the circled part of the page again once it has reloaded, and puts before and after in the chat — plus
    /// an honest line on whether anything there changed.
    func observeChange(_ job: CodingJob, convID: UUID, messageID: UUID) async {
        guard let rect = job.circleRect, let frame = job.circleScreen, let beforePNG = job.beforePNG, let beforePrint = job.beforePrint,
              permissions.state(.screenRecording) == .allowed,
              let screen = NSScreen.screens.first(where: { $0.frame == frame }) else { return }
        try? await Task.sleep(for: .seconds(2.5))   // a dev server hot-reloads within a second or two
        guard let full = try? await ScreenContextService.shared.captureDisplay(screen) else { return }
        let k = CGFloat(full.width) / frame.width
        let px = CGRect(x: (rect.minX - frame.minX) * k, y: (frame.maxY - rect.maxY) * k, width: rect.width * k, height: rect.height * k).integral
        guard let crop = full.cropping(to: px), let afterPNG = ScreenContextService.png(crop, maxSide: 1400) else { return }
        let changed = Self.screenChanged(beforePrint, Self.screenPrint(crop))
        var before = ContextAttachment(kind: .region, label: "Before"); before.imagePNG = beforePNG
        var after = ContextAttachment(kind: .region, label: "After"); after.imagePNG = afterPNG
        mutateMessage(convID, messageID) {
            $0.attachments = [before, after]
            $0.text += changed ? "\n\nI looked at that spot again: it changed." : "\n\nI looked at that spot again and it looks the same. The page may need a reload, or the change is somewhere else."
        }
        record("coding.observed", "changed=\(changed)")
    }

    /// You looked (opened Kumoro, clicked the message): the red badge goes away.
    func markCodingSeen() {
        for i in codingJobs.indices where codingJobs[i].state != .running { codingJobs[i].seen = true }
    }

    /// Finished changes you haven't looked at yet.
    var unseenCodingJobs: Int { codingJobs.filter { $0.state != .running && !$0.seen }.count }
    var runningCodingJobs: [CodingJob] { codingJobs.filter { $0.state == .running } }
    /// For the peek: what's running, then how the last one ended if you haven't looked (two at most).
    var peekCodingJobs: [CodingJob] {
        Array((runningCodingJobs + codingJobs.filter { $0.state != .running && !$0.seen }.suffix(1)).suffix(2))
    }
}
