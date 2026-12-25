import AppKit

/// Exact requests only. A longer request or a different target app needs the normal planner.
enum KumoroShortcuts {
    struct Binding {
        let keys: String
        let phrases: [String]
        init(_ keys: String, _ phrases: String) {
            self.keys = keys
            self.phrases = phrases.components(separatedBy: "|")
        }
    }

    static let common: [Binding] = [
        .init("cmd+shift+3", "take a screenshot|take screenshot"),
        .init("cmd+s", "save|save document|save file|save this file"),
        .init("cmd+x", "cut selection|cut selected text"),
        .init("cmd+v", "paste|paste clipboard|paste here"),
        .init("cmd+c", "copy|copy that|copy this|copy text|copy selected text|copy selection|copy image|copy selected image|copy this image"),
        .init("cmd+a", "select all|select everything"),
        .init("cmd+a, cmd+c", "select all and copy|copy all text|copy everything|select everything and copy"),
        .init("cmd+z", "undo|undo that|undo last action"),
        .init("cmd+shift+z", "redo|redo that"),
        .init("cmd+space", "open spotlight|spotlight|show spotlight|spotlight search"),
        .init("cmd+f", "find|open find|show find|find in page|find on page"),
        .init("cmd+g", "find next|next match"), .init("cmd+shift+g", "find previous|previous match"),
        .init("cmd+comma", "open app settings|open preferences|app preferences|open this app’s settings|show preferences"),
        .init("cmd+m", "minimize|minimize window|minimize this window|minimise window"),
        .init("cmd+h", "hide this app|hide app"), .init("cmd+opt+h", "hide other apps"),
        .init("cmd+ctrl+f", "toggle full screen|toggle fullscreen"),
        .init("cmd+grave", "next window|cycle windows|switch windows"),
        .init("cmd+shift+grave", "previous window"),
        .init("cmd+w", "close window|close this window"),
        .init("cmd+q", "quit this app|quit app")
    ]
    static let tabs: [Binding] = [
        .init("cmd+t", "new tab|open new tab|create new tab"),
        .init("ctrl+tab", "next tab|switch to next tab|go to next tab|move to next tab|tab to right|switch one tab right"),
        .init("ctrl+shift+tab", "previous tab|switch to previous tab|go to previous tab|move to previous tab|tab to left|switch one tab left"),
        .init("cmd+w", "close tab|close this tab|close current tab")
    ]
    static let zoom: [Binding] = [
        .init("cmd+equal", "zoom in"), .init("cmd+minus", "zoom out"),
        .init("cmd+0", "reset zoom|actual size")
    ]
    static let browser = tabs + zoom + [
        .init("cmd+l", "address bar|focus address bar|select address bar|select url|focus url bar|go to address bar|select location bar|highlight url"),
        .init("cmd+l, cmd+c", "copy url|copy current url|copy page url|copy page link|copy address bar|copy link to this page|copy this page link|copy current link|copy link of this page|copy this url|copy web address"),
        .init("cmd+n", "new window|open new window"),
        .init("cmd+shift+t", "reopen closed tab|reopen last closed tab|restore closed tab|reopen tab|bring back last tab|undo close tab|restore last closed tab"),
        .init("cmd+r", "reload|reload page|refresh|refresh page|refresh this page"),
        .init("cmd+[", "go back|back one page"), .init("cmd+]", "go forward|forward one page"),
        .init("cmd+d", "bookmark page|bookmark this page")
    ]
    static let finder = tabs + [
        .init("cmd+opt+v", "move file here|move copied file here|move copied item here"),
        .init("cmd+n", "new window|new finder window|open new window"),
        .init("cmd+shift+n", "new folder|create folder|create new folder"),
        .init("cmd+shift+g", "go to folder|open go to folder"),
        .init("cmd+up", "parent folder|go up|go up one folder|go to parent folder|enclosing folder|go to enclosing folder"),
        .init("cmd+shift+a", "open applications|applications folder"),
        .init("cmd+shift+u", "open utilities|utilities folder"),
        .init("cmd+opt+l", "go to downloads|open downloads|downloads folder|open downloads folder"),
        .init("cmd+shift+d", "open desktop|desktop folder"),
        .init("cmd+shift+o", "open documents|documents folder"),
        .init("cmd+shift+h", "open home folder|go home|home folder"),
        .init("cmd+shift+r", "open airdrop|airdrop"),
        .init("cmd+shift+period", "toggle hidden files"),
        .init("cmd+opt+s", "toggle sidebar"),
        .init("cmd+i", "get info|show file info"),
        .init("cmd+j", "view options|show view options"),
        .init("cmd+opt+p", "toggle path bar"),
        .init("cmd+slash", "toggle status bar"),
        .init("cmd+1", "icon view|switch to icon view|as icons"),
        .init("cmd+2", "list view|switch to list view|as list"),
        .init("cmd+3", "column view|switch to column view|as columns"),
        .init("cmd+4", "gallery view|switch to gallery view")
    ]
    static let editor = zoom + [
        .init("cmd+shift+p", "command palette|open command palette|show command palette"),
        .init("cmd+p", "quick open|go to file|open quick open"),
        .init("cmd+shift+f", "search in files|find in files|search project"),
        .init("cmd+shift+e", "show explorer|file explorer|open explorer"),
        .init("cmd+b", "toggle sidebar"), .init("cmd+backslash", "split editor"),
        .init("ctrl+grave", "toggle terminal|toggle integrated terminal"),
        .init("ctrl+shift+grave", "new terminal|create terminal"),
        .init("ctrl+g", "go to line"), .init("cmd+shift+o", "go to symbol"),
        .init("opt+z", "toggle word wrap|toggle wrapping"),
        .init("cmd+shift+o", "go to symbol in file"),
        .init("cmd+slash", "toggle comment|toggle line comment|comment line"),
        .init("cmd+d", "select next occurrence"), .init("cmd+shift+k", "delete line")
    ]

    static let writing: [Binding] = [
        .init("cmd+b", "bold|toggle bold|make this bold|bold selection"),
        .init("cmd+i", "italic|italics|toggle italic|italicize selection"),
        .init("cmd+u", "underline|toggle underline|underline selection"),
        .init("cmd+left", "start of line|go to beginning of line"),
        .init("cmd+right", "end of line|go to end of line"),
        .init("opt+left", "previous word|move back one word"),
        .init("opt+right", "next word|move forward one word"),
        .init("opt+shift+left", "select previous word"),
        .init("opt+shift+right", "select next word"),
        .init("cmd+shift+left", "select to start of line"),
        .init("cmd+shift+right", "select to end of line")
    ]

    static func bindings(_ id: String) -> [Binding] {
        switch id.lowercased() {
        case "com.apple.finder": return finder
        case "com.apple.safari", "com.apple.safaritechnologypreview":
            return browser + [.init("cmd+shift+n", "new private window|open private window"),
                              .init("cmd+shift+backslash", "show tab overview|tab overview"),
                              .init("cmd+shift+r", "toggle reader|toggle reader view")]
        case "com.google.chrome", "com.google.chrome.beta", "com.microsoft.edgemac", "com.brave.browser", "org.chromium.chromium":
            return browser + [.init("cmd+shift+n", "new incognito window|open incognito window|new private window"),
                              .init("cmd+y", "show history|open history"),
                              .init("cmd+shift+j", "show downloads|open downloads"),
                              .init("cmd+shift+b", "toggle bookmarks bar"),
                              .init("cmd+opt+i", "open developer tools|toggle developer tools|open devtools")]
        case "org.mozilla.firefox": return browser + [.init("cmd+shift+p", "new private window|open private window")]
        case "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf":
            return editor
        case "com.apple.dt.xcode":
            return [.init("cmd+shift+o", "open quickly|quick open"), .init("cmd+shift+f", "find in workspace|find in project"),
                    .init("cmd+1", "show project navigator"), .init("cmd+slash", "toggle comment")]
        case "com.apple.mail": return [.init("cmd+n", "new message|compose email|new email"),
                                      .init("cmd+r", "reply|reply to email"), .init("cmd+shift+f", "forward email")]
        case "com.apple.notes": return writing + [.init("cmd+n", "new note|create note|create new note"), .init("cmd+opt+f", "search notes")]
        case "com.apple.textedit", "com.apple.iwork.pages": return writing + [.init("cmd+n", "new document|create document")]
        case "com.apple.preview": return [.init("cmd+equal", "zoom in"), .init("cmd+minus", "zoom out"),
                                          .init("cmd+1", "actual size"), .init("cmd+opt+2", "show thumbnails")]
        case "com.apple.terminal", "com.googlecode.iterm2": return [.init("cmd+t", "new tab|open new tab"), .init("cmd+n", "new window|open new window")]
        case "com.tinyspeck.slackmacgap": return [.init("cmd+k", "quick switcher|open quick switcher"), .init("cmd+g", "search slack")]
        default: return []
        }
    }

    static func normalized(_ raw: String) -> String {
        var s = raw.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        for p in ["hey kumoro ", "kumoro ", "hey kumoro ", "kumoro ", "please ", "can you ", "could you ", "please "] where s.hasPrefix(p) {
            s.removeFirst(p.count)
        }
        if s.hasSuffix(" please") { s.removeLast(7) }
        return s
    }

    static func request(_ raw: String, app: String) -> String {
        var s = normalized(raw)
        s = s.replacingOccurrences(of: #"^(?:(?:hey kumoro|kumoro|hey kumoro|kumoro|please|can you|could you|would you|go ahead and)[, ]+)+"#, with: "", options: .regularExpression)
        let aliases = ["Google Chrome": "chrome", "Visual Studio Code": "vs code", "Microsoft Edge": "edge"]
        for name in [app.lowercased(), aliases[app] ?? ""] where !name.isEmpty {
            if s.hasSuffix(" in " + name) { s.removeLast(name.count + 4) }
            if s.hasPrefix("in " + name + ", ") { s.removeFirst(name.count + 5) }
        }
        return s.replacingOccurrences(of: #"\b(a|the) "#, with: "", options: .regularExpression)
    }

    /// Asking about a command and requesting that command are separate paths.
    static func question(_ raw: String) -> String? {
        let text = normalized(raw).replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: "?"))
        let pattern = #"^(?:(?:what's|what is|show me|tell me) (?:the )?)?(?:keyboard )?shortcut (?:to|for) "#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[range.upperBound...])
    }

    static func display(_ keys: String) -> String {
        let names = ["cmd":"⌘", "ctrl":"⌃", "opt":"⌥", "shift":"⇧", "comma":",", "slash":"/",
                     "backslash":"\\", "equal":"=", "minus":"-", "grave":"`", "tab":"Tab", "period":"."]
        return (KumoroKeys.parse(keys) ?? []).map { key in
            key.components(separatedBy: "+").map { names[$0] ?? $0.uppercased() }.joined()
        }.joined(separator: " then ")
    }

    static func match(_ raw: String, app: String, id: String) -> String? {
        guard raw.count <= 110 else { return nil }
        let s = request(raw, app: app)
        let local = bindings(id)
        if let prefix = ["press ", "hit ", "use shortcut "].first(where: s.hasPrefix) {
            let spoken = String(s.dropFirst(prefix.count)).replacingOccurrences(of: " plus ", with: " ")
            let keys = spoken.replacingOccurrences(of: #" *\+ *"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: " ", with: "+")
            if let chords = KumoroKeys.parse(keys), chords.count == 1, let chord = chords.first,
               (local + common).contains(where: { $0.keys == chord }) { return chord }
        }
        if let hit = local.first(where: { $0.phrases.contains(s) }) { return hit.keys }
        let universal = common.first { $0.phrases.contains(s) }
        // An app-specific command can occupy a familiar system binding (e.g. Finder's ⇧⌘G).
        if let universal, !local.contains(where: { $0.keys == universal.keys }) { return universal.keys }
        if local.contains(where: { $0.keys == "cmd+l" }) {
            for (index, word) in ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth"].enumerated() {
                let n = index+1
                let number = ["one","two","three","four","five","six","seven","eight"][index]
                let choices = ["tab \(n)", "tab \(number)", "tab number \(n)", "tab number \(number)", "\(word) tab"]
                if ["", "go to ", "switch to ", "select ", "jump to "].contains(where: { prefix in choices.contains { prefix + $0 == s } }) {
                    return "cmd+\(index+1)"
                }
            }
        }
        return nil
    }

    enum ApplicationResolution: Equatable {
        case unique(URL, switchOnly: Bool)
        case ambiguous([URL])
        case missingRunningApp
        case unmatched
    }

    static func canonicalAppKey(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Exact application identities, resolved locally through Launch Services, standard app folders, and Spotlight.
    @MainActor static func resolveApplication(_ text: String) -> ApplicationResolution {
        let s = normalized(text)
        guard let prefix = ["open ", "launch ", "switch to ", "bring up "].first(where: s.hasPrefix) else { return .unmatched }
        var requested = String(s.dropFirst(prefix.count))
        for suffix in [" via spotlight", " with spotlight", " using spotlight", " in spotlight", " from spotlight"] where requested.hasSuffix(suffix) {
            requested.removeLast(suffix.count)
        }
        let aliases = ["chrome": "google chrome", "vs code": "visual studio code", "vscode": "visual studio code",
                       "edge": "microsoft edge", "settings": "system settings",
                       "notepad": "textedit", "file explorer": "finder", "explorer": "finder",
                       "excel": "microsoft excel", "powerpoint": "microsoft powerpoint",
                       "numbers": "numbers", "keynote": "keynote", "pages": "pages"]
        let name: String
        if requested == "word" {
            let wordID = "com.microsoft.Word"
            name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: wordID) != nil ? "microsoft word" : "pages"
        } else {
            name = aliases[requested] ?? requested
        }
        guard name.count <= 50, !name.isEmpty, name != "spotlight", !name.contains("/"), !name.contains(" and "), !name.contains(" then ") else { return .unmatched }
        let switchOnly = prefix == "switch to "
        let workspace = NSWorkspace.shared
        let running = workspace.runningApplications.filter {
            $0.activationPolicy == .regular && $0.localizedName?.lowercased() == name && $0.processIdentifier != getpid()
        }
        // Key by canonical path without trailing slash so `Safari.app` and `Safari.app/` (e.g. Cryptex URLs) deduplicate.
        var candidates: [String: URL] = [:]
        func add(_ url: URL) {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            let key = canonicalAppKey(resolved)
            if candidates[key] == nil { candidates[key] = URL(fileURLWithPath: key) }
        }
        for app in running { if let url = app.bundleURL { add(url) } }
        if !switchOnly {
            let identities = ["google chrome": "com.google.Chrome", "safari": "com.apple.Safari", "calculator": "com.apple.calculator",
                              "finder": "com.apple.finder", "textedit": "com.apple.TextEdit", "preview": "com.apple.Preview",
                              "notes": "com.apple.Notes", "system settings": "com.apple.systempreferences",
                              "visual studio code": "com.microsoft.VSCode", "microsoft edge": "com.microsoft.edgemac",
                              "microsoft excel": "com.microsoft.Excel", "microsoft powerpoint": "com.microsoft.Powerpoint",
                              "microsoft word": "com.microsoft.Word", "pages": "com.apple.Pages",
                              "numbers": "com.apple.Numbers", "keynote": "com.apple.Keynote"]
            if let id = identities[name], let url = workspace.urlForApplication(withBundleIdentifier: id) {
                add(url)
            }
            let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
            for dir in dirs {
                for entry in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where entry.lowercased() == name + ".app" {
                    add(URL(fileURLWithPath: dir).appendingPathComponent(entry))
                }
            }
            // Fall back to Spotlight's app index (Homebrew casks, Setapp, Chrome/Edge PWAs, nested apps).
            if candidates.isEmpty {
                let squashed = name.replacingOccurrences(of: " ", with: "")
                let spotlight = SystemControls.spotlightApps(matching: name, timeout: 0.5)
                let exact = spotlight.filter {
                    let base = $0.deletingPathExtension().lastPathComponent.lowercased()
                    return base == name || base.replacingOccurrences(of: " ", with: "") == squashed
                }
                if !exact.isEmpty {
                    exact.forEach(add)
                } else {
                    let prefixHits = spotlight.filter { $0.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(name) }
                    prefixHits.forEach(add)
                }
            }
        }
        if candidates.count > 1 { return .ambiguous(candidates.keys.sorted().compactMap { candidates[$0] }) }
        if let url = candidates.values.first { return .unique(url, switchOnly: switchOnly) }
        return switchOnly && ["safari", "preview", "finder", "google chrome", "textedit", "notes", "calculator"].contains(name)
            ? .missingRunningApp : .unmatched
    }

    @MainActor static func application(for text: String) -> URL? {
        if case .unique(let url, _) = resolveApplication(text) { return url }
        return nil
    }

    static func hint(app: String, id: String) -> String {
        let specific = bindings(id)
        let examples = specific + common.filter { b in !specific.contains { $0.keys == b.keys } && ["cmd+c", "cmd+f", "cmd+a", "cmd+s", "cmd+space"].contains(b.keys) }
        return "Mac shortcuts for \(app) (defaults, respect visible remaps): " +
            examples.map { "\($0.phrases[0])=\($0.keys)" }.joined(separator: "; ")
    }
}

/// Interactive Spotlight lookup ("search spotlight for <query>", "find <query> in spotlight", "spotlight <query>").
/// Opens Spotlight and types the query without pressing Return automatically so the user stays in control.
struct KumoroSpotlightQuery: Equatable {
    let query: String

    static func parse(_ raw: String) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"(?i)^(?:hey kumoro,?\s+|kumoro,?\s+|please\s+|can you\s+)?open spotlight and (?:search|look)(?: for)? (.+?)[.!]?$"#,
            #"(?i)^(?:hey kumoro,?\s+|kumoro,?\s+|please\s+|can you\s+)?(?:search|look up|find) (.+?) in spotlight[.!]?$"#,
            #"(?i)^(?:hey kumoro,?\s+|kumoro,?\s+|please\s+|can you\s+)?search spotlight for (.+?)[.!]?$"#,
            #"(?i)^(?:hey kumoro,?\s+|kumoro,?\s+|please\s+|can you\s+)?spotlight (?!search$)(.+?)[.!]?$"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) else { continue }
            let q = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty, q.count <= 120, !q.contains(where: \.isNewline),
                  !KumoroGate.looksLikeSecret(q) else { return nil }
            return Self(query: q)
        }
        return nil
    }
}

/// A fast action is bound to the same process and window even across an approval pause.
struct KumoroKeyboardTarget: Equatable {
    let pid: pid_t
    let app: String
    let bundle: String
    let window: CGWindowID
    let scope: KumoroScope

    /// Chromium can put invisible or tiny helper surfaces ahead of its actual window.
    /// Keep z-order for real windows, including dialogs. Never reach past one
    /// just because it doesn't match the user's shared window.
    static func frontWindow(_ windows: [[String: Any]], pid: pid_t, focused: CGRect? = nil) -> [String: Any]? {
        try? KumoroWindowPick.choose(windows, pid: pid, focused: focused).get()
    }

    @MainActor static func current(_ scope: KumoroScope) -> Self? { try? resolve(scope).get() }

    /// The focused window of the front app, matched to Accessibility, or the reason there is none.
    @MainActor static func resolve(_ scope: KumoroScope) -> Result<Self, KumoroFocusProblem> {
        guard let front = NSWorkspace.shared.frontmostApplication, front.isActive,
              front.processIdentifier != getpid(), let name = front.localizedName, let bundle = front.bundleIdentifier
        else { return .failure(.noFrontApp) }
        guard !ScreenPrivacy.blocked(front), !ScreenPrivacy.paused else { return .failure(.privateApp) }
        let win: [String: Any]
        switch KumoroWindowPick.current(pid: front.processIdentifier, app: name) {
        case .failure(let problem): return .failure(problem)
        case .success(let picked): win = picked.window
        }
        guard let number = win[kCGWindowNumber as String] as? CGWindowID else { return .failure(.noWindow(name)) }
        switch scope {
        case .window(let expected, let app, _):
            guard number == expected, app == name else { return .failure(.otherWindow(name)) }
        case .display:
            // "This computer" follows the active window across connected displays (privacy rules still apply above).
            guard let rect = KumoroWindowPick.rect(win),
                  KumoroViewport.onAnyDisplay(rect, screens: NSScreen.screens) else {
                return .failure(.outsideScope(name))
            }
        }
        return .success(Self(pid: front.processIdentifier, app: name, bundle: bundle, window: number, scope: scope))
    }
}

/// One parser for the gate and executor. Check the entire batch before sending the first key.
enum KumoroKeys {
    static let modifiers = ["cmd", "ctrl", "opt", "shift", "fn"]
    static let aliases = ["command":"cmd", "super":"cmd", "meta":"cmd", "win":"cmd", "control":"ctrl",
                          "option":"opt", "alt":"opt", "kp_enter":"enter", "back_space":"delete",
                          "backspace":"delete", "del":"forwarddelete", "esc":"escape"]
    static func parse(_ text: String) -> [String]? {
        guard !text.isEmpty, text.count <= 160 else { return nil }
        var s = text.lowercased()
        for (symbol, name) in [("⌘","cmd+"),("⌥","opt+"),("⌃","ctrl+"),("⇧","shift+"),("↩","return"),("⌫","delete")] {
            s = s.replacingOccurrences(of: symbol, with: name)
        }
        s = s.replacingOccurrences(of: "+,", with: "+comma").replacingOccurrences(of: "++", with: "+equal")
        var output: [String] = []
        for item in s.components(separatedBy: ",") {
            let repeatParts = item.components(separatedBy: "*").map { $0.trimmingCharacters(in: .whitespaces) }
            guard repeatParts.count <= 2, let n = Int(repeatParts.count == 2 ? repeatParts[1] : "1"),
                  n > 0, n <= 50 - output.count else { return nil }
            var parts = repeatParts[0].components(separatedBy: "+").map {
                let part = $0.trimmingCharacters(in: .whitespaces)
                return aliases[part] ?? part
            }
            guard let key = parts.popLast(), !key.isEmpty, parts.allSatisfy(modifiers.contains) else { return nil }
            let chord = (modifiers.filter(parts.contains) + [key]).joined(separator: "+")
            output.append(contentsOf: repeatElement(chord, count: n))
        }
        return output
    }
}
