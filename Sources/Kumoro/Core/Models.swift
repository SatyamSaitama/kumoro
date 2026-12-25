import Foundation

// MARK: - Conversation entities

enum MessageRole: String, Codable { case user, coordinator, worker, notice }
enum MessageStatus: String, Codable { case streaming, complete, cancelled, failed }

enum RouteKind: String, Codable, CaseIterable, Identifiable {
    case quick, deep, background, screen
    var id: String { rawValue }
    var title: String {
        switch self {
        case .quick: "Quick answer"
        case .deep: "Deep reasoning"
        case .background: "Background task"
        case .screen: "Show on screen"
        }
    }
    var symbol: String {
        switch self {
        case .quick: "bolt.fill"
        case .deep: "brain"
        case .background: "person.2.fill"
        case .screen: "hand.point.up.left.fill"
        }
    }
}

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case ollama, openAICompatible, claudeCode, codex
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ollama: "Ollama"
        case .openAICompatible: "OpenAI-compatible (LM Studio, llama.cpp…)"
        case .claudeCode: "Claude Code (your Claude login)"
        case .codex: "Codex headless (your Codex login)"
        }
    }
    var isHeadless: Bool { self == .claudeCode || self == .codex }
}

struct ProviderConfig: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var kind: ProviderKind
    var baseURL: String
    var usesAPIKey = false
    /// nil preserves existing providers; false lets an independent server own model loading.
    var loadModelsWithLMStudio: Bool? = nil
    /// Opt-in concise instructions; nil preserves the existing screen policy.
    var conciseScreenPrompt: Bool? = nil

    var host: String { URL(string: baseURL)?.host ?? "" }
    /// Only loopback endpoints count as local. Anything else is treated as external.
    /// Headless CLIs use their cloud login, whatever address is filled in.
    var isLocal: Bool { !kind.isHeadless && ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()) }
    var usesLMStudioManagement: Bool { kind == .openAICompatible && isLocal && (loadModelsWithLMStudio ?? true) }
    var usesConciseScreenPrompt: Bool { isLocal && (conciseScreenPrompt ?? false) }
}

struct ModelTarget: Codable, Hashable {
    var providerID: UUID
    var model: String
}

/// Per-response record of how a request was routed. Shown in "Why this route?".
struct RouteRecord: Codable, Hashable {
    var kind: RouteKind
    var providerName: String
    var endpointHost: String
    var model: String
    var isLocal: Bool
    var reason: String
    var decidedBy: String
    var contextSources: [String]
    var workerName: String? = nil
}

struct ContextAttachment: Identifiable, Codable, Hashable {
    enum Kind: String, Codable { case window, display, region, selectedText, annotatedScreen, file, document }
    var id = UUID()
    var kind: Kind
    var label: String
    var createdAt = Date()
    // Transient content — excluded from CodingKeys so it is never written to disk.
    var text: String = ""
    var imagePNG: Data? = nil
    var includeImage = true

    var hasContent: Bool { !text.isEmpty || imagePNG != nil }
    var symbol: String {
        switch kind {
        case .window: "macwindow"
        case .display: "display"
        case .region: "rectangle.dashed"
        case .selectedText: "text.cursor"
        case .annotatedScreen: "pencil.tip.crop.circle"
        case .file: "doc"
        case .document: "doc.richtext"
        }
    }
    enum CodingKeys: String, CodingKey { case id, kind, label, createdAt }
}

struct Message: Identifiable, Codable, Hashable {
    var id = UUID()
    var role: MessageRole
    var agentID: UUID? = nil
    var authorName: String
    var text: String
    var status: MessageStatus = .complete
    var isReasoning = false
    var route: RouteRecord? = nil
    var attachments: [ContextAttachment] = []
    var error: String? = nil
    var createdAt = Date()
    var updatedAt = Date()
}

struct Conversation: Identifiable, Codable, Hashable {
    var id = UUID()
    var title = "New conversation"
    var messages: [Message] = []
    var isPinned: Bool? = nil
    var createdAt = Date()
    var updatedAt = Date()
}

// MARK: - Cast

/// A character you can call (the anime cast). Not an agent: it has no tools and does no work, it only talks.
struct Agent: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var symbol: String
    var role: String
    var tint: Int? = nil
    var character: AnimeCharacter? = nil
    var avatarPath: String? = nil

    var tintIndex: Int { tint ?? name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Agent.tintCount }
    static let tintCount = 8
}

/// A timer/alarm that rings, speaks and notifies. Survives restarts; missed ones ring once on launch.
struct ScheduledAlarm: Identifiable, Codable, Hashable {
    var id = UUID()
    var fireAt: Date
    var message: String
    var createdBy: String = "you"
    var fired = false
}

/// A fact the user asked the assistant to remember.
struct MemoryItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var text: String
    var createdAt = Date()
}

struct AuditEvent: Identifiable, Codable, Hashable {
    var id = UUID()
    var date = Date()
    var event: String
    /// Metadata only (route, provider host, model, counts). Never prompt, audio or screen content.
    var detail: String
}

// MARK: - Settings

enum RoutingMode: String, Codable, CaseIterable, Identifiable {
    case automatic, manual
    var id: String { rawValue }
}

enum FallbackPolicy: String, Codable, CaseIterable, Identifiable {
    case ask, localAlternative
    var id: String { rawValue }
    var title: String { self == .ask ? "Ask me" : "Try another local model automatically" }
}

enum SendShortcut: String, Codable, CaseIterable, Identifiable {
    case returnKey, commandReturn
    var id: String { rawValue }
    var title: String { self == .returnKey ? "Return (⌥Return for newline)" : "⌘Return" }
    var hint: String { self == .returnKey ? "↩ send · ⌥↩ newline" : "⌘↩ send" }
}

struct HotKeySpec: Codable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32
}

struct AppSettings: Codable, Equatable {
    var providers: [ProviderConfig] = [
        ProviderConfig(name: "LM Studio", kind: .openAICompatible, baseURL: "http://localhost:1234/v1"),
        ProviderConfig(name: "Ollama", kind: .ollama, baseURL: "http://localhost:11434"),
    ]
    var quickTarget: ModelTarget? = nil
    var deepTarget: ModelTarget? = nil
    var workerTarget: ModelTarget? = nil
    var routingMode: RoutingMode = .automatic
    var manualRoute: RouteKind = .quick
    var allowExternalProviders = false
    var fallbackPolicy: FallbackPolicy = .ask
    var contextCharLimit = 48_000


    var pushToTalkEnabled = true
    var reviewTranscriptBeforeSend = true
    var speakResponses = false
    var voiceIdentifier: String? = nil
    var allowServerSpeechRecognition = false

    var speechRate = 1.0
    var ttsEngine: VoiceEngineKind = .system
    var sttEngine: VoiceEngineKind = .system
    var vibeVoice = "Emma"
    var vibeSteps = 3   // VibeVoice diffusion steps: 2 fastest, 3 balanced (≈1.7× real time), 5 best (≈1.1×, can stall)
    var whisperModel = "small.en"
    var personalAIPath = "~/projects/PersonalAI"
    var inputDeviceUID: String? = nil
    var recognitionLocale: String? = nil  // nil = system language
    var vocabulary: [String] = []

    var modifierPushToTalk = true
    var pushToTalkChord: ModifierChord = .controlOption
    var dictationEnabled = false
    var dictationChord: ModifierChord = .controlFn
    var hotkeyHandsFreeDictation = HotKeySpec(keyCode: 2, modifiers: 4096 | 2048)  // ⌃⌥D

    var cursorEnabled = true
    /// “Find all …” tours glide your real pointer from match to match (moving the mouse yourself stops it).
    var movePointerOnTours = true
    /// One-time upgrade: an existing Operator that could use your Mac also gets take-control mode and Mac controls.
    var operatorGotTakeControl = false
    /// You allowed edit mode once: from then on it sees the screen and uses the mouse and keyboard without asking per step.
    var editModeGranted = false
    /// When any agent has a question or needs your OK, it asks out loud and the mic opens for your answer.
    var askOutLoud = true
    /// Learn reusable skills by itself from tasks it finished well, and improve them each time.
    var learnSkills = true
    var localRoutines: [LocalRoutine]?
    /// Keep a local log of each round (screen text, model reply, what happened) to replay after changes.
    var recordReplays = true
    /// Offer to automate routines it notices (the apps you open every morning).
    var suggestHabits = true
    /// A contextual tip now and then (at most one a day, never about something you already use).
    var showTips = true
    /// "Explain X" gets a whiteboard lesson: drawn step by step and said out loud (in Excalidraw etc. if it's open and you say yes).
    var sketchExplanations = true
    /// "I don't understand this" on a video, PDF or course page: pause, a few spoken sentences and a few strokes right on the thing.
    var quickExplain = true
    /// How drawings look: Kumoro's signature ink, or plain lines.
    var drawingStyle: DrawingStyle = .signature
    /// The coding agent that gets "make this green" on your own app's page (nil: not set up; Kumoro answers itself).
    /// The coding agents you use (Claude Code, Codex…). With more than one, each request asks which (or remembers per project).
    var codingAgents: [CodingAgentKind] = []
    /// The single agent chosen before you could pick several; still honoured.
    var codingAgent: CodingAgentKind? = nil
    /// Which agent a project uses, when you ticked "use it for this project from now on".
    var codingAgentByProject: [String: CodingAgentKind] = [:]
    var codingAgentAccess: CodingAgentAccess = .edits
    /// Reload the browser tabs that show a project once its coding agent has changed it.
    var codingReloadPages = true
    /// What you said "always" to, per project folder: "Bash:npm install", "Tool:Task"…
    var codingAllow: [String: [String]] = [:]
    /// Where new projects are created, each in its own folder (empty: asked the first time).
    var codingWorkspace = ""
    /// Project folders by site ("localhost:3000" → path), plus "last" for requests with no page.
    var codingProjects: [String: String] = [:]
    /// Spoken briefings ("HH:mm", empty = off), meeting heads-ups, and weather in the briefing.
    var morningBriefingTime = "8:30"
    var eveningBriefingTime = ""
    var meetingHeadsUp = true
    var briefingWeather = true
    /// In edit mode, still ask before clicking send/delete/buy-type buttons.
    var editModeAskSensitive = true
    /// Where "play …" plays; auto uses the last service you named.
    var musicService: MusicService = .auto
    var lastMusicService: MusicService? = nil
    /// Named shell commands the assistant can run on request (Settings › Agents, or “save this as a function”).
    var savedFunctions: [SavedFunction] = []
    /// Hands-free: say the wake phrase ("hey kumoro, …"). On-device only; off by default.
    /// Meeting notes also transcribe your mic (you), not just the call's sound (everyone else).
    var meetingNotesMic = true
    /// Meeting heads-ups offer to take notes.
    var meetingNotesOffer = true
    var wakeWordEnabled = false
    var wakePhrase = "hey kumoro"
    /// Turn the Mac's volume down while you're talking to it.
    var duckWhileListening = true
    /// Keep a private, local timeline of which apps you used (for "what did I work on today?").
    var trackAppUsage = true
    /// Local control API on 127.0.0.1 for other tools (off by default; needs the token).
    var controlBridgeEnabled = false
    var controlBridgePort = 32150
    var controlBridgeToken = ""
    var cursorColor = 0
    /// How the companion looks (Settings › Cursor): Wisp is ours — a comet with eyes, a breathing glow and a motion trail.
    var cursorStyle: CursorStyle = .wisp
    /// "Shinobi" eyes: spinning tomoe while it works for you, ripple rings while it thinks.
    var shinobiEyes = false
    /// 0.7–1.6× the normal size.
    var cursorScale = 1.0
    /// A short fading tail while it moves.
    var cursorTrail = true
    var cursorDocked = false
    /// Soft pops when the mic opens and closes, a whoosh and tink when the cursor points at something.
    var uiSounds = true

    var announceSpoken = true
    var announceBesideCursor = true
    var quietWhenMicBusy = true
    var saveResultsToFolder = true
    var workspacePath = "~/Kumoro"

    var autoApproveCoordinatorActions = false
    var hotkeyGuide = HotKeySpec(keyCode: 5, modifiers: 4096 | 2048)  // ⌃⌥G
    var guideTarget: ModelTarget? = nil  // nil = best vision-capable local model, else deep
    /// The model that clicks and types (the voice assistant's action rounds, Operator). nil = the usual model.
    var computerUseTarget: ModelTarget? = nil
    /// Where a hosted model's requests go when it fails. nil = auto: the best local model that can see the screen.
    var localFallbackTarget: ModelTarget? = nil
    /// Use the vision model for everything (talk, drawing, agents) so LM Studio never swaps models.
    var singleModelMode = true
    var guideSecondsVisible = 14
    var maxAgentSteps = 40
    var harnessContextChars = 90_000   // fits the 32K-token window the talk/vision model is pinned to
    var reasoningEffort = "medium"   // gpt-oss style: low / medium / high
    var commandAllowRules: [String] = []   // command prefixes you chose "Always allow" for
    var allowedDomains: [String] = []
    /// Web reading is GET-only with private/local hosts blocked, so it runs without asking unless you turn this on.
    var askBeforeWebsites = false
    /// Agents with an anime character talk like that character (tone only).
    var characterPersonalities = true
    /// Real-life team dynamics: slackers procrastinate until pressured, perfectionists polish, speedsters rush.
    var teamRealism = true
    /// Teams use the model that fits each role (reasoning vs. vision) instead of one model for everything.
    /// How many models may be in memory. Light = one small model; Auto = light on 16 GB, lean on 24 GB or less.
    var memoryProfile: MemoryProfile = .light
    /// How loose the characters are when they talk (never affects the honesty of work reports).
    var chatTone: ChatTone = .casual
    /// Hide the notch island and cards while another app is full screen (movies, games, presentations).
    var hideInFullScreen = true

    var talkModeOutsidePanel = true
    var readFrontDocument = true
    var doubleControlTextMode = true
    var homeWidth: Double = 880
    var homeHeight: Double = 580
    var launchAtLogin = false

    var showInDock = false
    var showInScreenRecordings = true
    var quickPeekOnHover = true

    var sendShortcut: SendShortcut = .returnKey
    var hotkeyToggle = HotKeySpec(keyCode: 0, modifiers: 4096 | 256)        // ⌃⌘A
    var hotkeyPushToTalk = HotKeySpec(keyCode: 17, modifiers: 4096 | 2048)  // ⌃⌥T (hold)
    var hotkeyScreen = HotKeySpec(keyCode: 1, modifiers: 4096 | 2048)       // ⌃⌥S

    var homePanelEnabled = true
    var overlayEnabled = true
    var keepHistory = true
    var retentionDays = 0  // 0 = keep until cleared

    /// Clamps values into range and reports what was changed so the UI can explain it.
    mutating func validate() -> [String] {
        var issues: [String] = []
        if contextCharLimit < 4_000 {
            issues.append("Context limit too small; reset to 48,000 characters.")
            contextCharLimit = 48_000
        }
        if retentionDays < 0 { retentionDays = 0 }
        for p in providers where URL(string: p.baseURL)?.scheme == nil || p.host.isEmpty {
            issues.append("Provider “\(p.name)” has an invalid URL: \(p.baseURL)")
        }
        let ids = Set(providers.map(\.id))
        for (name, t) in [("Quick", quickTarget), ("Deep", deepTarget), ("Worker", workerTarget)] {
            if let t, !ids.contains(t.providerID) {
                issues.append("\(name) model points to a provider that no longer exists; cleared.")
                if name == "Quick" { quickTarget = nil } else if name == "Deep" { deepTarget = nil } else { workerTarget = nil }
            }
        }
        return issues
    }

    func provider(_ id: UUID?) -> ProviderConfig? { providers.first { $0.id == id } }

    /// Light runs one task at a time so the small model never has several generations competing for the GPU.
}

/// Decodes `T`, filling any keys missing from `data` with the values in `defaults`.
func decodeMerged<T: Codable>(_ type: T.Type, from data: Data, defaults: T) throws -> T {
    let base = try JSONSerialization.jsonObject(with: Store.encoder.encode(defaults)) as? [String: Any] ?? [:]
    guard let loaded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw CocoaError(.coderReadCorrupt)
    }
    let merged = base.merging(loaded) { _, new in new }
    return try Store.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: merged))
}

enum VoiceEngineKind: String, Codable, CaseIterable, Identifiable {
    case system, local   // local = VibeVoice (speech) / faster-whisper (recognition) via the voice sidecar
    var id: String { rawValue }
}

/// Modifier-only hold chords for push-to-talk and dictation.
enum ModifierChord: String, Codable, CaseIterable, Identifiable {
    case rightOption, controlOption, controlShift, controlFn, optionCommand, rightCommand
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rightOption: "Right ⌥"
        case .controlOption: "⌃⌥"
        case .controlShift: "⌃⇧"
        case .controlFn: "⌃ fn"
        case .optionCommand: "⌥⌘"
        case .rightCommand: "Right ⌘"
        }
    }
}

enum VoiceState: String {
    case idle = "Idle", listening = "Listening", transcribing = "Transcribing", thinking = "Thinking",
         speaking = "Speaking", paused = "Paused", error = "Error"
    var symbol: String {
        switch self {
        case .idle: "mic"
        case .listening: "waveform"
        case .transcribing: "text.bubble"
        case .thinking: "ellipsis.bubble"
        case .speaking: "speaker.wave.2.fill"
        case .paused: "pause.circle"
        case .error: "exclamationmark.triangle"
        }
    }
}


/// Light runs one small model (≤5B, vision if one is installed) for everything, one task at a time, with system
/// voices — the Mac stays responsive. Lean keeps one large model (vision + agents) plus a small fast one for voice
/// and chat — no swapping big models in and out. Performance allows extra large models (e.g. a separate reasoning
/// model) to take turns.
enum MemoryProfile: String, Codable, CaseIterable {
    case auto, light, lean, performance
    var title: String {
        switch self {
        case .auto: "Automatic"
        case .light: "Light (one small model)"
        case .lean: "Lean (one big model)"
        case .performance: "Performance (swap big models)"
        }
    }
    static var physicalGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    var isLight: Bool { self == .light || (self == .auto && Self.physicalGB <= 16.5) }
    var isLean: Bool { isLight || self == .lean || (self == .auto && Self.physicalGB <= 24.5) }
}


enum CursorStyle: String, Codable, CaseIterable, Identifiable {
    case wisp, eye, comet, dart, ring, blossom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .wisp: "Wisp"
        case .eye: "Eye"
        case .comet: "Comet"
        case .dart: "Dart"
        case .ring: "Outline"
        case .blossom: "Blossom"
        }
    }
}

enum ChatTone: String, Codable, CaseIterable {
    case clean, casual, unfiltered
    var title: String {
        switch self {
        case .clean: "Clean"
        case .casual: "Casual"
        case .unfiltered: "Unfiltered"
        }
    }
    /// Added wherever characters chat (channel, banter, calls). Work facts stay honest in every mode.
    var rule: String {
        switch self {
        case .clean:
            return "Keep it friendly and workplace-appropriate: no swearing, no put-downs. Still sound like yourself, not like an assistant."
        case .casual:
            return """
            Talk like friends at work: relaxed and natural, never stiff or assistant-like. You like the user and your team, and it \
            shows. A little teasing now and then is fine; save sarcasm for when it's actually funny, and skip swearing unless it's \
            very much you. Most messages should just be you being yourself and being useful — not a roast.
            """
        case .unfiltered:
            return """
            No filter: this is the team's private chat among friends. Swearing, roasting, dark jokes and complaining are all \
            allowed — but only as much as YOUR character would, and not in every message. A kind character stays kind; a gruff \
            one is gruff, not cruel. Most lines should still be you being yourself, not an insult. Never apologize or sound like \
            an assistant or HR. Two hard limits: nothing sexual, and no slurs.
            """
        }
    }
}

extension AppSettings {
    /// The coding agents that are turned on, in a fixed order.
    var enabledCodingAgents: [CodingAgentKind] {
        let on = codingAgents.isEmpty ? (codingAgent.map { [$0] } ?? []) : codingAgents
        return CodingAgentKind.allCases.filter { on.contains($0) }
    }
}
