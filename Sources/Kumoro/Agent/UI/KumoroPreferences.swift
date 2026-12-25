import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Navigation state for the dedicated native macOS Kumoro Preferences window.
@MainActor @Observable
final class KumoroPrefsNav {
    static let shared = KumoroPrefsNav()
    var section: KumoroPrefsSection = .general
    var search = ""

    func open(_ target: KumoroPrefsSection) {
        section = target
        search = ""
    }
}

/// Separate native macOS Preferences window with sidebar navigation and full settings search.
struct KumoroPreferencesView: View {
    @AppStorage(KumoroFeedback.offKey) private var dontAskFeedback = false
    @Bindable var session: KumoroSession
    @Bindable private var prefs = KumoroPrefsNav.shared
    @Bindable private var app = AppState.shared
    @AppStorage(ScreenPrivacy.defaultsKey) private var excludedApps = ""
    @AppStorage("kumoro.bottomVoiceGlow") private var bottomVoiceGlow = true
    @AppStorage(KumoroApp.spotlightKey) private var spotlight = false
    @AppStorage("kumoro.pointerHighlights") private var pointerHighlights = true
    @State private var bg = Color.blue
    @State private var fg = Color.white
    @State private var showTechMetrics = false
    @State private var raycastError: String?
    @State private var confirmClear = false
    @AppStorage(KumoroCaptureVisibility.key) private var visibleInSharing = false
    @State private var newQuicklinkName = ""
    @State private var newQuicklinkURL = ""
    @State private var newSnippetName = ""
    @State private var newSnippetText = ""
    @State private var importSummary: String?
    @State private var newMCPName = ""
    @State private var newMCPEndpoint = ""
    @State private var serverTokenDrafts: [String: String] = [:]

    private var searchResults: [KumoroPrefsEntry] {
        KumoroPrefsIndex.search(prefs.search)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $prefs.section) {
                if !prefs.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("Matches") {
                        if searchResults.isEmpty {
                            Text("No matching settings").foregroundStyle(.secondary)
                        } else {
                            ForEach(searchResults) { entry in
                                Button {
                                    prefs.section = entry.section
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Label(entry.title, systemImage: entry.section.symbol)
                                            .font(.callout.weight(.medium))
                                        Text(entry.section.title)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    ForEach(KumoroPrefsSection.allCases) { section in
                        Label(section.title, systemImage: section.symbol)
                            .tag(section)
                    }
                }
            }
            .searchable(text: $prefs.search, placement: .sidebar, prompt: "Search settings")
            .navigationSplitViewColumnWidth(min: 205, ideal: 220, max: 250)
        } detail: {
            VStack(spacing: 0) {
                HStack {
                    Label(prefs.section.title, systemImage: prefs.section.symbol)
                        .font(.title3.weight(.semibold))
                    Spacer()
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 6)

                detailForm
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 520, minHeight: 460)
        }
        .frame(minWidth: 740, minHeight: 500)
        .onAppear {
            bg = Color(hex: session.overlayBackground) ?? .blue
            fg = Color(hex: session.overlayText) ?? .white
        }
    }

    @ViewBuilder private var detailForm: some View {
        switch prefs.section {
        case .general: generalSection
        case .voice: voiceSection
        case .intelligence: intelligenceSection
        case .control: controlSection
        case .appearance: appearanceSection
        case .privacy: privacySection
        case .automations: KumoroRulesView(session: session)
        case .integrations: integrationsSection
        case .usage: usageSection
        case .advanced: advancedSection
        case .about: aboutSection
        }
    }

    // MARK: - General

    private var generalSection: some View {
        Form {
            if !app.settingsIssues.isEmpty {
                Section("Found a problem when opening") {
                    ForEach(app.settingsIssues, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    Button("Dismiss") { app.settingsIssues = [] }
                }
            }
            Section("Startup & window") {
                Toggle("Open at login", isOn: Binding(
                    get: { app.settings.launchAtLogin },
                    set: { app.settings.launchAtLogin = $0 }
                ))
                Toggle("Show Kumoro in Dock", isOn: Binding(
                    get: { app.settings.showInDock },
                    set: { app.settings.showInDock = $0 }
                ))
                Toggle("Play interface sounds", isOn: $app.settings.uiSounds)
                if app.settings.uiSounds {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Preview sounds")
                        HStack(spacing: 8) {
                            Button("Mic on") { UISound.listenStart.preview() }
                            Button("Ready") { UISound.ready.preview() }
                            Button("Mic off") { UISound.listenEnd.preview() }
                            Button("Needs you") { UISound.needsYou.preview() }
                            Button("Done") { UISound.done.preview() }
                            Button("Problem") { UISound.problem.preview() }
                        }
                        .controlSize(.small)
                        .disabled(app.call != nil || app.persistenceDisabled || session.voiceOn || session.connectingVoice || session.isSpeaking)
                    }
                }
                LabeledContent(spotlight ? "Open the search bar" : "Start or stop listening", value: "⌥Space")
                LabeledContent("Start listening", value: "Tap ⌃⌥")
                LabeledContent("Circle to Search", value: "Hold ⌃⌥, drag or click, then release")
                Text("Control + Option requires Accessibility access.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(app.hotkeyProblems, id: \.self) { issue in
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            Section("Spotlight mode") {
                Toggle("⌥Space opens a search bar", isOn: $spotlight)
                Text("Off: ⌥Space starts listening right away. On: it opens a bar to type in, search apps and pick what to share.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("Search bar position")
                    Spacer()
                    Button("Reset to upper center") { KumoroApp.shared.launcher.resetPosition() }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Voice

    private var voiceSection: some View {
        let parakeetInstalled = KumoroParakeet.ready
        return Form {
            Section("Transcription") {
                Picker("Speech model", selection: Binding(
                    get: { session.installingParakeet ? "parakeet" : session.transcription },
                    set: { $0 == "apple" ? session.useAppleSpeech() : session.useParakeet() }
                )) {
                    Text("Apple Speech · built in").tag("apple")
                    Text("Parakeet · recommended").tag("parakeet")
                }
                .disabled(session.isActive)

                if session.transcription == "parakeet" || session.installingParakeet {
                    HStack {
                        if session.installingParakeet {
                            ProgressView(value: session.parakeetPart).progressViewStyle(.linear).frame(width: 110)
                            Text("\(Int(session.parakeetPart * 100))%  \(session.parakeetStatus ?? ""). Apple Speech listens until it’s ready.").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        } else if parakeetInstalled {
                            Label("Installed", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Spacer()
                            Menu("Manage…") {
                                Button("Verify model files") { session.installParakeet() }
                                Button("Reinstall") { session.installParakeet() }
                            }
                            .fixedSize()
                            .disabled(session.isActive)
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Not installed yet")
                                Text("On-device transcription downloads once (~2.5 GB).")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Download (2.5 GB)") { session.installParakeet() }
                                .disabled(session.isActive || session.installingParakeet)
                        }
                    }
                }
                if let status = session.parakeetStatus, !session.installingParakeet {
                    HStack {
                        Text(status).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                        Spacer()
                        Button("Try again") { session.installParakeet() }.controlSize(.small)
                    }
                }
            }
            Section {
                Label("Through speakers, Kumoro can sometimes hear its own replies and take them for you. Headphones fix it. So does turning off “Speak replies aloud”.",
                      systemImage: "exclamationmark.bubble")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Hands-free & wake word") {
                Toggle("Listen on this Mac for “Hey Kumo” between sessions", isOn: $session.wakeEnabled)
                if session.wakeEnabled {
                    HStack {
                        Label(
                            session.lastWakeError ?? (session.standbyListening ? "Listening for “Hey Kumo”" : "Standby paused"),
                            systemImage: session.standbyListening ? "mic.fill" : "mic.slash"
                        )
                        .foregroundStyle(session.lastWakeError != nil ? .orange : .secondary)
                        Spacer()
                        if session.wakeMuted {
                            Button("Resume listening") { session.wakeMuted = false }
                        }
                    }
                }
                Text("Wake starts with the front window. Say “wait for me” to hold, “resume” to continue, or “stop listening” to mute.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Dictation") {
                Toggle("Hold \(app.settings.dictationChord.title) to dictate in any app", isOn: $app.settings.dictationEnabled)
                if app.settings.dictationEnabled {
                    Picker("Keys", selection: $app.settings.dictationChord) {
                        ForEach(ModifierChord.allCases.filter { $0 != .controlOption }, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                if app.settings.dictationEnabled {
                    Picker("Language", selection: $app.settings.recognitionLocale) {
                        Text("System language").tag(String?.none)
                        ForEach(RecognitionLocales.all, id: \.identifier) { l in
                            Text(Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(Optional(l.identifier))
                        }
                    }
                    VocabularyEditor()
                }
                Toggle("Tidy dictation as you speak", isOn: $session.dictationFormatted)
                Toggle("Say “start dictation” during a session", isOn: $session.dictationEnabled)
                Text("Talk naturally and it’s typed where your cursor is. With tidying on, filler words and false starts are dropped, “no wait…” corrections are applied, and punctuation and lists are added (one quick model call per sentence).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Audio & replies") {
                Toggle("Switch to the Mac’s default microphone if disconnected", isOn: Binding(
                    get: { KumoroMicRoute.fallbackAllowed },
                    set: { UserDefaults.standard.set($0, forKey: KumoroMicRoute.fallbackKey) }
                ))
                Toggle("Speak replies aloud (beta)", isOn: $session.speakReplies)
                Toggle("Concise spoken replies", isOn: $session.concise)
                Toggle("Echo cancellation (beta): ignore sound this Mac plays", isOn: Binding(
                    get: { UserDefaults.standard.bool(forKey: KumoroVoice.echoCancellationKey) },
                    set: { UserDefaults.standard.set($0, forKey: KumoroVoice.echoCancellationKey) }
                ))
                Text("Applies when the next session starts. If a headset or speaker makes echo cancellation fail, Kumoro switches back to the plain microphone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            MicrophoneSection()
            Section("Speech privacy") {
                Toggle("Let Apple’s servers transcribe if this Mac can’t", isOn: $app.settings.allowServerSpeechRecognition)
                Text("Only matters with Apple Speech. When off, your voice never leaves this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Speaking voice") {
                if app.settings.ttsEngine == .system {
                    Picker("Mac voice", selection: $app.settings.voiceIdentifier) {
                        Text("System default").tag(String?.none)
                        ForEach(SpeechController.voices, id: \.identifier) { Text($0.name).tag(Optional($0.identifier)) }
                    }
                    .onChange(of: app.settings.voiceIdentifier) { _, id in app.speech.speak("This is how I’ll sound.", voiceIdentifier: id) }
                }
                Picker("Speed", selection: $app.settings.speechRate) {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5], id: \.self) { Text("\($0.formatted())×").tag($0) }
                }
            }
            LocalVoiceSection()
        }
        .formStyle(.grouped)
    }

    // MARK: - Intelligence

    private var intelligenceSection: some View {
        Form {
            Section("Provider") {
                Picker("Engine", selection: Binding(get: { session.chosenEngine }, set: { if let engine = $0 { session.engine = engine } })) {
                    if session.chosenEngine == nil { Text("Choose…").tag(KumoroEngine?.none) }
                    Text("Codex · Headless").tag(KumoroEngine?.some(.codex))
                    Text("Claude Code").tag(KumoroEngine?.some(.claude))
                    Text("Your own API key").tag(KumoroEngine?.some(.api))
                    Text("Open source, on this Mac").tag(KumoroEngine?.some(.local))
                    Text("Apple on-device").tag(KumoroEngine?.some(.apple))
                }
                if session.chosenEngine == nil {
                    Text("Nothing is connected until you choose. Kumoro’s quick answers and opening apps work without an AI.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if session.engine == .apple {
                    Text(KumoroAppleModel.problem ?? "Runs privately and offline using Apple Intelligence. Text-only with a smaller context, best for short tasks.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if session.engine == .codex {
                    Picker("Codex model", selection: $session.codexModel) {
                        ForEach(session.codexChoices) { model in
                            Text(model.id == CodexRunner.defaultModel ? "Codex default" : (model.supportsVision == false ? "\(model.id) · text only" : model.id))
                                .tag(model.id)
                        }
                    }
                    Picker("Reasoning effort", selection: $session.codexEffort) {
                        ForEach(KumoroCodexEffort.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Button(session.findingCodexModels ? "Loading Codex models…" : "Refresh Codex models") {
                        Task { await session.refreshCodexModels() }
                    }
                    .disabled(session.findingCodexModels)
                    Text(CodexRunner.cli == nil
                         ? "Install the Codex CLI and run `codex login` in Terminal."
                         : "Uses your Codex login in a temporary read-only session. Kumoro verifies and executes every step.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if session.engine == .api {
                    KumoroAPISetup(session: session)
                } else if session.engine == .claude {
                    KumoroClaudeModelPicker(session: session)
                    Text("Runs headless through Claude Code (`claude -p`) with its tools, MCP servers and history disabled.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("Local model", selection: $session.localModel) {
                        Text("Choose…").tag(KumoroLocalModel?.none)
                        ForEach(session.localModels) { m in
                            Text("\(m.id) · \(m.server)").tag(KumoroLocalModel?.some(m))
                        }
                    }
                    Button("Find local models") { Task { await session.refreshLocalModels() } }
                    Text("Connects to any OpenAI-compatible server running on this Mac (LM Studio, Ollama, llama.cpp, Qwen). Kumoro never silently switches a local model to a cloud provider.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            await session.refreshCodexModels()
            await session.refreshLocalModels()
        }
    }

    // MARK: - Computer Control

    private var controlSection: some View {
        Form {
            Section("Behavior") {
                Picker("Approval level", selection: $session.permission) {
                    ForEach(KumoroPermission.allCases) { p in
                        Label(p.title, systemImage: p.symbol).tag(p)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Mouse speed")
                        Spacer()
                        Text(String(format: "%.1f×", session.mouseSpeed))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $session.mouseSpeed, in: 0.3...4)
                    Text("Higher speeds shorten the glide before clicks and scrolling. You can also say “slow the mouse down”.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Check everyday risky steps itself", isOn: $session.autoReview)
                    .disabled(session.permission != .pauseOnRisk)
                Text("Before sending, posting or deleting something you asked for, Kumoro double-checks with its model instead of stopping to ask. Money, passwords, accounts and anything unclear still ask you.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("When you use the mouse or keyboard", selection: $session.resumeAfterInput) {
                    ForEach(KumoroUserHold.choices, id: \.self) { Text(KumoroUserHold.title($0)).tag($0) }
                }
            }
            Section("Assistance") {
                Toggle("Prefer keyboard shortcuts and local commands", isOn: $session.preferShortcuts)
                Toggle("Numbered targets and zoom grid", isOn: $session.numbersEnabled)
                Text("Press Esc once to stop and clear the screen, twice to close Kumoro. Clicking, scrolling or typing pauses a task; switching apps while it is paused stops it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Permissions") {
                ForEach([PermissionKind.accessibility, .screenRecording, .microphone, .speechRecognition]) { PermissionRow(kind: $0) }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        Form {
            Section("Live feedback") {
                Toggle("Show voice glow at the bottom of the screen", isOn: $bottomVoiceGlow)
                Text("The cloud responds to your voice even when this glow is off.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Highlight Kumoro’s pointer", isOn: $pointerHighlights)
                Text("Follow Kumoro’s mouse movements and clicks. Reduce Motion turns off the expanding click ring.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Drawing & lessons") {
                Toggle("Speak lessons aloud", isOn: $session.speakLessons)
                Text(session.speakReplies ? "Lessons are spoken already, because “Speak replies aloud” is on in Voice."
                     : "Only lessons and tutorials are read out. Other replies stay silent. The speaker button on a lesson changes it for that lesson.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Lesson paper", selection: $session.paper) {
                    Text("Automatic").tag(KumoroPaper?.none)
                    ForEach(KumoroPaper.allCases) { Text($0.title).tag(Optional($0)) }
                }
                Picker("Pen style", selection: $session.drawingStyle) {
                    Text("Automatic").tag(DrawingStyle?.none)
                    ForEach(DrawingStyle.allCases) { Text($0.title).tag(Optional($0)) }
                }
            }
            Section("Live overlay colors") {
                Picker("Pen and pointer color", selection: $app.settings.cursorColor) {
                    ForEach(Palette.cursor.indices, id: \.self) { Text(Palette.cursor[$0].name).tag($0) }
                }
                ColorPicker("Background", selection: $bg, supportsOpacity: false)
                    .onChange(of: bg) { _, c in session.overlayBackground = c.hexRGB }
                ColorPicker("Text", selection: $fg, supportsOpacity: false)
                    .onChange(of: fg) { _, c in session.overlayText = c.hexRGB }
                Button("Reset overlay colors") {
                    session.overlayBackground = KumoroSession.overlayDefault
                    session.overlayText = "#FFFFFF"
                    bg = Color(hex: KumoroSession.overlayDefault) ?? .blue
                    fg = .white
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Privacy

    private var privacySection: some View {
        Form {
            Section("What the AI can see") {
                if session.engine != .apple {
                    Toggle("Include screenshots", isOn: $session.sendPictures)
                        .disabled(session.engine == .codex && session.selectedCodexModel.supportsVision == false)
                }
                Text(privacySummary)
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Apps to never look at", text: $excludedApps, prompt: Text("com.apple.Safari, com.apple.mail"))
                    .onChange(of: excludedApps) { _, _ in app.pauseScreenAssistance() }
                Text("Enter bundle IDs, separated by commas. Citrix is always excluded, and Kumoro pauses while an excluded app is in front.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Calls and recordings") {
                Toggle("Show Kumoro in screen sharing", isOn: $visibleInSharing)
                    .onChange(of: visibleInSharing) { _, _ in KumoroCaptureVisibility.apply() }
                Text("Turn this on for a demo, so people on a Teams, Zoom or WhatsApp call see Kumoro, its cursor and its drawings when you share your whole screen. They will also see Kumoro’s replies. Off, it stays out of every screenshot and recording.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Saved history") {
                Button("Delete saved chats and activity history…", role: .destructive) { confirmClear = true }
                Text("Removes chats and activity saved on this Mac, including older ones. Your settings and learned tasks stay.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .confirmationDialog("Delete saved chats and activity history?", isPresented: $confirmClear) {
                Button("Delete", role: .destructive) { app.appUsage = []; app.activity = []; app.clearAllLocalMemory() }
            } message: { Text("This can’t be undone.") }
            Section("Task memory (muscle memory)") {
                Toggle("Replay verified tasks locally", isOn: $session.muscleMemory)
                Text("Remembers safe button names and keys from verified tasks so repeats run in a fraction of the time. Every step still pauses before sending or deleting.")
                    .font(.caption).foregroundStyle(.secondary)
                let learned = session.learnedRoutines
                if learned.isEmpty {
                    Text("Nothing learned yet.").foregroundStyle(.secondary)
                } else {
                    ForEach(learned.prefix(12), id: \.goal) { r in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.goal).lineLimit(1)
                                Text("\(r.moves.count) steps in \(r.app)" + (r.uses > 0 ? " · repeated \(r.uses)×" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Forget") { session.forgetRoutines(r.goal) }.buttonStyle(.borderless)
                        }
                    }
                    Button("Forget all \(learned.count) learned tasks", role: .destructive) {
                        session.forgetRoutines()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Integrations

    private var integrationsSection: some View {
        @Bindable var raycast = session.raycastSettings
        return Form {
            Section("Coding agents") { CodingAgentPicker() }
            SavedFunctionsSection()
            Section("Workflows & Local Library (Free)") {
                Toggle("Enable Quicklinks & Snippets", isOn: $raycast.enabled)
                Text("100% free and offline — no Raycast Pro required. Import Snippets or Quicklinks exported as JSON from Raycast Free, or add them below. Off by default: zero background listeners or network calls when disabled.")
                    .font(.caption).foregroundStyle(.secondary)
                if raycast.enabled {
                    Toggle("Quicklinks (static HTTPS only)", isOn: $raycast.quicklinksEnabled)
                    Toggle("Snippets (plain text, drafts left unsent)", isOn: $raycast.snippetsEnabled)
                    TextField("Approved HTTPS hosts (optional, comma-separated)", text: $raycast.approvedHostsText, prompt: Text("linear.app, github.com"))
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Import Raycast JSON…") { importRaycastJSONFile(into: raycast) }
                        Button("Export library JSON…") { exportLibraryJSONFile(from: raycast) }
                            .disabled(raycast.library.quicklinks.isEmpty && raycast.library.snippets.isEmpty)
                    }
                    if let importSummary {
                        Text(importSummary).font(.caption).foregroundStyle(.secondary)
                    }
                    if let raycastError {
                        Text(raycastError).font(.caption).foregroundStyle(.red)
                    }
                    ForEach(raycast.library.quicklinks) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.name).font(.callout.weight(.medium))
                                Text(item.urlString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) { raycast.removeLocalQuicklink(id: item.id) } label: {
                                Image(systemName: "trash")
                            }.buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        TextField("Link name", text: $newQuicklinkName).textFieldStyle(.roundedBorder)
                        TextField("https://…", text: $newQuicklinkURL).textFieldStyle(.roundedBorder)
                        Button("Add link") {
                            do {
                                try raycast.addLocalQuicklink(name: newQuicklinkName, url: newQuicklinkURL)
                                newQuicklinkName = ""
                                newQuicklinkURL = ""
                                raycastError = nil
                            } catch {
                                raycastError = error.localizedDescription
                            }
                        }
                    }
                    ForEach(raycast.library.snippets) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.name).font(.callout.weight(.medium))
                                Text("\(item.text.count) chars · plain text").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) { raycast.removeLocalSnippet(id: item.id) } label: {
                                Image(systemName: "trash")
                            }.buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        TextField("Snippet name", text: $newSnippetName).textFieldStyle(.roundedBorder)
                        TextField("Plain text template", text: $newSnippetText).textFieldStyle(.roundedBorder)
                        Button("Add snippet") {
                            do {
                                try raycast.addLocalSnippet(name: newSnippetName, text: newSnippetText)
                                newSnippetName = ""
                                newSnippetText = ""
                                raycastError = nil
                            } catch {
                                raycastError = error.localizedDescription
                            }
                        }
                    }
                }
            }
            if raycast.enabled {
                Section("Local MCP Servers (Free, Optional)") {
                    Text("Connect any standard local MCP server on 127.0.0.1 / localhost (GitHub, Linear, Notion, etc.) — no Raycast Pro needed. Only read-only metadata tools are discovered; tokens stay in macOS Keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(raycast.mcpServers) { server in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(server.name).font(.callout.weight(.medium))
                                    Text(server.endpoint).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text((raycast.serverStatuses[server.id] ?? .off).label)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            HStack {
                                SecureField(
                                    raycast.hasServerToken(for: server.id) ? "Token saved (replace)" : "Optional Bearer token",
                                    text: Binding(
                                        get: { serverTokenDrafts[server.id] ?? "" },
                                        set: { serverTokenDrafts[server.id] = $0 }
                                    )
                                ).textFieldStyle(.roundedBorder)
                                Button("Save") {
                                    do {
                                        try raycast.saveServerToken(serverTokenDrafts[server.id] ?? "", for: server.id)
                                        serverTokenDrafts[server.id] = ""
                                        raycastError = nil
                                    } catch {
                                        raycastError = error.localizedDescription
                                    }
                                }.disabled((serverTokenDrafts[server.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button("Test") {
                                    raycastError = nil
                                    Task { await raycast.testMCPServer(id: server.id, using: session.raycastProvider) }
                                }
                                Button(role: .destructive) {
                                    raycast.removeMCPServer(id: server.id)
                                    serverTokenDrafts[server.id] = nil
                                } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    HStack {
                        TextField("Server name", text: $newMCPName).textFieldStyle(.roundedBorder)
                        TextField("http://127.0.0.1:port/mcp", text: $newMCPEndpoint).textFieldStyle(.roundedBorder)
                        Button("Add server") {
                            do {
                                _ = try raycast.addMCPServer(name: newMCPName, endpoint: newMCPEndpoint)
                                newMCPName = ""
                                newMCPEndpoint = ""
                                raycastError = nil
                            } catch {
                                raycastError = error.localizedDescription
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Usage

    private var usageSection: some View {
        Form {
            Section("Today") {
                HStack(spacing: 14) {
                    usageTile(label: "Listening", value: KumoroUsageView.minutes(session.usage.listeningSeconds), symbol: "mic")
                    usageTile(label: "Acting", value: KumoroUsageView.minutes(session.usage.actingSeconds), symbol: "cursorarrow.click.2")
                    usageTile(label: "Model calls", value: "\(session.usage.calls)", symbol: "sparkles")
                }
                .padding(.vertical, 4)
            }
            Section("Session limit") {
                LabeledContent("Calls this session", value: session.callCap > 0 ? "\(session.callsThisSession) of \(session.callCap)" : "\(session.callsThisSession)")
                Toggle("Limit model calls per session", isOn: Binding(
                    get: { session.callCap > 0 },
                    set: { session.callCap = $0 ? 200 : 0 }
                ))
                if session.callCap > 0 {
                    Stepper("Stop after \(session.callCap) calls", value: $session.callCap, in: 10...2000, step: 10)
                }
                Text("Applies to cloud models (Codex and Claude). On-device models can keep running past the limit.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("Technical details (all time)", isExpanded: $showTechMetrics) {
                    let m = session.metrics
                    LabeledContent("Tasks", value: "\(m.tasks)")
                    LabeledContent("Verified complete", value: m.tasks == 0 ? "–" : "\(m.verified) (\(Int(m.verifiedRate * 100))%)")
                    LabeledContent("Finished without a model", value: "\(m.localOnly)")
                    LabeledContent("Replayed from memory", value: "\(m.replayed)")
                    LabeledContent("Actions", value: "\(m.localActions) local · \(m.modelActions) model")
                    LabeledContent("Model calls", value: "\(m.modelCalls)")
                    LabeledContent("Time to first action", value: m.firstActionCount == 0 ? "–" : String(format: "%.2f s avg", m.meanFirstAction))
                    LabeledContent("Task time", value: m.tasks == 0 ? "–" : String(format: "%.1f s avg", m.meanTask))
                    LabeledContent("Failed steps", value: "\(m.failedSteps)")
                    LabeledContent("Focus-change stops", value: "\(m.staleStops)")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func usageTile(label: String, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        Form {
            Section("Workspace") {
                KumoroToolRow("Session activity log", symbol: "clock.arrow.circlepath") {
                    KumoroApp.shared.openLibrary(.activity)
                }
                KumoroToolRow("Tools & routines", symbol: "square.grid.2x2") {
                    KumoroApp.shared.openLibrary(.tools)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - About

    private var aboutSection: some View {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return Form {
            Section {
                HStack(spacing: 16) {
                    KumoroOrb(phase: .ready, level: 0, size: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Kumoro").font(.title2.weight(.semibold))
                        Text("Version \(version) (\(build))")
                            .font(.callout).foregroundStyle(.secondary)
                        Text("A floating computer-use assistant built natively for macOS.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
            }
            Section("Updates") {
                Toggle("Tell me when a new version is out", isOn: Binding(get: { KumoroUpdate.shared.enabled }, set: { KumoroUpdate.shared.enabled = $0 }))
                if let newer = KumoroUpdate.shared.newer { Label("Kumoro \(newer) is out.", systemImage: "arrow.down.circle.fill").foregroundStyle(.blue) }
                Button("Copy the update command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(KumoroUpdate.command, forType: .string)
                }
                Text("Paste it into Terminal to install the latest version. Kumoro asks GitHub for the version number once a day and sends nothing about you.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Feedback") {
                KumoroToolRow("Send feedback", symbol: "bubble.left.and.text.bubble.right") { KumoroFeedback.open() }
                Toggle("Ask me now and then how Kumoro is doing", isOn: Binding(get: { !dontAskFeedback }, set: { dontAskFeedback = !$0 }))
                Text("Opens kumoro.app in your browser with your Kumoro and macOS versions filled in. You write the rest. Nothing is sent until you send it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Links") {
                KumoroToolRow("Kumoro on GitHub", symbol: "chevron.left.forwardslash.chevron.right") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/\(KumoroUpdate.repo)")!)
                }
                KumoroToolRow("Take the tour", symbol: "play.circle") { KumoroApp.shared.showTour() }
                KumoroToolRow("Show welcome guide", symbol: "hand.wave") {
                    KumoroApp.shared.openOnboarding()
                }
                Text("Press ⌥Space anywhere to talk to Kumoro. Press ⌘, anytime to open these preferences.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func importRaycastJSONFile(into settings: KumoroRaycastSettings) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let report = try settings.importLibraryJSON(data)
            importSummary = report.summary
            raycastError = report.rejected.isEmpty ? nil : report.rejected.prefix(3).map { "\($0.name): \($0.reason)" }.joined(separator: " ")
        } catch {
            raycastError = error.localizedDescription
        }
    }

    private func exportLibraryJSONFile(from settings: KumoroRaycastSettings) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "kumoro-workflows.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try settings.exportLibraryJSON()
            try data.write(to: url, options: .atomic)
            importSummary = "Exported \(settings.library.quicklinks.count) links & \(settings.library.snippets.count) snippets."
            raycastError = nil
        } catch {
            raycastError = error.localizedDescription
        }
    }

    private var privacySummary: String {
        if session.usingLocal {
            return "Screen content stays on this Mac. Text-only models skip screenshots."
        }
        let provider = session.engine == .codex ? "OpenAI through Codex"
            : session.engine == .api ? "\(session.apiChoice.who) with your API key" : "Anthropic through Claude Code"
        let pictures = session.sendPictures && (session.engine != .codex || session.selectedCodexModel.supportsVision != false)
        let content = pictures ? "your request, screen text and a redacted screenshot" : "your request and screen text only"
        return "Each model call sends \(content) to \(provider)."
    }
}
