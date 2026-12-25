import AppKit
import Foundation

/// The coding agent you already use (Claude Code, Codex, OpenCode). Kumoro doesn't run its own harness for code:
/// it hands the request (what you circled, the page, what you said) to that CLI in the project's folder, headless,
/// and watches it until it's done.
enum CodingAgentKind: String, Codable, CaseIterable, Identifiable {
    case claudeCode, codex, codexLocal, openCode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .codexLocal: "Codex with a local model"
        case .openCode: "OpenCode"
        }
    }

    /// The short name used in the notch and in speech ("Claude made it green").
    var shortName: String {
        switch self {
        case .claudeCode: "Claude"
        case .codex, .codexLocal: "Codex"
        case .openCode: "OpenCode"
        }
    }

    var blurb: String {
        switch self {
        case .claudeCode: "Anthropic's coding agent, on your Claude login."
        case .codex: "OpenAI's coding agent, on your ChatGPT login."
        case .codexLocal: "Open-source model in LM Studio or Ollama, through Codex (--oss). Nothing leaves your Mac."
        case .openCode: "Open-source coding agent, with whichever model you set it up with."
        }
    }

    var symbol: String {
        switch self {
        case .claudeCode: "asterisk"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .codexLocal: "desktopcomputer"
        case .openCode: "curlybraces"
        }
    }

    var command: String {
        switch self {
        case .claudeCode: "claude"
        case .codex, .codexLocal: "codex"
        case .openCode: "opencode"
        }
    }

    var installHint: String {
        switch self {
        case .claudeCode: "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex, .codexLocal: "brew install codex"
        case .openCode: "brew install sst/tap/opencode"
        }
    }

    /// Requests leave the Mac (for the privacy note).
    var isCloud: Bool { self == .claudeCode || self == .codex }
}

/// How much the coding agent may do without asking (it runs headless, so nobody is there to approve a step).
enum CodingAgentAccess: String, Codable, CaseIterable, Identifiable {
    /// Edit files in the project; ask me (in the notch) before running commands.
    case edits
    /// Edit files and run commands without asking, except serious ones (pushing, deleting broadly, deploying), which still ask.
    case editsAndCommands

    var id: String { rawValue }
    var title: String { self == .edits ? "Edit files; ask me before commands" : "Edit files and run commands freely" }
    /// The permission-card menu, worded like Claude's own mode menu.
    var menuTitle: String { self == .edits ? "Ask before commands (Manual)" : "Run commands freely (serious ones still ask)" }
    var shortTitle: String { self == .edits ? "Manual" : "Run freely" }
    var icon: String { self == .edits ? "hand.raised" : "bolt" }
}

enum CodingAgents {
    // MARK: Finding the CLI

    /// Where each CLI usually lives (apps started from Finder don't get the shell's PATH).
    static func path(for kind: CodingAgentKind) -> String? {
        if kind == .claudeCode, let p = ClaudeCodeRunner.cli { return p }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.opencode/bin", "\(home)/.bun/bin",
                    "\(home)/.npm-global/bin", "\(home)/.volta/bin", "\(home)/bin"]
        return dirs.map { "\($0)/\(kind.command)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var installed: [CodingAgentKind] { CodingAgentKind.allCases.filter { path(for: $0) != nil } }

    // MARK: Is this page your own app?

    /// A page served from this Mac or the local network while you develop it: localhost, 127.0.0.1, *.localhost,
    /// *.test, *.local, or a private address with a port.
    static func isDevURL(_ raw: String?) -> Bool {
        guard let raw, let url = URL(string: raw) else { return false }
        if url.isFileURL { return true }
        guard let host = url.host?.lowercased() else { return false }
        if ["localhost", "127.0.0.1", "0.0.0.0", "::1", "[::1]"].contains(host) { return true }
        if [".localhost", ".test", ".local", ".internal"].contains(where: { host.hasSuffix($0) }) { return true }
        let privateNet = host.hasPrefix("192.168.") || host.hasPrefix("10.") || (host.hasPrefix("172.") && (16...31).contains(Int(host.split(separator: ".").dropFirst().first ?? "") ?? 0))
        return privateNet && url.port != nil
    }

    /// "localhost:3000" — the key a project folder is remembered under.
    static func siteKey(_ raw: String?) -> String? {
        guard let raw, let url = URL(string: raw) else { return nil }
        if url.isFileURL { return url.deletingLastPathComponent().path }
        guard let host = url.host?.lowercased() else { return nil }
        let port = url.port ?? (url.scheme == "https" ? 443 : 80)
        return "\(host):\(port)"
    }

    // MARK: Which folder is the site's code in?

    /// The dev server listening on the page's port, and the folder it runs in (walked up to the project root).
    /// `lsof` needs no permission for your own processes.
    static func projectFolder(forDevURL raw: String) -> URL? {
        guard let url = URL(string: raw) else { return nil }
        if url.isFileURL { return projectRoot(from: url.deletingLastPathComponent()) }
        let port = url.port ?? (url.scheme == "https" ? 443 : 80)
        let pids = run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"])
            .split(whereSeparator: \.isNewline).compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
        for pid in pids {
            // "-Fn" prints "p<pid>", "fcwd", "n<path>".
            let out = run("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"])
            guard let line = out.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("n/") }) else { continue }
            let dir = URL(fileURLWithPath: String(line.dropFirst()), isDirectory: true)
            if dir.path == "/" || dir.path == FileManager.default.homeDirectoryForCurrentUser.path { continue }
            return projectRoot(from: dir)
        }
        return nil
    }

    /// Up from `dir` to the nearest folder with a .git (a monorepo package's server still edits in the repo).
    static func projectRoot(from dir: URL) -> URL {
        var d = dir.standardizedFileURL
        for _ in 0..<6 {
            if FileManager.default.fileExists(atPath: d.appendingPathComponent(".git").path) { return d }
            let up = d.deletingLastPathComponent()
            if up.path == d.path || up.path == "/" { break }
            d = up
        }
        return dir.standardizedFileURL
    }

    private static func run(_ tool: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: What changed

    /// The commit the project is at (nil: not a git repo, or no commits yet).
    static func headCommit(in folder: URL) -> String? {
        let out = run("/usr/bin/git", ["-C", folder.path, "rev-parse", "--verify", "-q", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? nil : out
    }

    /// Files the agent touched: changed since `since` (commits and uncommitted edits) plus new ones. With no earlier commit,
    /// everything in the project counts (it was new).
    static func changedFiles(in folder: URL, since: String?) -> [String] {
        func lines(_ args: [String]) -> [String] {
            run("/usr/bin/git", ["-C", folder.path] + args).split(whereSeparator: \.isNewline).map(String.init)
        }
        var files = Set(lines(["ls-files", "--others", "--exclude-standard"]))
        if let since { files.formUnion(lines(["diff", "--name-only", since])) } else { files.formUnion(lines(["ls-files"])) }
        return files.sorted()
    }

    /// What "Open" shows for a finished job: the page it changed; else the HTML page it made (the one whose name fits the
    /// request if there are several); else the project's index.html; else nothing.
    static func openTarget(pageURL: String?, folder: URL, changed: [String] = [], request: String = "") -> URL? {
        if let pageURL, let u = URL(string: pageURL) { return u }
        // A React/Vite/Next project's index.html is a blank page from disk: it needs its server.
        if needsServer(folder) { return nil }
        let fm = FileManager.default
        let pages = changed.filter { $0.lowercased().hasSuffix(".html") && !$0.contains("node_modules/") }
        if !pages.isEmpty {
            let asked = Set(tokens(request))
            let best = pages.first { p in !asked.isDisjoint(with: tokens(((p as NSString).lastPathComponent as NSString).deletingPathExtension)) }
                ?? pages.first { ($0 as NSString).lastPathComponent == "index.html" } ?? pages[0]
            let url = folder.appendingPathComponent(best)
            if fm.fileExists(atPath: url.path) { return url }
        }
        let index = folder.appendingPathComponent("index.html")
        return fm.fileExists(atPath: index.path) ? index : nil
    }

    /// A bundler or framework in package.json (Vite, Next, React…): its index.html is a blank page from disk.
    static func needsServer(_ folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let deps = Set((o["dependencies"] as? [String: Any] ?? [:]).keys).union((o["devDependencies"] as? [String: Any] ?? [:]).keys)
        let frameworks: Set<String> = ["vite", "next", "react", "react-dom", "react-scripts", "webpack", "parcel", "svelte", "vue", "@angular/core", "astro", "nuxt",
                                       "solid-js", "@remix-run/react", "gatsby", "snowpack", "preact", "@sveltejs/kit", "expo"]
        return !deps.isDisjoint(with: frameworks)
    }

    /// Lowercase words (letters and digits): "calculator-app.html" → [calculator, app, html].
    static func tokens(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    // MARK: A project's pages

    /// Addresses whose tabs show this project: the page it changed, the local addresses remembered for its folder
    /// ("localhost:5173" → http://localhost:5173), and its index.html / page file.
    static func pagePrefixes(pageURL: String?, folder: URL, projects: [String: String], openTarget: URL?) -> [String] {
        var out: [String] = []
        if let pageURL { out.append(pageURL) }
        for (key, path) in projects where path == folder.path && key.contains(":") && !key.hasPrefix("/") {
            out.append("http://\(key)"); out.append("https://\(key)")
        }
        if let t = openTarget, t.isFileURL { out.append(t.absoluteString) }
        return Array(Set(out)).sorted()
    }

    /// The address of this project's dev server, when one is listening right now (lsof, like finding the folder from a port).
    static func runningServerURL(folder: URL, projects: [String: String]) -> URL? {
        for (key, path) in projects.sorted(by: { $0.key < $1.key }) where path == folder.path && key.contains(":") && !key.hasPrefix("/") {
            guard let port = Int(key.split(separator: ":").last ?? "") else { continue }
            if !run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return URL(string: "http://\(key)/")
            }
        }
        return nil
    }

    // MARK: Opening the result

    static let browsers: [(name: String, bundle: String)] = [
        ("chrome", "com.google.Chrome"), ("safari", "com.apple.Safari"), ("firefox", "org.mozilla.firefox"), ("arc", "company.thebrowser.Browser"),
        ("brave", "com.brave.Browser"), ("edge", "com.microsoft.edgemac"),
    ]

    /// "Open it", "show me", "show me the calculator", "let me see it", "open it in Chrome".
    struct OpenRequest: Equatable {
        var browser: String?
        /// What they named ("calculator"); empty for "it", "that", "the app", "what Claude made".
        var subject: [String] = []
        /// Just "show me" / "open": only meant right after a job finished.
        var bare = false
    }

    private static let genericSubject: Set<String> = ["it", "that", "this", "the", "thing", "things", "result", "results", "app", "apps", "site", "sites", "page", "pages",
                                                      "website", "websites", "project", "change", "changes", "preview", "one", "what", "claude", "codex", "created", "made",
                                                      "built", "just", "now", "you", "me", "a", "my", "to", "up", "new", "latest", "last", "output", "work", "file"]

    static func openRequest(_ text: String) -> OpenRequest? {
        var t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        t = t.replacingOccurrences(of: #"^((hey )?kumoro|okay|ok|so|um|and|yes|yeah|yep|sure|now|then)[ ,]+|^(can|could|would|will) you (please )?|^please |^go ahead and "#,
                                   with: "", options: .regularExpression)
        let browser = browsers.first { t.contains($0.name) }?.bundle
        t = t.replacingOccurrences(of: #"\s+(in|on|with|using)\s+(the |my |a )?(normal |default |real |regular )?(browser|chrome|safari|firefox|arc|brave|edge|google chrome)( browser)?"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+on (my )?screen|\s+(to|for) me"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let verb = #"(open|show|launch|preview|view|see|display|pull up|let me see|can i see|i want to see|i wanna see|look at)( me)?( up)?"#
        if t.range(of: "^" + verb + "$", options: .regularExpression) != nil { return OpenRequest(browser: browser, subject: [], bare: true) }
        if t.range(of: #"^open (in|with) (the |my )?(normal |default )?(browser|chrome|safari|firefox|arc|brave|edge)$"#, options: .regularExpression) != nil {
            return OpenRequest(browser: browser, subject: [], bare: false)
        }
        guard let r = t.range(of: "^" + verb + #"\s+(.+)$"#, options: .regularExpression) else { return nil }
        let rest = String(t[r]).replacingOccurrences(of: "^" + verb + #"\s+"#, with: "", options: .regularExpression)
        let w = tokens(rest)
        guard !w.isEmpty, w.count <= 5, w.allSatisfy({ !["and", "then", "delete", "remove", "send"].contains($0) }) else { return nil }
        return OpenRequest(browser: browser, subject: w.filter { !genericSubject.contains($0) }, bare: false)
    }

    /// Does what they named ("calculator") appear in the job (its folder, request, files)?
    static func subjectMatches(_ subject: [String], in haystack: String) -> Bool {
        func stem(_ w: String) -> String { w.hasSuffix("s") && w.count > 3 ? String(w.dropLast()) : w }
        let hay = Set(tokens(haystack).map(stem))
        return subject.contains { hay.contains(stem($0)) }
    }

    /// The first local address in an agent's closing words ("Running at http://localhost:5173/").
    static func firstLocalURL(in text: String) -> URL? {
        guard let r = text.range(of: #"https?://(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|[\w.-]+\.(localhost|test|local))(:\d+)?[^\s)"'`>\]]*"#, options: .regularExpression) else { return nil }
        return URL(string: String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;")).replacingOccurrences(of: "0.0.0.0", with: "localhost"))
    }

    /// Opens `url` in your normal browser (or the one you named), as a new tab — never over the tab you're on.
    @MainActor static func open(_ url: URL, browser bundle: String? = nil) {
        let ws = NSWorkspace.shared
        let probe = URL(string: "https://example.com")!
        let app = bundle.flatMap { ws.urlForApplication(withBundleIdentifier: $0) } ?? ws.urlForApplication(toOpen: probe)
        if let app { ws.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) } else { ws.open(url) }
    }

    // MARK: Editors and terminals

    static let editorBundles: Set<String> = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.vscodium",
        "dev.zed.Zed", "com.apple.dt.Xcode", "com.sublimetext.4", "com.sublimetext.3", "com.panic.Nova", "com.barebones.bbedit",
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm",
    ]
    static let terminalBundles: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
                                               "net.kovidgoyal.kitty", "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm"]

    /// A code editor, IDE or terminal is in front.
    static func isEditor(bundleID: String, name: String) -> Bool {
        editorBundles.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.") || bundleID.hasPrefix("com.google.android.studio")
            || name.localizedCaseInsensitiveContains("Antigravity") || name.localizedCaseInsensitiveContains("Cursor")
    }

    /// Project names in an editor's window title: "Hero.tsx — shop — Visual Studio Code" → ["shop"].
    static func projectNames(fromTitle title: String, app: String) -> [String] {
        let noise = ["visual studio code", "cursor", "windsurf", "zed", "xcode", "antigravity", "untitled", "welcome", "settings", "extension"]
        // Split on dashes and bars with spaces around them, so names like "my-shop" stay whole.
        let parts = title.replacingOccurrences(of: #"\s[—–|•-]\s"#, with: "\u{1}", options: .regularExpression).components(separatedBy: "\u{1}")
            .map { $0.replacingOccurrences(of: #"\s*\[[^\]]*\]"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces) }   // "[WSL: Ubuntu]"
            .filter { !$0.isEmpty }
        return parts.filter { p in
            let l = p.lowercased()
            if noise.contains(where: { l == $0 || l.hasPrefix($0 + " ") || l.hasPrefix($0 + "-") }) || l == app.lowercased() { return false }
            if p.split(separator: " ").count > 3 { return false }   // a sentence, not a folder name
            let ext = (p as NSString).pathExtension
            return ext.isEmpty || ext.count > 5   // "Hero.tsx" is a file, not the project
        }
    }

    /// Where the project called `name` lives: a folder of that name in the usual places (with a .git or manifest).
    static func findProject(named name: String, extraRoots: [URL] = []) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let roots = extraRoots + ["projects", "Developer", "Code", "code", "dev", "src", "work", "repos", "GitHub", "Documents/GitHub", "Documents",
                                  "Desktop", ""].map { $0.isEmpty ? home : home.appendingPathComponent($0, isDirectory: true) }
        let markers = [".git", "package.json", "Package.swift", "pyproject.toml", "Cargo.toml", "go.mod", "pom.xml", "build.gradle", "Gemfile",
                       "composer.json", "CMakeLists.txt", "Makefile", "requirements.txt", "deno.json"]
        func isProject(_ u: URL) -> Bool {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &dir), dir.boolValue else { return false }
            return markers.contains { fm.fileExists(atPath: u.appendingPathComponent($0).path) } || u.path.hasPrefix(home.appendingPathComponent("projects").path)
        }
        for root in roots {
            let direct = root.appendingPathComponent(name, isDirectory: true)
            if isProject(direct) { return direct }
            // one level down (workspace folders like ~/Developer/work/shop)
            for child in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [] {
                let nested = child.appendingPathComponent(name, isDirectory: true)
                if child.lastPathComponent != name, isProject(nested), fm.fileExists(atPath: nested.appendingPathComponent(".git").path) { return nested }
            }
        }
        return nil
    }

    /// The folder the front terminal's shell is in: the working directory of the foreground process on its tty.
    @MainActor static func terminalFolder(bundleID: String) -> URL? {
        let tty: String?
        switch bundleID {
        case "com.apple.Terminal": tty = try? SystemControls.script("tell application \"Terminal\" to get tty of selected tab of front window")
        case "com.googlecode.iterm2": tty = try? SystemControls.script("tell application \"iTerm2\" to tell current session of current window to get tty")
        default: tty = nil
        }
        guard let tty = tty?.trimmingCharacters(in: .whitespacesAndNewlines), tty.hasPrefix("/dev/tty") else { return nil }
        let pids = run("/bin/ps", ["-t", String(tty.dropFirst(5)), "-o", "pid=,stat="]).split(whereSeparator: \.isNewline).compactMap { line -> Int32? in
            let f = line.split(separator: " ")
            return f.count == 2 && f[1].contains("+") ? Int32(f[0]) : nil   // "+" = foreground
        }
        for pid in pids.reversed() {
            let out = run("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"])
            if let line = out.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("n/") }) {
                let dir = URL(fileURLWithPath: String(line.dropFirst()), isDirectory: true)
                if dir.path != "/" && dir.path != FileManager.default.homeDirectoryForCurrentUser.path { return projectRoot(from: dir) }
            }
        }
        return nil
    }

    // MARK: The request

    /// What the work is.
    enum Kind: String, Codable, Equatable {
        case page          // a change to your own app, on its localhost page
        case task          // coding work in a project (editor, terminal, or named)
        case newProject    // start something new in an empty folder
        case question      // about the code; answer only, change nothing
        case followUp      // "now also…": continues the agent's last session
    }

    struct Request {
        var said: String
        var kind: Kind = .page
        var pageURL: String?
        var pageTitle: String?
        /// The circled part of the screen, and the whole screen it's on (paths the agent can open).
        var circledImage: URL?
        var pageImage: URL?
        /// The element under the circle, read from the page (outerHTML, selector, styles), when the browser allows it.
        var element: String?
        var textInCircle: [String] = []
        /// Where they were typing: the editor or terminal, its window, and the text they had selected.
        var editorApp: String?
        var editorWindow: String?
        var selection: String?
        var folderName: String?
        /// The agent has Kumoro's `look` tool for this job.
        var canLook = false
    }

    /// What the agent is told. Plain and specific: what you said, where you pointed, where you were.
    static func prompt(_ r: Request) -> String {
        let commit = "Don't commit or push unless the request says to."
        let closing = "Finish with ONE short sentence saying what you did, for a notification (e.g. “Made the Sign up button green in Hero.tsx.”). You are speaking as the user's own assistant, Kumoro: first person, plain words, and never mention Claude, Codex or any tool."
        var lines: [String]
        switch r.kind {
        case .newProject:
            return ["Create a new project from this request: “\(r.said)”", "",
                    "You're in a new, empty folder\(r.folderName.map { " (“\($0)”)" } ?? ""). Scaffold the project here. If they didn't name a stack, pick the most common, well-supported one for this kind of thing.",
                    "Set it up so it actually runs: install dependencies, add a short README with how to run and test it, add a sensible .gitignore, and `git init` with one initial commit. Never push anywhere.",
                    "Run it or its tests once to check that it works.",
                    "Finish with ONE short sentence saying what you made and the command to run it (e.g. “Made a Vite + React todo app; run `npm run dev`.”). You are speaking as the user's own assistant, Kumoro: first person, plain words, and never mention Claude, Codex or any tool."]
                .joined(separator: "\n")
        case .question:
            return ["The user asked a question about their code: “\(r.said)”", "",
                    "Read whatever you need in this project and answer. Do NOT change any files.",
                    "Answer in plain words, at most four short sentences, naming files and functions. Put the answer itself in your final message. You are speaking as the user's own assistant, Kumoro: first person, and never mention Claude, Codex or any tool."]
                .joined(separator: "\n")
        case .followUp:
            lines = ["Continue from where you left off. The user now says:", "", "“\(r.said)”", ""]
        case .page:
            lines = ["The user is looking at their app in the browser and asked for a change:", "", "“\(r.said)”", ""]
        case .task:
            lines = ["The user asked for this in their project:", "", "“\(r.said)”", ""]
            if let app = r.editorApp { lines.append("They were in \(app)\(r.editorWindow.map { ", window “\($0)”" } ?? "") when they asked.") }
        }
        if let u = r.pageURL { lines.append("Page: \(r.pageTitle.map { "“\($0)” " } ?? "")\(u)") }
        if let sel = r.selection, !sel.isEmpty { lines += ["They had this selected:", "```", String(sel.prefix(2_000)), "```"] }
        if let c = r.circledImage {
            lines.append("They circled the part they mean. Screenshot of just that area: \(c.path)")
            lines.append("“it”, “this”, “here” mean what's inside that circle.")
        }
        if let p = r.pageImage { lines.append("Screenshot of the whole screen, for context (an error message may be visible): \(p.path)") }
        if !r.textInCircle.isEmpty { lines.append("Text inside the circle: " + r.textInCircle.prefix(20).map { "“\($0)”" }.joined(separator: ", ")) }
        if let e = r.element { lines += ["", "The element under the circle, read from the live page:", e] }
        if r.kind == .followUp { lines += ["", commit, closing]; return lines.joined(separator: "\n") }
        lines += ["",
                  "Look at the screenshots first, then find the relevant code (search for the text and names above) and do it.",
                  "Keep it to what they asked: the smallest change that does it, in the project's existing style. \(commit)"]
        if r.kind == .page { lines.append("The dev server hot-reloads, so there's no need to start it.") }
        if r.canLook && (r.kind == .page || r.circledImage != nil) {
            lines.append("For a visual change, once it's done (and the page has reloaded), use your look tool once to check it really looks right, and fix it if not. You may highlight what you changed.")
        }
        lines.append(closing)
        return lines.joined(separator: "\n")
    }

    // MARK: Running it

    enum Event: Equatable {
        case progress(String)   // "Editing Hero.tsx", "Running npm test"
        case text(String)       // the agent's own words as they arrive
        case finished(summary: String)
        case failed(String)
    }

    /// How much the agent may do on this run.
    enum RunMode { case readOnly, edits, commands }

    static func mode(for access: CodingAgentAccess, readOnly: Bool, commands: Bool) -> RunMode {
        readOnly ? .readOnly : (commands || access == .editsAndCommands) ? .commands : .edits
    }

    /// The command line for `kind`: arguments, and images passed natively where the CLI takes them.
    static func arguments(_ kind: CodingAgentKind, mode: RunMode, resume: Bool = false, prompt: String, folder: URL, extraDir: URL?,
                          images: [URL], lastMessageFile: URL, mcp: (config: String, allowed: [String])? = nil) -> [String] {
        switch kind {
        case .claudeCode:
            // Files are edited without asking; with commands on, the shell is allowed too (a headless run can't ask).
            // (The CLI's "auto" mode was tried and refuses to write files when nobody is there to answer.)
            var a = ["-p", prompt, "--output-format", "stream-json", "--verbose",
                     "--permission-mode", mode == .readOnly ? "plan" : "acceptEdits"]
            // With Kumoro's tools connected, every permission question goes to the notch (see CodingApprovals); "commands freely"
            // is then decided there (everything but the serious ones). Without them, commands mode allows the shell outright.
            var allowed: [String] = (mode == .commands && mcp == nil) ? ["Bash"] : []
            if let mcp {
                a += ["--mcp-config", mcp.config]
                allowed += mcp.allowed
                if mode != .readOnly { a += ["--permission-prompt-tool", "mcp__kumoro__approve"] }
            }
            if !allowed.isEmpty { a += ["--allowedTools", allowed.joined(separator: ",")] }
            if resume { a.append("--continue") }
            if let extraDir { a += ["--add-dir", extraDir.path] }   // so it may open the screenshots
            return a
        case .codex, .codexLocal:
            let sandbox = mode == .readOnly ? "read-only" : "workspace-write"
            // Commands run inside the project's sandbox; network is opened only so installs and fetches work.
            let network = mode == .commands ? ["-c", "sandbox_workspace_write.network_access=true"] : []
            var a: [String]
            if resume && kind == .codex {
                a = ["exec", "resume", "--last", "--json", "--skip-git-repo-check", "-o", lastMessageFile.path, "-c", "sandbox_mode=\"\(sandbox)\""]
            } else {
                a = ["exec", "--json", "-C", folder.path, "--skip-git-repo-check", "-o", lastMessageFile.path, "-s", sandbox]
                if kind == .codexLocal { a.append("--oss") }
            }
            a += network
            for i in images { a += ["-i", i.path] }
            a.append(prompt)
            return a
        case .openCode:
            return resume ? ["run", "--continue", prompt] : ["run", prompt]
        }
    }

    /// Runs the agent in `folder` and streams what it's doing. Cancelling the stream stops the agent.
    static func run(_ kind: CodingAgentKind, mode: RunMode, resume: Bool = false, prompt: String, folder: URL, extraDir: URL?,
                    images: [URL], mcp: (config: String, allowed: [String])? = nil) -> AsyncStream<Event> {
        AsyncStream { continuation in
            guard let cli = path(for: kind) else {
                continuation.yield(.failed("\(kind.title) isn't installed (\(kind.installHint))."))
                continuation.finish()
                return
            }
            let last = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-\(UUID().uuidString).txt")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = arguments(kind, mode: mode, resume: resume, prompt: prompt, folder: folder, extraDir: extraDir, images: images, lastMessageFile: last, mcp: mcp)
            p.currentDirectoryURL = folder
            // A GUI app's PATH is bare; the agent's own tools (node, git, npm) need the usual places.
            var env = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            env["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.bun/bin", env["PATH"] ?? "/usr/bin:/bin"]
                .joined(separator: ":")
            p.environment = env
            let stdout = Pipe(), stderr = Pipe()
            p.standardOutput = stdout; p.standardError = stderr
            p.standardInput = FileHandle.nullDevice
            let task = Task.detached {
                do {
                    try p.run()
                    var said: [String] = []
                    var resultText: String?
                    var failure: String?
                    for try await line in stdout.fileHandleForReading.bytes.lines {
                        if Task.isCancelled { break }
                        for e in parse(line, kind: kind) {
                            switch e {
                            case .text(let t): said.append(t); continuation.yield(e)
                            case .finished(let s): resultText = s
                            case .failed(let f): failure = f
                            case .progress: continuation.yield(e)
                            }
                        }
                    }
                    p.waitUntilExit()
                    if Task.isCancelled { continuation.finish(); return }
                    let fromFile = (try? String(contentsOf: last, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
                    try? FileManager.default.removeItem(at: last)
                    if let failure {
                        continuation.yield(.failed(failure))
                    } else if p.terminationStatus != 0 {
                        let err = String(decoding: (try? stderr.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
                        let reason = err.split(whereSeparator: \.isNewline).last.map(String.init) ?? "exited with \(p.terminationStatus)"
                        continuation.yield(.failed(String(reason.prefix(240))))
                    } else {
                        let final = [fromFile, resultText, said.last].compactMap { $0 }.first { !$0.isEmpty } ?? "Done."
                        continuation.yield(.finished(summary: final))
                    }
                } catch {
                    continuation.yield(.failed(error.localizedDescription))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
                if p.isRunning { p.terminate() }
            }
        }
    }

    /// One line of the agent's output → what happened. Claude and Codex print JSON events; OpenCode prints text.
    static func parse(_ line: String, kind: CodingAgentKind) -> [Event] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.hasPrefix("{"), let o = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] else {
            // Plain text (OpenCode, or a CLI's own notes): the latest line is what it's doing.
            let plain = trimmed.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            return kind == .openCode && !plain.isEmpty ? [.text(plain)] : []
        }
        switch kind {
        case .claudeCode:
            switch o["type"] as? String {
            case "assistant":
                let blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                return blocks.compactMap { b in
                    if b["type"] as? String == "tool_use" { return .progress(step(tool: b["name"] as? String ?? "", input: b["input"] as? [String: Any] ?? [:])) }
                    if b["type"] as? String == "text", let t = b["text"] as? String, !t.isEmpty { return .text(t) }
                    return nil
                }
            case "result":
                if o["is_error"] as? Bool == true { return [.failed((o["result"] as? String) ?? (o["subtype"] as? String) ?? "Claude Code failed")] }
                return [.finished(summary: (o["result"] as? String) ?? "")]
            default: return []
            }
        case .codex, .codexLocal:
            let type = o["type"] as? String ?? ""
            if type == "error" || type == "turn.failed" {
                var msg = (o["message"] as? String) ?? ((o["error"] as? [String: Any])?["message"] as? String) ?? "Codex failed"
                // The API's error often comes wrapped as JSON text: keep just its message.
                if let inner = try? JSONSerialization.jsonObject(with: Data(msg.utf8)) as? [String: Any],
                   let m = (inner["error"] as? [String: Any])?["message"] as? String ?? inner["message"] as? String { msg = m }
                return [.failed(msg)]
            }
            guard let item = o["item"] as? [String: Any] else { return [] }
            switch item["type"] as? String {
            case "command_execution" where type == "item.started":
                return [.progress("Running \(short((item["command"] as? String) ?? "a command"))")]
            case "file_change" where type == "item.completed":
                let files = (item["changes"] as? [[String: Any]] ?? []).compactMap { ($0["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } }
                return [.progress(files.isEmpty ? "Editing files" : "Edited \(files.prefix(3).joined(separator: ", "))")]
            case "agent_message" where type == "item.completed":
                return ((item["text"] as? String).map { [.text($0)] }) ?? []
            case "reasoning" where type == "item.completed":
                return [.progress("Thinking")]
            default: return []
            }
        case .openCode:
            return []
        }
    }

    /// "Editing Hero.tsx", "Running npm test", "Searching for “Sign up”".
    static func step(tool: String, input: [String: Any]) -> String {
        let file = (input["file_path"] as? String ?? input["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
        switch tool {
        case "Edit", "MultiEdit", "Write": return "Editing \(file ?? "a file")"
        case "Read": return "Reading \(file ?? "a file")"
        case "Grep": return "Searching for “\(short(input["pattern"] as? String ?? ""))”"
        case "Glob": return "Looking for files"
        case "Bash": return "Running \(short(input["command"] as? String ?? "a command"))"
        case "TodoWrite": return "Planning"
        default: return tool.isEmpty ? "Working" : tool
        }
    }

    private static func short(_ s: String) -> String {
        let one = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
        return one.count > 40 ? String(one.prefix(39)) + "…" : one
    }

    /// The start of an answer (questions), cut to one line.
    static func opening(_ summary: String) -> String {
        let plain = summary.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        let first = plain.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "Done."
        return first.count > 140 ? String(first.prefix(139)) + "…" : first
    }

    /// The agent's closing words, cut to one line for the notch and the notification.
    static func headline(_ summary: String) -> String {
        let plain = summary.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        let lines = plain.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // It was asked to end with one sentence: that's the last line.
        let last = lines.last ?? "Done."
        return last.count > 140 ? String(last.prefix(139)) + "…" : last
    }
}
