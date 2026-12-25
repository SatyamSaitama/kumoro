import AppKit
import Foundation

/// Sections of the dedicated native Kumoro Preferences window.
enum KumoroPrefsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case voice = "Voice"
    case intelligence = "Intelligence"
    case control = "Computer control"
    case appearance = "Appearance"
    case privacy = "Privacy"
    case automations = "Automations"
    case integrations = "Integrations"
    case usage = "Usage"
    case advanced = "Advanced"
    case about = "About"

    var id: String { rawValue }
    /// Voice still hears itself through speakers and misses words, so it says so.
    var title: String { self == .voice ? "Voice (Beta)" : rawValue }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .voice: "mic"
        case .intelligence: "sparkles"
        case .control: "cursorarrow.click.2"
        case .appearance: "paintbrush"
        case .privacy: "hand.raised"
        case .automations: "repeat"
        case .integrations: "puzzlepiece.extension"
        case .usage: "chart.bar"
        case .advanced: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }
}

/// Simple three-tier preset mapped to the active cloud engine. Never switches a local model to cloud.
enum KumoroModelPreset: String, CaseIterable, Identifiable {
    case fast = "Fast"
    case balanced = "Balanced"
    case deep = "Deep"

    var id: String { rawValue }
    var title: String { rawValue }

    var summary: String {
        switch self {
        case .fast: "Quickest replies for everyday actions"
        case .balanced: "Strong accuracy at moderate speed"
        case .deep: "Most capable reasoning for complex tasks"
        }
    }

    var claudeSpeed: KumoroSpeed {
        switch self {
        case .fast: .fastest
        case .balanced: .standard
        case .deep: .deep
        }
    }

    var codexEffort: KumoroCodexEffort {
        switch self {
        case .fast: .low
        case .balanced: .medium
        case .deep: .high
        }
    }

    static func current(engine: KumoroEngine, speed: KumoroSpeed, codexEffort: KumoroCodexEffort, apiModel: String = "") -> KumoroModelPreset? {
        switch engine {
        case .claude:
            switch speed {
            case .fastest: .fast
            case .standard: .balanced
            case .deep: .deep
            }
        case .codex:
            switch codexEffort {
            case .low: .fast
            case .medium: .balanced
            case .high: .deep
            }
        case .api:
            allCases.first { $0.claudeAPIModel == apiModel }
        case .local, .apple:
            nil
        }
    }

    /// Applies the preset only within the active cloud engine; returns false for local/on-device engines.
    @discardableResult
    @MainActor static func apply(_ preset: KumoroModelPreset, to session: KumoroSession) -> Bool {
        switch session.engine {
        case .claude:
            session.speed = preset.claudeSpeed
            return true
        case .codex:
            session.codexEffort = preset.codexEffort
            return true
        case .api:
            guard session.apiChoice.provider == .anthropic else { return false }
            session.apiChoice.claudeModel = preset.claudeAPIModel
            return true
        case .local, .apple:
            return false
        }
    }
}

/// Unified context scope shown in the Launcher's compact context picker.
enum KumoroContextMode: Equatable {
    case thisMac
    case window(CGWindowID, app: String, title: String)
    case project(URL)

    var title: String {
        switch self {
        case .thisMac: "This Mac"
        case .window(_, let app, let title): title.isEmpty ? app : app
        case .project(let url): url.lastPathComponent
        }
    }

    var subtitle: String {
        switch self {
        case .thisMac: "Active windows across displays"
        case .window(_, let app, let title): title.isEmpty ? "\(app) · Window only" : "\(app) — \(title)"
        case .project(let url): url.path
        }
    }

    var symbol: String {
        switch self {
        case .thisMac: "laptopcomputer"
        case .window: "macwindow"
        case .project: "folder"
        }
    }
}

/// Searchable index entry inside Kumoro Preferences.
struct KumoroPrefsEntry: Identifiable, Equatable {
    let id: String
    let section: KumoroPrefsSection
    let title: String
    let detail: String
    let keywords: [String]
}

enum KumoroPrefsIndex {
    static let all: [KumoroPrefsEntry] = [
        KumoroPrefsEntry(id: "general.login", section: .general, title: "Open at login", detail: "Start Kumoro automatically when you sign in to macOS", keywords: ["startup", "launch", "boot"]),
        KumoroPrefsEntry(id: "general.dock", section: .general, title: "Show in Dock", detail: "Keep the Kumoro icon visible in the Dock", keywords: ["dock", "menu bar", "icon"]),
        KumoroPrefsEntry(id: "general.sounds", section: .general, title: "Play interface sounds", detail: "Audio feedback for listening, launcher and Circle to Search", keywords: ["sound", "chime", "mute", "feedback"]),
        KumoroPrefsEntry(id: "general.shortcut", section: .general, title: "Global shortcut", detail: "⌥Space starts listening, or opens the search bar in Spotlight mode", keywords: ["hotkey", "shortcut", "key", "space", "summon"]),
        KumoroPrefsEntry(id: "voice.transcription", section: .voice, title: "Transcription model", detail: "Choose Parakeet on-device transcription or Apple Speech", keywords: ["parakeet", "speech", "whisper", "dictation", "download", "verify", "install", "2.5"]),
        KumoroPrefsEntry(id: "voice.wake", section: .voice, title: "Wake word (“Hey Kumo”)", detail: "Listen on this Mac for “Hey Kumo” between sessions", keywords: ["wake", "hands-free", "standby", "hey sky"]),
        KumoroPrefsEntry(id: "voice.mic", section: .voice, title: "Microphone", detail: "Choose and test the microphone, and what happens if it disconnects", keywords: ["mic", "microphone", "audio", "input", "disconnect"]),
        KumoroPrefsEntry(id: "voice.echo", section: .voice, title: "Echo cancellation", detail: "Ignore Kumoro’s own voice and Mac audio in the microphone", keywords: ["echo", "feedback", "speaker", "audio"]),
        KumoroPrefsEntry(id: "voice.replies", section: .voice, title: "Speak replies & concise narration", detail: "Control spoken responses and reply verbosity", keywords: ["tts", "speak", "voice", "concise", "assistant voice"]),
        KumoroPrefsEntry(id: "intelligence.provider", section: .intelligence, title: "Intelligence provider", detail: "Choose your own API key, Codex, Claude, a local OpenAI-compatible server, or Apple on-device", keywords: ["api key", "anthropic", "openai", "provider", "codex", "claude", "local", "ollama", "lm studio", "qwen", "apple", "siri", "model"]),
        KumoroPrefsEntry(id: "intelligence.effort", section: .intelligence, title: "Codex reasoning effort", detail: "Balance latency and depth when running through Codex", keywords: ["codex", "reasoning", "effort", "low", "medium", "high"]),
        KumoroPrefsEntry(id: "control.macPermissions", section: .control, title: "Mac permissions", detail: "Accessibility, screen recording, microphone and speech", keywords: ["accessibility", "screen recording", "allow", "access"]),
        KumoroPrefsEntry(id: "control.permission", section: .control, title: "Approval level", detail: "Pause before risky steps, ask every time, or watch only", keywords: ["approval", "permission", "ask", "risk", "safe", "watch"]),
        KumoroPrefsEntry(id: "control.mouse", section: .control, title: "Mouse speed", detail: "Adjust how quickly the pointer glides before clicking or scrolling", keywords: ["mouse", "pointer", "cursor", "glide", "speed"]),
        KumoroPrefsEntry(id: "control.review", section: .control, title: "Check risky steps itself", detail: "A quick safety check instead of stopping to ask before send or delete", keywords: ["safety", "review", "check", "approval", "pause", "risky", "auto"]),
        KumoroPrefsEntry(id: "control.takeover", section: .control, title: "When you use the mouse or keyboard", detail: "Pause a task while you work, then carry on when you stop", keywords: ["takeover", "pause", "resume", "interrupt", "mouse", "keyboard", "carry on"]),
        KumoroPrefsEntry(id: "control.shortcuts", section: .control, title: "Prefer shortcuts & local commands", detail: "Use keyboard shortcuts and local queries before asking a model", keywords: ["shortcut", "fast", "local", "keyboard", "spotlight"]),
        KumoroPrefsEntry(id: "control.overlays", section: .control, title: "Numbered targets", detail: "Number clickable targets and show a zoom grid", keywords: ["numbers", "zoom", "grid", "targets"]),
        KumoroPrefsEntry(id: "voice.dictation", section: .voice, title: "Dictation", detail: "Hold a key to dictate in any app, tidied as you speak", keywords: ["dictation", "dictate", "hold", "fn", "wispr", "flow", "format", "filler", "punctuation", "typing"]),
        KumoroPrefsEntry(id: "appearance.lessonAudio", section: .appearance, title: "Speak lessons aloud", detail: "Read out lessons only, with other replies silent", keywords: ["lesson", "teach", "audio", "speak", "narration", "tutorial"]),
        KumoroPrefsEntry(id: "appearance.voiceGlow", section: .appearance, title: "Voice glow at the bottom of the screen", detail: "Light the lower edge of the display while listening", keywords: ["microphone", "bottom", "glow"]),
        KumoroPrefsEntry(id: "appearance.pointer", section: .appearance, title: "Highlight Kumoro’s pointer", detail: "Highlight mouse movements and clicks", keywords: ["cursor", "halo", "click", "motion", "ring"]),
        KumoroPrefsEntry(id: "appearance.ink", section: .appearance, title: "Drawing pen & lesson paper", detail: "Customize Sketchbook, Studio or Signature ink styles and paper", keywords: ["pen", "ink", "paper", "sketch", "draw", "lesson"]),
        KumoroPrefsEntry(id: "appearance.overlay", section: .appearance, title: "Overlay colors", detail: "Customize live caption background and text colors", keywords: ["color", "background", "text", "overlay", "caption"]),
        KumoroPrefsEntry(id: "privacy.screenshots", section: .privacy, title: "Include screenshots", detail: "Send redacted screenshots to cloud models when enabled", keywords: ["screen", "screenshot", "picture", "share", "private"]),
        KumoroPrefsEntry(id: "privacy.sharing", section: .privacy, title: "Show Kumoro in screen sharing", detail: "Let people on a call see its cursor and drawings", keywords: ["demo", "teams", "zoom", "meet", "whatsapp", "share", "record", "recording", "call", "screenshot"]),
        KumoroPrefsEntry(id: "privacy.muscle", section: .privacy, title: "Task memory (muscle memory)", detail: "Replay verified steps locally and forget learned tasks anytime", keywords: ["memory", "muscle", "learned", "forget", "replay"]),
        KumoroPrefsEntry(id: "privacy.excluded", section: .privacy, title: "Excluded apps & screen privacy", detail: "Manage apps Kumoro must never view or interact with", keywords: ["exclude", "citrix", "block", "privacy", "permission"]),
        KumoroPrefsEntry(id: "automations.rules", section: .automations, title: "Standing rules & triggers", detail: "Repeat actions when you say a phrase or snap your fingers", keywords: ["rules", "trigger", "automation", "snap", "phrase"]),
        KumoroPrefsEntry(id: "automations.terminal", section: .integrations, title: "Saved commands", detail: "Manage approved local functions and shortcuts", keywords: ["terminal", "script", "routine", "shortcut"]),
        KumoroPrefsEntry(id: "integrations.coding", section: .integrations, title: "Coding agents & services", detail: "Configure Codex, Claude Code, OpenCode and connected apps", keywords: ["coding", "agents", "opencode", "integration", "mcp", "connect"]),
        KumoroPrefsEntry(id: "integrations.raycast", section: .integrations, title: "Workflows & local MCP (Free)", detail: "Import Raycast Free Snippets/Quicklinks JSON, local library, and optional loopback MCP servers", keywords: ["raycast", "free", "import", "json", "quicklink", "quicklinks", "snippet", "snippets", "template", "workflow", "mcp", "github", "linear", "notion", "token"]),
        KumoroPrefsEntry(id: "usage.summary", section: .usage, title: "Usage & call limits", detail: "Review daily listening/acting totals and session model-call caps", keywords: ["usage", "limit", "cap", "calls", "stats", "metrics"]),
        KumoroPrefsEntry(id: "advanced.library", section: .advanced, title: "Library & activity log", detail: "Open the Library window, session activity and tools", keywords: ["library", "activity", "log", "history", "tools", "routines"]),
        KumoroPrefsEntry(id: "about.version", section: .about, title: "About Kumoro", detail: "Version, build info and acknowledgements", keywords: ["version", "about", "github", "update", "license"])
    ]

    static func search(_ query: String) -> [KumoroPrefsEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let tokens = q.split(separator: " ").map(String.init)
        return all.compactMap { entry -> (Int, KumoroPrefsEntry)? in
            let hayTitle = entry.title.lowercased()
            let haySection = entry.section.title.lowercased()
            let hayDetail = entry.detail.lowercased()
            let hayKeys = entry.keywords.joined(separator: " ").lowercased()
            let combined = "\(hayTitle) \(haySection) \(hayDetail) \(hayKeys)"
            guard tokens.allSatisfy({ combined.contains($0) }) else { return nil }
            var score = 0
            if hayTitle == q { score += 100 }
            else if hayTitle.hasPrefix(q) { score += 60 }
            else if hayTitle.contains(q) { score += 40 }
            if haySection.contains(q) { score += 25 }
            if entry.keywords.contains(where: { $0.lowercased() == q }) { score += 50 }
            else if hayKeys.contains(q) { score += 20 }
            return (score, entry)
        }
        .sorted { $0.0 == $1.0 ? $0.1.title < $1.1.title : $0.0 > $1.0 }
        .map(\.1)
    }
}

/// Installed or running application entry cached off the main thread for instant Launcher search.
struct KumoroAppEntry: Identifiable, Equatable, Sendable {
    var id: String { KumoroShortcuts.canonicalAppKey(url) }
    let name: String
    let url: URL
}

enum KumoroLauncherCategory: String, CaseIterable, Identifiable {
    case local = "Local command"
    case actions = "Actions"
    case settings = "Settings"
    case apps = "Apps"
    case files = "Files"
    case workflows = "Workflows"
    case projects = "Projects"
    case history = "History"
    case web = "Web"
    case ask = "Ask Kumoro"

    var id: String { rawValue }
    var header: String { rawValue.uppercased() }
}

enum KumoroLauncherAction: Equatable {
    case openPrefs(KumoroPrefsSection)
    case openSystemSettings
    case openLibrary(KumoroPane)
    case openOnboarding
    case reuseRecent(String)
    case selectProject(URL)
    case chooseProject
    case startVoice
    case annotateScreen
    case runLocal(KumoroCommand)
    case openApp(name: String, url: URL)
    case openFile(URL)
    case openQuicklink(title: String, url: URL)
    case copySnippet(title: String, text: String)
    case copyInline(label: String, value: String)
    case openWeb(title: String, url: URL)
    case openSpotlight(String)
    case askKumoro(String)
}

struct KumoroLauncherItem: Identifiable, Equatable {
    let id: String
    let category: KumoroLauncherCategory
    let title: String
    let subtitle: String?
    let symbol: String
    let shortcut: String?
    let action: KumoroLauncherAction
}

/// Pure universal search & command index for the Kumoro Launcher.
/// Local commands, preferences, apps, projects and history never consume a model call.
enum KumoroLauncherIndex {
    private struct StaticEntry {
        let id: String
        let category: KumoroLauncherCategory
        let title: String
        let subtitle: String?
        let symbol: String
        let shortcut: String?
        let keywords: [String]
        let priority: Int
        let action: KumoroLauncherAction
    }

    private static func staticEntries() -> [StaticEntry] {
        [
            StaticEntry(id: "act.prefs", category: .actions, title: "Open Kumoro Settings", subtitle: "Preferences and model setup", symbol: "gearshape", shortcut: "⌘,", keywords: ["settings", "preferences", "prefs", "config", "configure", "options"], priority: 100, action: .openPrefs(.general)),
            StaticEntry(id: "act.sysPrefs", category: .actions, title: "Open Mac System Settings", subtitle: "macOS system preferences", symbol: "gearshape.2", shortcut: nil, keywords: ["settings", "system settings", "mac settings", "macos preferences"], priority: 95, action: .openSystemSettings),
            StaticEntry(id: "act.voice", category: .actions, title: "Start voice session (Beta)", subtitle: "Talk to Kumoro while working", symbol: "waveform", shortcut: nil, keywords: ["voice", "talk", "listen", "speak", "mic", "microphone", "live"], priority: 92, action: .startVoice),
            StaticEntry(id: "act.library", category: .actions, title: "Open Library", subtitle: "Projects, tools and activity", symbol: "sidebar.left", shortcut: "⌘L", keywords: ["library", "workspace", "sidebar", "window", "history"], priority: 80, action: .openLibrary(.activity)),
            StaticEntry(id: "act.code", category: .actions, title: "Code review & project tasks", subtitle: "View changed files and task outcomes", symbol: "chevron.left.forwardslash.chevron.right", shortcut: nil, keywords: ["code", "review", "diff", "project", "coding", "git"], priority: 70, action: .openLibrary(.code)),
            StaticEntry(id: "act.project", category: .actions, title: "Choose project folder…", subtitle: "Attach a folder for coding or review", symbol: "folder.badge.plus", shortcut: "⌘O", keywords: ["folder", "project", "repo", "repository", "open folder"], priority: 72, action: .chooseProject),
            StaticEntry(id: "act.annotate", category: .actions, title: "Annotate screen", subtitle: "Draw or mark directly over apps", symbol: "pencil.tip", shortcut: nil, keywords: ["annotate", "draw", "sketch", "mark", "ink", "screen"], priority: 75, action: .annotateScreen),
            StaticEntry(id: "act.activity", category: .actions, title: "Session activity", subtitle: "View this session’s action timeline", symbol: "clock.arrow.circlepath", shortcut: nil, keywords: ["activity", "log", "timeline", "steps"], priority: 62, action: .openLibrary(.activity)),
            StaticEntry(id: "act.tools", category: .actions, title: "Tools & routines", subtitle: "Annotate the screen and your routines", symbol: "square.grid.2x2", shortcut: nil, keywords: ["tools", "routines", "utilities"], priority: 60, action: .openLibrary(.tools)),
            StaticEntry(id: "set.voice", category: .settings, title: "Voice Settings", subtitle: "Transcription, microphone and wake word", symbol: "mic", shortcut: nil, keywords: ["settings", "voice", "mic", "microphone", "parakeet", "transcription", "wake", "wake word", "assistant voice", "speech"], priority: 90, action: .openPrefs(.voice)),
            StaticEntry(id: "set.models", category: .settings, title: "Model Settings", subtitle: "Fast, Balanced, Deep and local models", symbol: "sparkles", shortcut: nil, keywords: ["settings", "model", "models", "intelligence", "claude", "codex", "ollama", "lm studio", "local", "apple", "ai"], priority: 88, action: .openPrefs(.intelligence)),
            StaticEntry(id: "set.control", category: .settings, title: "Computer Control Settings", subtitle: "Approvals, mouse speed and shortcuts", symbol: "cursorarrow.click.2", shortcut: nil, keywords: ["settings", "control", "mouse", "speed", "approval", "permission", "shortcuts", "takeover"], priority: 82, action: .openPrefs(.control)),
            StaticEntry(id: "set.privacy", category: .settings, title: "Privacy Settings", subtitle: "Screen access, excluded apps and task memory", symbol: "hand.raised", shortcut: nil, keywords: ["settings", "privacy", "screen", "screenshots", "memory", "muscle", "exclude"], priority: 78, action: .openPrefs(.privacy)),
            StaticEntry(id: "set.appearance", category: .settings, title: "Appearance Settings", subtitle: "Ink pen, paper and overlay colors", symbol: "paintbrush", shortcut: nil, keywords: ["settings", "appearance", "theme", "orb", "color", "overlay", "pen", "paper"], priority: 64, action: .openPrefs(.appearance)),
            StaticEntry(id: "set.automations", category: .settings, title: "Automations & Rules", subtitle: "Standing phrases and snap triggers", symbol: "repeat", shortcut: nil, keywords: ["settings", "automations", "rules", "triggers", "snap"], priority: 58, action: .openPrefs(.automations)),
            StaticEntry(id: "set.integrations", category: .settings, title: "Integrations", subtitle: "Coding agents, saved commands and workflows", symbol: "puzzlepiece.extension", shortcut: nil, keywords: ["settings", "integrations", "coding", "agents", "connect", "opencode"], priority: 55, action: .openPrefs(.integrations)),
            StaticEntry(id: "set.usage", category: .settings, title: "Usage Summary", subtitle: "Daily usage and session call limits", symbol: "chart.bar", shortcut: nil, keywords: ["settings", "usage", "stats", "limit", "calls", "quota"], priority: 50, action: .openPrefs(.usage)),
            StaticEntry(id: "set.advanced", category: .settings, title: "Advanced Settings", subtitle: "Library, activity and tools", symbol: "wrench.and.screwdriver", shortcut: nil, keywords: ["settings", "advanced", "diagnostics", "developer", "debug"], priority: 40, action: .openPrefs(.advanced)),
            StaticEntry(id: "set.about", category: .settings, title: "About Kumoro", subtitle: "Version, shortcuts and acknowledgements", symbol: "info.circle", shortcut: nil, keywords: ["settings", "about", "version", "github", "info", "help", "shortcuts", "keyboard"], priority: 66, action: .openPrefs(.about)),
            StaticEntry(id: "act.welcome", category: .actions, title: "Welcome guide", subtitle: "Quick tour and setup", symbol: "hand.wave", shortcut: nil, keywords: ["welcome", "onboarding", "guide", "tour", "help", "info", "getting started"], priority: 64, action: .openOnboarding)
        ]
    }

    static func browseCommands() -> [KumoroLauncherItem] {
        staticEntries().map {
            KumoroLauncherItem(id: $0.id, category: $0.category, title: $0.title, subtitle: $0.subtitle, symbol: $0.symbol, shortcut: $0.shortcut, action: $0.action)
        }
    }

    static func search(
        query: String,
        projects: [String] = [],
        recents: [KumoroRecent] = [],
        apps: [KumoroAppEntry] = [],
        files: [KumoroFileEntry] = [],
        quicklinks: [KumoroRaycastQuicklink] = [],
        snippets: [KumoroRaycastSnippet] = [],
        hasProjectSelected: Bool = false,
        includeAskFallback: Bool = true
    ) -> [KumoroLauncherItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let q = trimmed.lowercased()
        let tokens = q.split(separator: " ").map(String.init)
        var results: [KumoroLauncherItem] = []

        // 0. Instant unit/base/timestamp/UUID answer & explicit web search bangs (zero AI calls)
        if let inline = KumoroQuickConverter.evaluate(trimmed) {
            results.append(KumoroLauncherItem(
                id: "inline.answer",
                category: .local,
                title: inline.value,
                subtitle: [inline.label, inline.detail].compactMap { $0 }.joined(separator: " · "),
                symbol: "equal.circle.fill",
                shortcut: "↵",
                action: .copyInline(label: inline.label, value: inline.value)
            ))
        }
        if let bang = KumoroWebBangs.parseExplicit(trimmed) {
            results.append(KumoroLauncherItem(
                id: bang.id,
                category: .web,
                title: "Search \(bang.provider) for “\(bang.query)”",
                subtitle: bang.url.host ?? "Open in default browser · no AI call",
                symbol: bang.symbol,
                shortcut: "↵",
                action: .openWeb(title: "\(bang.provider): \(bang.query)", url: bang.url)
            ))
        }
        let fileQueryInfo = KumoroFileSearch.parseQuery(trimmed)
        let explicitFileSearch = fileQueryInfo?.isExplicit == true
        if explicitFileSearch, !files.isEmpty {
            for f in files.prefix(8) {
                results.append(KumoroLauncherItem(
                    id: "file.\(f.id)",
                    category: .files,
                    title: f.name,
                    subtitle: f.folderSummary,
                    symbol: f.isDirectory ? "folder.fill" : "doc",
                    shortcut: "⌘↵",
                    action: .openFile(f.url)
                ))
            }
        }

        // 1. Direct local system/git query (zero model calls)
        if let local = KumoroCommand.match(trimmed), !local.needsFolder || hasProjectSelected {
            results.append(KumoroLauncherItem(
                id: "local.\(local.rawValue)",
                category: .local,
                title: local.rawValue,
                subtitle: "Run locally on this Mac · no AI call",
                symbol: "terminal",
                shortcut: "↵",
                action: .runLocal(local)
            ))
        }

        // 2. Actions & Preferences
        let scoredStatic = staticEntries().compactMap { entry -> (Int, StaticEntry)? in
            guard let s = matchScore(query: q, tokens: tokens, title: entry.title, keywords: entry.keywords) else { return nil }
            return (s, entry)
        }
        .sorted {
            if $0.0 != $1.0 { return $0.0 > $1.0 }
            if $0.1.priority != $1.1.priority { return $0.1.priority > $1.1.priority }
            return $0.1.title < $1.1.title
        }

        for (_, entry) in scoredStatic.prefix(8) {
            results.append(KumoroLauncherItem(
                id: entry.id,
                category: entry.category,
                title: entry.title,
                subtitle: entry.subtitle,
                symbol: entry.symbol,
                shortcut: entry.shortcut,
                action: entry.action
            ))
        }

        // 3. Installed / running apps (handles "open safari", "safari", etc.)
        let appQuery = appLookupQuery(from: q)
        if !appQuery.isEmpty, appQuery.count <= 40 {
            let appTokens = appQuery.split(separator: " ").map(String.init)
            let matchedApps = apps.compactMap { app -> (Int, KumoroAppEntry)? in
                guard let s = matchScore(query: appQuery, tokens: appTokens, title: app.name, keywords: []) else { return nil }
                return (s, app)
            }
            .sorted { $0.0 == $1.0 ? $0.1.name < $1.1.name : $0.0 > $1.0 }
            for (_, app) in matchedApps.prefix(4) {
                results.append(KumoroLauncherItem(
                    id: "app.\(app.id)",
                    category: .apps,
                    title: "Open \(app.name)",
                    subtitle: app.url.deletingLastPathComponent().path,
                    symbol: "app.badge",
                    shortcut: nil,
                    action: .openApp(name: app.name, url: app.url)
                ))
            }
        }

        // 3.5. Free Local Workflow Library (Quicklinks & Snippets — zero AI model calls)
        let wfQuery = appLookupQuery(from: q)
        let linkNeedle = wfQuery.isEmpty ? q : wfQuery
        for link in quicklinks {
            if matchScore(query: linkNeedle, tokens: linkNeedle.split(separator: " ").map(String.init), title: link.name, keywords: link.aliases) != nil,
               case .success(let safeURL) = KumoroRaycastValidation.validateQuicklinkURL(link.urlString) {
                results.append(KumoroLauncherItem(
                    id: "ql.\(link.id)",
                    category: .workflows,
                    title: link.name,
                    subtitle: safeURL.host ?? safeURL.absoluteString,
                    symbol: "link",
                    shortcut: "↵",
                    action: .openQuicklink(title: link.name, url: safeURL)
                ))
            }
        }
        for snippet in snippets {
            if matchScore(query: q, tokens: tokens, title: snippet.name, keywords: snippet.aliases) != nil,
               case .success(let safeText) = KumoroRaycastValidation.validateSnippetText(snippet.text) {
                results.append(KumoroLauncherItem(
                    id: "sn.\(snippet.id)",
                    category: .workflows,
                    title: "Copy “\(snippet.name)”",
                    subtitle: "Plain-text snippet (\(safeText.count) chars)",
                    symbol: "doc.on.clipboard",
                    shortcut: "↵",
                    action: .copySnippet(title: snippet.name, text: safeText)
                ))
            }
        }

        // 3.75. Local Spotlight files (skipped if already promoted via `f <query>` prefix)
        if !explicitFileSearch, !files.isEmpty {
            for f in files.prefix(6) {
                results.append(KumoroLauncherItem(
                    id: "file.\(f.id)",
                    category: .files,
                    title: f.name,
                    subtitle: f.folderSummary,
                    symbol: f.isDirectory ? "folder.fill" : "doc",
                    shortcut: "⌘↵",
                    action: .openFile(f.url)
                ))
            }
        }

        // 4. Projects
        for path in projects {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            if matchScore(query: q, tokens: tokens, title: name, keywords: [path]) != nil {
                results.append(KumoroLauncherItem(
                    id: "proj.\(path)",
                    category: .projects,
                    title: name,
                    subtitle: path,
                    symbol: "folder",
                    shortcut: nil,
                    action: .selectProject(url)
                ))
            }
        }

        // 5. Recent tasks
        let matchingRecents = recents.filter { $0.goal.localizedCaseInsensitiveContains(trimmed) }.prefix(3)
        for recent in matchingRecents {
            results.append(KumoroLauncherItem(
                id: "recent.\(recent.id.uuidString)",
                category: .history,
                title: recent.goal,
                subtitle: recent.outcome,
                symbol: "arrow.up.left",
                shortcut: nil,
                action: .reuseRecent(recent.goal)
            ))
        }
        // 6. Ask Kumoro fallback (promoted to top when it reads like a natural-language task/question)
        if includeAskFallback {
            let askItem = KumoroLauncherItem(
                id: "ask.current",
                category: .ask,
                title: "Ask about “\(trimmed)”",
                subtitle: "Start with Kumoro",
                symbol: "arrow.up.right",
                shortcut: "↵",
                action: .askKumoro(trimmed)
            )
            // Offer direct Google search right from the keyboard when not an explicit bang/math/conversion.
            let googleFallback: KumoroLauncherItem? = (
                KumoroWebBangs.parseExplicit(trimmed) == nil &&
                KumoroQuickConverter.evaluate(trimmed) == nil &&
                evaluateSimpleMath(trimmed) == nil
            ) ? KumoroWebBangs.fallbackGoogle(trimmed).map { google in
                KumoroLauncherItem(
                    id: google.id,
                    category: .web,
                    title: "Search Google for “\(google.query)”",
                    subtitle: "Open in default browser · no AI call",
                    symbol: google.symbol,
                    shortcut: nil,
                    action: .openWeb(title: "Google: \(google.query)", url: google.url)
                )
            } : nil
            if looksLikeRequest(q) {
                results.insert(askItem, at: results.first?.category == .local ? 1 : 0)
                if let googleFallback { results.append(googleFallback) }
            } else {
                if let googleFallback { results.append(googleFallback) }
                results.append(askItem)
            }
        }

        // Order by category consistency when Ask wasn't explicitly promoted
        return results
    }

    static func looksLikeRequest(_ lower: String) -> Bool {
        let prefixes = ["summarize ", "explain ", "help ", "write ", "draft ", "find ", "show me how ", "how do i ", "what is ", "what's ", "why ", "compare ", "review ", "remind ", "turn ", "move ", "organize ", "create ", "fix ", "translate "]
        if prefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        return lower.contains("?") || lower.split(separator: " ").count >= 4
    }

    private static func appLookupQuery(from lower: String) -> String {
        for prefix in ["open ", "launch ", "switch to ", "start "] where lower.hasPrefix(prefix) {
            return String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return lower.split(separator: " ").count <= 2 ? lower : ""
    }

    private static func matchScore(query: String, tokens: [String], title: String, keywords: [String]) -> Int? {
        let t = title.lowercased()
        let kw = keywords.map { $0.lowercased() }
        let combined = ([t] + kw).joined(separator: " ")
        if t == query { return 120 }
        if t.hasPrefix(query) { return 90 }
        if kw.contains(query) { return 85 }
        if t.contains(query) { return 65 }
        if kw.contains(where: { $0.hasPrefix(query) }) { return 60 }
        if kw.contains(where: { $0.contains(query) }) { return 45 }
        if !tokens.isEmpty && tokens.allSatisfy({ combined.contains($0) }) { return 30 }
        return nil
    }

    /// Safe, zero-eval arithmetic evaluator for quick inline answers like "17 × 23" or "12% of 4500".
    static func evaluateSimpleMath(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        for prefix in ["what is ", "what's ", "calculate ", "compute ", "eval "] where lower.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
            break
        }
        if s.hasSuffix("?") || s.hasSuffix("=") || s.hasSuffix(".") { s.removeLast() }
        // Support "12% of 4500" / "12 percent of 4,500"
        let pctPattern = #"(?i)^(\d{1,6}(?:\.\d{1,4})?)\s*(?:%|percent)\s+of\s+([\d,]{1,14}(?:\.\d{1,4})?)$"#
        if let regex = try? NSRegularExpression(pattern: pctPattern),
           let match = regex.firstMatch(in: s.trimmingCharacters(in: .whitespaces), range: NSRange(location: 0, length: s.trimmingCharacters(in: .whitespaces).utf16.count)) {
            let trimmedS = s.trimmingCharacters(in: .whitespaces)
            if let a = Range(match.range(at: 1), in: trimmedS), let b = Range(match.range(at: 2), in: trimmedS),
               let pct = Double(trimmedS[a]),
               let base = Double(trimmedS[b].replacingOccurrences(of: ",", with: "")) {
                let value = (pct / 100.0) * base
                guard value.isFinite else { return nil }
                if value.rounded() == value, abs(value) < 1e15 { return String(Int64(value)) }
                let formatter = NumberFormatter()
                formatter.maximumFractionDigits = 6
                formatter.minimumFractionDigits = 0
                formatter.usesGroupingSeparator = false
                return formatter.string(from: NSNumber(value: value))
            }
        }
        s = s.replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        // Must contain at least one binary operator and only numbers/operators/parens.
        let allowed = CharacterSet(charactersIn: "0123456789.+-*/() ")
        guard !s.isEmpty, s.count <= 80, s.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              s.contains(where: { "+-*/".contains($0) }),
              s.contains(where: { $0.isNumber }) else { return nil }
        var parser = MathParser(s)
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else { return nil }
        if value.rounded() == value, abs(value) < 1e15 {
            return String(Int64(value))
        }
        let formatter = NumberFormatter()
        formatter.maximumFractionDigits = 6
        formatter.minimumFractionDigits = 0
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value))
    }

    private struct MathParser {
        private let chars: [Character]
        private var index = 0
        init(_ string: String) { self.chars = Array(string) }
        var isAtEnd: Bool { mutating get { skipSpaces(); return index >= chars.count } }

        private mutating func skipSpaces() {
            while index < chars.count, chars[index] == " " { index += 1 }
        }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while true {
                skipSpaces()
                guard index < chars.count else { break }
                let op = chars[index]
                guard op == "+" || op == "-" else { break }
                index += 1
                guard let rhs = parseTerm() else { return nil }
                lhs = op == "+" ? lhs + rhs : lhs - rhs
            }
            return lhs
        }

        private mutating func parseTerm() -> Double? {
            guard var lhs = parseFactor() else { return nil }
            while true {
                skipSpaces()
                guard index < chars.count else { break }
                let op = chars[index]
                guard op == "*" || op == "/" else { break }
                index += 1
                guard let rhs = parseFactor() else { return nil }
                if op == "/" {
                    guard rhs != 0 else { return nil }
                    lhs /= rhs
                } else {
                    lhs *= rhs
                }
            }
            return lhs
        }

        private mutating func parseFactor() -> Double? {
            skipSpaces()
            guard index < chars.count else { return nil }
            if chars[index] == "+" { index += 1; return parseFactor() }
            if chars[index] == "-" { index += 1; return parseFactor().map { -$0 } }
            if chars[index] == "(" {
                index += 1
                guard let value = parseExpression() else { return nil }
                skipSpaces()
                guard index < chars.count, chars[index] == ")" else { return nil }
                index += 1
                return value
            }
            let start = index
            var seenDot = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber { index += 1 }
                else if c == "." && !seenDot { seenDot = true; index += 1 }
                else { break }
            }
            guard index > start else { return nil }
            return Double(String(chars[start..<index]))
        }
    }

    /// Scans standard macOS app folders and running regular apps into a deduplicated list.
    static func scanApplications(running: [NSRunningApplication] = []) -> [KumoroAppEntry] {
        var seen = Set<String>()
        var out: [KumoroAppEntry] = []
        let fm = FileManager.default
        func add(_ name: String, _ url: URL) {
            let key = KumoroShortcuts.canonicalAppKey(url)
            guard !seen.contains(key), !name.isEmpty else { return }
            seen.insert(key)
            out.append(KumoroAppEntry(name: name, url: url))
        }
        for app in running where app.activationPolicy == .regular {
            if let url = app.bundleURL, let name = app.localizedName {
                add(name, url)
            }
        }
        let dirs = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications")
        ]
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let url = URL(fileURLWithPath: (dir as NSString).appendingPathComponent(item))
                let name = String(item.dropLast(4))
                add(name, url)
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
