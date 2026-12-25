import Foundation
import Testing
@testable import Kumoro

@Suite struct CodingAgentTests {
    @Test func devURLsAreYourOwnApp() {
        for u in ["http://localhost:3000/", "http://127.0.0.1:5173/pricing", "https://myapp.test", "http://shop.localhost:8080",
                  "http://192.168.1.20:3000", "http://10.0.0.4:8000", "file:///Users/me/site/index.html"] {
            #expect(CodingAgents.isDevURL(u), "\(u)")
        }
        for u in ["https://github.com", "https://localhost.com", "http://192.168.1.20", "https://news.ycombinator.com:443", nil] {
            #expect(!CodingAgents.isDevURL(u), "\(u ?? "nil")")
        }
    }

    @Test func siteKeyIsHostAndPort() {
        #expect(CodingAgents.siteKey("http://localhost:3000/about?x=1") == "localhost:3000")
        #expect(CodingAgents.siteKey("https://app.test/") == "app.test:443")
        #expect(CodingAgents.siteKey("http://127.0.0.1/") == "127.0.0.1:80")
    }

    @Test func changeRequestsNotQuestions() {
        for t in ["make it green", "Can you make this red?", "change the title to Welcome", "move this to the left",
                  "please remove this", "this should be bigger", "turn the button blue", "hey kumoro, make it bold",
                  "could you center this", "use a rounder corner here"] {
            #expect(AppState.isChangeRequest(t), "\(t)")
        }
        for t in ["what is this?", "why is this red", "how do I change this", "explain this chart", "read this to me", "is this aligned"] {
            #expect(!AppState.isChangeRequest(t), "\(t)")
        }
    }

    private func intent(_ t: String, dev: Bool = false, editor: Bool = false, recent: Bool = false) -> CodingAgents.Kind? {
        AppState.codingIntent(t, onDevPage: dev, inEditor: editor, hasRecentJob: recent)
    }

    @Test func pageChangesNeedYourOwnPage() {
        #expect(intent("make it green", dev: true) == .page)
        #expect(intent("make it green") == nil)                      // someone else's site: not ours to edit
        #expect(intent("what does this do?", dev: true) == nil)
    }

    @Test func newProjects() {
        for t in ["create a todo app with react", "build me a website for my bakery", "make a new react app called shop",
                  "can you build a REST API for inventory", "start a new project", "write a python script that renames my photos",
                  "scaffold a next.js dashboard", "create a discord bot"] {
            #expect(intent(t) == .newProject, "\(t)")
        }
        for t in ["start the server", "build the app", "create a presentation about apps", "make a reminder", "create a folder for my app",
                  "what app should I build", "create a spreadsheet in excel", "make a playlist"] {
            #expect(intent(t) != .newProject, "\(t)")
        }
    }

    @Test func projectNamesFromTheRequest() {
        #expect(AppState.projectName(from: "create a todo app with react") == "todo-app")
        #expect(AppState.projectName(from: "build me a website for my bakery") == "bakery-website")
        #expect(AppState.projectName(from: "make a new react app called shop") == "shop")
        #expect(AppState.projectName(from: "build a REST API for inventory") == "rest-api")
        #expect(AppState.projectName(from: "start a new project") == "new-project")
        #expect(AppState.projectName(from: "create a discord bot") == "discord-bot")
        #expect(AppState.projectName(from: "set up a blog named My Travel Blog, using astro") == "my-travel-blog")
    }

    @Test func codingTasksAnywhereNeedCodeWords() {
        #expect(intent("fix the null pointer bug in the login function") == .task)
        #expect(intent("refactor the auth middleware") == .task)
        #expect(intent("write unit tests for the parser") == .task)
        #expect(intent("fix the padding in the code") == .task)
        #expect(intent("add a dark mode toggle") == nil)               // no code word, no editor, not your page
        #expect(intent("write an email to my landlord") == nil)
        #expect(intent("add milk to my shopping list") == nil)
    }

    @Test func inAnEditorCodingVerbsAreEnough() {
        #expect(intent("fix this error", editor: true) == .task)
        #expect(intent("add logging here", editor: true) == .task)
        #expect(intent("rename this variable to count", editor: true) == .task)
        #expect(intent("make this function async", editor: true) == .task)
        #expect(intent("make it louder", editor: true) == nil)         // no code word
        #expect(intent("turn the volume down", editor: true) == nil)
        #expect(intent("what's this error?", editor: true) == nil)     // a question: the screen assistant answers
        #expect(intent("explain this function", editor: true) == nil)
    }

    @Test func namedAgentGetsEverythingAndQuestionsAreReadOnly() {
        #expect(intent("ask Claude to add a dark mode toggle") == .task)
        #expect(intent("hey kumoro, tell codex: fix the header") == .task)
        #expect(intent("ask claude why the build fails") == .question)
        #expect(intent("ask claude how the auth flow works?") == .question)
        #expect(intent("ask claude to add a test?") == .task)          // a polite request, not a question
        #expect(intent("claude, what does this repo do") == .question)
    }

    @Test func followUpsContinueTheLastJob() {
        #expect(intent("also make it responsive", recent: true) == .followUp)
        #expect(intent("now add a footer", recent: true) == .followUp)
        #expect(intent("that didn't work", recent: true) == .followUp)
        #expect(intent("also make it responsive", recent: false) == nil)
        #expect(intent("now create a blog app", recent: true) == .newProject)   // a new thing, not a follow-up
    }

    @Test func commandsOnlyWhenTheRequestNeedsThem() {
        #expect(AppState.needsCommands("create a todo app", newProject: true))
        #expect(AppState.needsCommands("fix the bug and run the tests", newProject: false))
        #expect(AppState.needsCommands("install tailwind", newProject: false))
        #expect(!AppState.needsCommands("make the button green", newProject: false))
        #expect(!AppState.needsCommands("add a start button", newProject: false))
    }

    @Test func editorWindowTitles() {
        #expect(CodingAgents.projectNames(fromTitle: "Hero.tsx — shop — Visual Studio Code", app: "Code") == ["shop"])
        #expect(CodingAgents.projectNames(fromTitle: "shop — Cursor", app: "Cursor") == ["shop"])
        #expect(CodingAgents.projectNames(fromTitle: "Untitled-1 — Visual Studio Code", app: "Code").isEmpty)
        #expect(CodingAgents.projectNames(fromTitle: "main.rs — engine [WSL: Ubuntu]", app: "Zed") == ["engine"])
        #expect(CodingAgents.projectNames(fromTitle: "App.swift — my-shop — Xcode", app: "Xcode") == ["my-shop"])
    }

    @Test func namedAgents() {
        #expect(AppState.namedCodingAgent("ask claude to make it green") == .claudeCode)
        #expect(AppState.namedCodingAgent("Tell Claude Code: rename this") == .claudeCode)
        #expect(AppState.namedCodingAgent("codex, fix the header") == .codex)
        #expect(AppState.namedCodingAgent("have opencode change this") == .openCode)
        #expect(AppState.namedCodingAgent("make it green") == nil)
        #expect(AppState.namedCodingAgent("what is claude?") == nil)
    }

    @Test func stoppingTheAgent() {
        #expect(AppState.isCodingStop("stop claude"))
        #expect(AppState.isCodingStop("Cancel the change."))
        #expect(AppState.isCodingStop("stop the build"))
        #expect(!AppState.isCodingStop("stop"))
        #expect(!AppState.isCodingStop("stop claude from being red"))
    }

    @Test func claudeStreamEvents() {
        let tool = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/p/src/Hero.tsx"}}]}}"#
        #expect(CodingAgents.parse(tool, kind: .claudeCode) == [.progress("Editing Hero.tsx")])
        let bash = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"npm test"}}]}}"#
        #expect(CodingAgents.parse(bash, kind: .claudeCode) == [.progress("Running npm test")])
        let done = #"{"type":"result","subtype":"success","is_error":false,"result":"Made the Sign up button green in Hero.tsx."}"#
        #expect(CodingAgents.parse(done, kind: .claudeCode) == [.finished(summary: "Made the Sign up button green in Hero.tsx.")])
        let err = #"{"type":"result","is_error":true,"result":"Not logged in"}"#
        #expect(CodingAgents.parse(err, kind: .claudeCode) == [.failed("Not logged in")])
    }

    @Test func codexJSONEvents() {
        let cmd = #"{"type":"item.started","item":{"id":"1","type":"command_execution","command":"rg Sign up"}}"#
        #expect(CodingAgents.parse(cmd, kind: .codex) == [.progress("Running rg Sign up")])
        let files = #"{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"/p/src/Hero.tsx","kind":"update"}]}}"#
        #expect(CodingAgents.parse(files, kind: .codex) == [.progress("Edited Hero.tsx")])
        let msg = #"{"type":"item.completed","item":{"type":"agent_message","text":"Done."}}"#
        #expect(CodingAgents.parse(msg, kind: .codex) == [.text("Done.")])
        #expect(CodingAgents.parse(#"{"type":"turn.failed","error":{"message":"quota"}}"#, kind: .codex) == [.failed("quota")])
        let wrapped = #"{"type":"error","message":"{\"type\":\"error\",\"status\":400,\"error\":{\"message\":\"The model is not supported.\"}}"}"#
        #expect(CodingAgents.parse(wrapped, kind: .codex) == [.failed("The model is not supported.")])
        #expect(CodingAgents.parse("not json", kind: .codex).isEmpty)
        #expect(CodingAgents.parse("Edited Hero.tsx", kind: .openCode) == [.text("Edited Hero.tsx")])
    }

    @Test func headlineIsTheLastLine() {
        #expect(CodingAgents.headline("I looked at Hero.tsx.\n\n**Made the button green** in `Hero.tsx`.") == "Made the button green in Hero.tsx.")
        #expect(CodingAgents.headline("") == "Done.")
        #expect(CodingAgents.headline(String(repeating: "a", count: 300)).count == 140)
    }

    @Test func commandLines() {
        let f = URL(fileURLWithPath: "/p"), shots = URL(fileURLWithPath: "/tmp/s"), img = URL(fileURLWithPath: "/tmp/s/circled.png")
        let last = URL(fileURLWithPath: "/tmp/last.txt")
        func args(_ k: CodingAgentKind, _ m: CodingAgents.RunMode, resume: Bool = false, extra: URL? = nil, images: [URL] = []) -> [String] {
            CodingAgents.arguments(k, mode: m, resume: resume, prompt: "hi", folder: f, extraDir: extra, images: images, lastMessageFile: last)
        }
        let claude = args(.claudeCode, .edits, extra: shots)
        #expect(claude.starts(with: ["-p", "hi"]) && claude.contains("acceptEdits") && claude.contains("/tmp/s") && !claude.contains("--continue"))
        let ccmd = args(.claudeCode, .commands)
        #expect(ccmd.contains("acceptEdits") && ccmd.contains("Bash") && !ccmd.contains("bypassPermissions") && !ccmd.contains("auto"))
        #expect(!args(.claudeCode, .edits).contains("Bash"))
        #expect(args(.claudeCode, .readOnly).contains("plan"))
        #expect(args(.claudeCode, .edits, resume: true).contains("--continue"))
        let codex = args(.codex, .edits, extra: shots, images: [img])
        #expect(codex.first == "exec" && codex.last == "hi" && codex.contains("workspace-write") && codex.contains("/tmp/s/circled.png") && !codex.contains("--oss"))
        #expect(!codex.contains("sandbox_workspace_write.network_access=true"))
        let cmds = args(.codex, .commands)
        #expect(cmds.contains("workspace-write") && cmds.contains("sandbox_workspace_write.network_access=true") && !cmds.contains("danger-full-access"))
        #expect(args(.codex, .readOnly).contains("read-only"))
        let resumed = args(.codex, .edits, resume: true)
        #expect(Array(resumed.prefix(3)) == ["exec", "resume", "--last"] && resumed.contains("sandbox_mode=\"workspace-write\"") && !resumed.contains("-C"))
        #expect(args(.codexLocal, .edits).contains("--oss"))
        #expect(!args(.codexLocal, .edits, resume: true).contains("resume"))   // local models start fresh
        #expect(args(.openCode, .edits) == ["run", "hi"] && args(.openCode, .edits, resume: true) == ["run", "--continue", "hi"])
    }

    @Test func promptCarriesTheCircleAndPage() {
        var r = CodingAgents.Request(said: "make it green", pageURL: "http://localhost:3000/", pageTitle: "Home")
        r.circledImage = URL(fileURLWithPath: "/tmp/c.png")
        r.element = "Selector: main > button.cta"
        r.textInCircle = ["Sign up"]
        let p = CodingAgents.prompt(r)
        #expect(p.contains("“make it green”") && p.contains("/tmp/c.png") && p.contains("button.cta") && p.contains("“Sign up”"))
        #expect(p.contains("localhost:3000") && p.contains("Don't commit"))
    }

    @Test func promptsFitTheKindOfWork() {
        var r = CodingAgents.Request(said: "build a todo app", kind: .newProject)
        r.folderName = "todo-app"
        let np = CodingAgents.prompt(r)
        #expect(np.contains("new, empty folder") && np.contains("todo-app") && np.contains("git init") && np.contains("Never push"))
        let q = CodingAgents.prompt(CodingAgents.Request(said: "why does the build fail", kind: .question))
        #expect(q.contains("Do NOT change any files"))
        var t = CodingAgents.Request(said: "fix this error", kind: .task)
        t.editorApp = "Visual Studio Code"; t.editorWindow = "Hero.tsx — shop"; t.selection = "TypeError: x is undefined"
        let tp = CodingAgents.prompt(t)
        #expect(tp.contains("Visual Studio Code") && tp.contains("Hero.tsx — shop") && tp.contains("TypeError: x is undefined") && tp.contains("Don't commit"))
        let f = CodingAgents.prompt(CodingAgents.Request(said: "also make it responsive", kind: .followUp))
        #expect(f.contains("Continue from where you left off") && f.contains("also make it responsive"))
    }

    @Test func projectRootWalksUpToGit() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-root-\(UUID().uuidString)")
        let pkg = base.appendingPathComponent("apps/web")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(CodingAgents.projectRoot(from: pkg).standardizedFileURL.path == base.standardizedFileURL.path)
    }

    @Test func changedFilesAndOpenTarget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func git(_ args: String...) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
        git("init", "-q")
        #expect(CodingAgents.headCommit(in: dir) == nil)                         // no commits yet
        try "a".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        #expect(CodingAgents.changedFiles(in: dir, since: nil) == ["a.txt"])      // new project: everything counts
        git("add", "."); git("commit", "-q", "-m", "one")
        let start = CodingAgents.headCommit(in: dir)
        #expect(start != nil)
        #expect(CodingAgents.changedFiles(in: dir, since: start).isEmpty)
        try "b".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)       // edited
        try "c".write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)   // new
        #expect(CodingAgents.changedFiles(in: dir, since: start) == ["a.txt", "index.html"])
        git("add", "."); git("commit", "-q", "-m", "two")                                                // committed by the agent
        #expect(CodingAgents.changedFiles(in: dir, since: start) == ["a.txt", "index.html"])
        #expect(CodingAgents.openTarget(pageURL: nil, folder: dir)?.lastPathComponent == "index.html")
        #expect(CodingAgents.openTarget(pageURL: "http://localhost:3000/x", folder: dir)?.absoluteString == "http://localhost:3000/x")
        #expect(CodingAgents.openTarget(pageURL: nil, folder: dir.appendingPathComponent("nope")) == nil)
        try "d".write(to: dir.appendingPathComponent("calculator.html"), atomically: true, encoding: .utf8)
        // The page it made beats the old index.html: "open the calculator" shows the calculator.
        #expect(CodingAgents.openTarget(pageURL: nil, folder: dir, changed: ["calculator.html"], request: "create a pink calculator")?.lastPathComponent == "calculator.html")
        #expect(CodingAgents.openTarget(pageURL: nil, folder: dir, changed: ["index.html", "calculator.html"], request: "make a calculator")?.lastPathComponent == "calculator.html")
        #expect(CodingAgents.openTarget(pageURL: nil, folder: dir, changed: ["index.html", "calculator.html"], request: "update the page")?.lastPathComponent == "index.html")
        #expect(CodingAgents.openTarget(pageURL: nil, folder: dir, changed: ["todo.js"])?.lastPathComponent == "index.html")
    }

    @Test func openItPhrases() {
        for t in ["open it", "Open the app", "show it to me", "let me see it", "can you open it in the browser", "open it in Chrome",
                  "hey kumoro, show me the result", "I want to see it", "preview it", "can I see it?", "open it in my normal browser", "launch the site",
                  "show me what claude made", "yes, show me"] {
            let r = CodingAgents.openRequest(t)
            #expect(r != nil && r!.subject.isEmpty, "\(t)")
        }
        #expect(CodingAgents.openRequest("show me")?.bare == true)        // only meant right after a job
        #expect(CodingAgents.openRequest("show me it")?.bare == false)
        #expect(CodingAgents.openRequest("show me the calculator")?.subject == ["calculator"])
        #expect(CodingAgents.openRequest("open the pink calculator claude created")?.subject == ["pink", "calculator"])
        #expect(CodingAgents.openRequest("open safari")?.subject == ["safari"])             // a name: only opens a job that mentions it
        for t in ["open it and delete everything", "what does it do", "tell me about it", "show me how to bake bread at home today please"] {
            #expect(CodingAgents.openRequest(t) == nil, "\(t)")
        }
        #expect(CodingAgents.openRequest("open it in Chrome")?.browser == "com.google.Chrome")
        #expect(CodingAgents.openRequest("show me the app in safari")?.browser == "com.apple.Safari")
        #expect(CodingAgents.openRequest("open it")?.browser == nil)
    }

    @Test func aNamedThingMustBeInTheJob() {
        let hay = "hello-site create a calculator website, but I need pink calculator calculator.html"
        #expect(CodingAgents.subjectMatches(["calculator"], in: hay))
        #expect(CodingAgents.subjectMatches(["calculators"], in: hay))
        #expect(!CodingAgents.subjectMatches(["weather"], in: hay))
        #expect(!CodingAgents.subjectMatches(["safari"], in: hay))
    }

    /// The sentences from real use that used to go wrong.
    @Test func realSessionRegressions() {
        // "Can you ask Claude to create …?" was taken as a read-only question because of the "?" and the layers of politeness.
        #expect(intent("Okay, can you ask Claude to create an calculator app?") == .newProject)
        #expect(intent("Can you ask Claude to create a calculator website, but I need pink calculator") == .newProject)
        #expect(intent("can you please ask claude to add dark mode to the code?") == .task)
        #expect(intent("Can you ask Claude, can you set up the folder again?") == .task)
        #expect(intent("Heli Ki, can you ask Claude to create seeking?") == .task)       // garbled wake word, agent still named
        #expect(intent("ask claude what this function does?") == .question)
        #expect(AppState.projectName(from: "Okay, can you ask Claude to create an calculator app?") == "calculator-app")
        #expect(AppState.projectName(from: "Can you ask Claude to create a calculator website, but I need pink calculator") == "calculator-website")
    }

    @Test func addressesInTheAgentsWords() {
        #expect(CodingAgents.firstLocalURL(in: "Running at http://localhost:5173/")?.absoluteString == "http://localhost:5173/")
        #expect(CodingAgents.firstLocalURL(in: "Started the dev server at `http://127.0.0.1:3000`.")?.absoluteString == "http://127.0.0.1:3000")
        #expect(CodingAgents.firstLocalURL(in: "Open http://0.0.0.0:8000/app (it reloads).")?.absoluteString == "http://localhost:8000/app")
        #expect(CodingAgents.firstLocalURL(in: "See https://github.com/x/y for details") == nil)
        #expect(CodingAgents.firstLocalURL(in: "done") == nil)
    }

    @Test func appsThatNeedAServerAreNotOpenedFromDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "<html></html>".write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        #expect(!CodingAgents.needsServer(dir))                                               // no package.json: a plain page
        #expect(CodingAgents.openTarget(pageURL: nil, folder: dir)?.lastPathComponent == "index.html")
        try #"{"scripts":{"start":"node server.js"},"dependencies":{}}"#.write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        #expect(!CodingAgents.needsServer(dir))                                               // a tiny node script, still a plain page
        try #"{"scripts":{"dev":"vite"},"dependencies":{"react":"^19"},"devDependencies":{"vite":"^7"}}"#.write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        #expect(CodingAgents.needsServer(dir))                                                // Vite + React: blank from disk
        #expect(CodingAgents.openTarget(pageURL: nil, folder: dir, changed: ["index.html"]) == nil)   // so Claude starts it
        #expect(CodingAgents.openTarget(pageURL: "http://localhost:5173/", folder: dir)?.absoluteString == "http://localhost:5173/")
    }

    @Test func misheardAgentNames() {
        #expect(AppState.namedCodingAgent("No, ask Lord to make it, hello world") == .claudeCode)
        #expect(AppState.namedCodingAgent("ask cloud to add a footer") == .claudeCode)
        #expect(AppState.namedCodingAgent("tell clawed to fix the bug") == .claudeCode)
        #expect(AppState.namedCodingAgent("ask the lord of the rings") == nil)
        #expect(AppState.namedCodingAgent("upload it to the cloud") == nil)
        #expect(intent("No, ask Lord to make it, hello world") == .task)
    }

    @Test func severalAgentsCanBeTurnedOn() {
        var s = AppSettings()
        #expect(s.enabledCodingAgents.isEmpty)
        s.codingAgent = .codex                                         // the old single choice still counts
        #expect(s.enabledCodingAgents == [.codex])
        s.codingAgents = [.codex, .claudeCode]; s.codingAgent = nil
        #expect(s.enabledCodingAgents == [.claudeCode, .codex])        // fixed order, however they were ticked
    }

    @Test func kumoroNeverWritesCodeFiles() {
        for n in ["index.html", "App.tsx", "style.css", "script.py", "main.swift", "query.sql", "Page.VUE"] { #expect(AssistantActions.isCodeFile(n), "\(n)") }
        for n in ["notes.txt", "README.md", "data.csv", "todo.json", "plan.yaml", "Untitled"] { #expect(!AssistantActions.isCodeFile(n), "\(n)") }
        #expect(AppState.talkSystem.contains("\"do\":\"code\""))                      // the assistant is told to hand code over
        #expect(AppState.talkSystem.contains("NEVER write, edit, run or debug code") || AppState.talkSystem.contains("NEVER code"))
        #expect(Constitution.core.contains("Never write or change software yourself"))
    }

    @Test func codeInTheChatIsCutOff() {
        let short = "Use flexbox:\n```css\n.a { display: flex; }\n```\nThat centres it."
        #expect(!AppState.isWritingCode(short))                                                  // a small snippet answers a question
        #expect(!AppState.isWritingCode("No code here at all."))
        let openBlock = "Here you go:\n```html\n" + (0..<14).map { "<div>\($0)</div>" }.joined(separator: "\n")
        #expect(AppState.isWritingCode(openBlock))                                               // still streaming, already a screenful
        let closed = "```js\n" + (0..<30).map { "let a\($0) = \($0);" }.joined(separator: "\n") + "\n```"
        #expect(AppState.isWritingCode(closed))
        let closedShort = "```js\n" + (0..<8).map { "let a\($0) = \($0);" }.joined(separator: "\n") + "\n```"
        #expect(!AppState.isWritingCode(closedShort))
    }

    @Test func pagesToReloadAfterAChange() {
        let folder = URL(fileURLWithPath: "/p/shop")
        let projects = ["localhost:5173": "/p/shop", "localhost:3000": "/p/other", "last": "/p/shop", "/p/shop/x": "/p/shop"]
        let page = URL(fileURLWithPath: "/p/shop/index.html")
        let prefixes = CodingAgents.pagePrefixes(pageURL: "http://localhost:5173/about", folder: folder, projects: projects, openTarget: page)
        #expect(prefixes.contains("http://localhost:5173/about") && prefixes.contains("http://localhost:5173") && prefixes.contains("https://localhost:5173"))
        #expect(prefixes.contains("file:///p/shop/index.html"))
        #expect(!prefixes.contains { $0.contains("3000") })                       // another project's page stays put
        #expect(!prefixes.contains { $0.contains("last") || $0.contains("/p/shop/x") })
        #expect(CodingAgents.pagePrefixes(pageURL: nil, folder: folder, projects: [:], openTarget: nil).isEmpty)
    }

    @Test func noServerMeansNoAddress() {
        // A port nothing listens on: no address, so "show me" asks the agent to start it instead of opening a dead page.
        let folder = URL(fileURLWithPath: "/p/shop")
        #expect(CodingAgents.runningServerURL(folder: folder, projects: ["localhost:59999": "/p/shop"]) == nil)
        #expect(CodingAgents.runningServerURL(folder: folder, projects: ["localhost:59999": "/p/elsewhere"]) == nil)
    }

    @Test func circledChangesOnAWebPage() {
        func web(_ t: String, circled: Bool = true, own: Bool = false) -> CodingAgents.Kind? {
            AppState.codingIntent(t, onDevPage: own, inEditor: false, hasRecentJob: false, onWebPage: true, circled: circled)
        }
        #expect(web("can you add a cat here") == .page)                 // a circle and "here": a change to that spot
        #expect(web("add a button next to this") == .page)
        #expect(web("put a cat below the heading") == .page)
        #expect(web("add a cat to this website", circled: false) == .page)
        #expect(web("add this to my cart") == nil)                      // not a change to a page: the screen assistant clicks it
        #expect(web("what is this?") == nil)
        #expect(web("add a cat here", circled: false) == nil)           // no circle, no site words: not enough
        #expect(web("make this green", own: true) == .page)
    }
}
