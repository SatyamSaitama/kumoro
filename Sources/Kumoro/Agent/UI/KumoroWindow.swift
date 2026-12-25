import AppKit
import SwiftUI

/// Opens and closes everything Kumoro shows: the floating Launcher, dedicated Preferences, optional Library,
/// live floating control and screen overlay.
@MainActor
final class KumoroApp {
    static let shared = KumoroApp()
    var liveChanged: (Bool) -> Void = { _ in }
    let control = KumoroControlController()
    let overlay = KumoroOverlayController()
    let modelPanel = KumoroModelPanelController()
    let launcher = KumoroLauncherController()
    lazy var preferences = HostedWindowController(title: "Kumoro Settings", size: NSSize(width: 820, height: 580), autosave: "KumoroPreferencesWindow") {
        KumoroPreferencesView(session: KumoroSession.shared)
    }
    /// Spotlight mode: ⌥Space opens the search bar. Off, it starts listening.
    static let spotlightKey = "kumoro.spotlight"
    static var spotlight: Bool { UserDefaults.standard.bool(forKey: spotlightKey) }

    lazy var onboarding = makeOnboarding(returning: false)
    /// `returning`: opened again only for a missing permission, so it ends without another hello.
    private func makeOnboarding(returning: Bool) -> HostedWindowController<KumoroOnboardingView> { HostedWindowController(title: "Welcome to Kumoro", size: NSSize(width: 680, height: 620), autosave: "KumoroOnboardingWindow") {
        KumoroOnboardingView(session: KumoroSession.shared) { [weak self] toured in
            self?.onboarding.close()
            if toured, !returning { self?.showTour(thenListen: true) } else if Self.spotlight { self?.launcher.show() }
        }
    } }

    /// What still has to be allowed before it can listen and work. A refused microphone is a choice: then you type.
    static func missing(_ permissions: PermissionCenter) -> [PermissionKind] {
        [PermissionKind.accessibility, .screenRecording].filter { permissions.state($0) != .allowed }
            + KumoroVoice.permissions.filter { permissions.state($0) == .notRequested }
    }

    private func openPermissions() {
        if !onboarding.isVisible {
            KumoroOnboardingStore().reopen(at: .permissions)
            onboarding = makeOnboarding(returning: true)
        }
        onboarding.show()
    }

    /// Why a session didn't start, where it can be put right.
    private func showProblem() {
        AppState.shared.permissions.refresh()
        if Self.spotlight { launcher.show() }
        else if !Self.missing(AppState.shared.permissions).isEmpty { openPermissions() }
        else if let why = KumoroNav.shared.error ?? KumoroSession.shared.lastError {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Kumoro couldn’t start"
            alert.informativeText = why
            alert.runModal()
        }
    }

    private let tour = KumoroTourController()
    func showTour(thenListen: Bool = false) {
        launcher.close(restoreFocus: false)
        tour.show { [weak self] in if thenListen { self?.listenFromShortcut(welcoming: true) } }
    }


    /// Whether setup was open, and is in front now.
    @discardableResult
    func bringSetupForward() -> Bool {
        if onboarding.isVisible { onboarding.show(); return true }
        tour.close()   // ⌥Space during the tour is the real thing already
        return false
    }
    lazy var window = HostedWindowController(title: "Kumoro Library", size: NSSize(width: 980, height: 660), autosave: "KumoroWindow") {
        KumoroHomeView(session: KumoroSession.shared)
    }

    private init() {
        KumoroSession.shared.onPresent = { [weak self] on in
            guard let self else { return }
            self.liveChanged(on)
            if on {
                // One control at a time: while a session runs, the orb is where you talk and type.
                if self.launcher.isVisible, self.launcher.state.selection == nil { self.launcher.close(restoreFocus: false) }
                self.control.show(on: Self.screen(for: KumoroSession.shared.scope))
                self.overlay.show()
                self.modelPanel.show()
            } else {
                self.control.hide()
                self.overlay.hide()
                self.modelPanel.hide()
            }
        }
    }

    /// Default entry point: opens the compact floating Launcher, or the orb's typing box while a session runs.
    func showWindow() {
        if KumoroSession.shared.isActive {
            launcher.close(restoreFocus: false)
            KumoroControlController.openTyping()
        } else {
            launcher.show()
        }
    }

    func showWindow(_ pane: KumoroPane) {
        switch pane {
        case .new:
            showWindow()
        case .settings:
            openPreferences(.general)
        case .rules:
            openPreferences(.automations)
        case .usage:
            openPreferences(.usage)
        case .code, .tools, .activity:
            openLibrary(pane)
        }
    }

    func openPreferences(_ section: KumoroPrefsSection = .general) {
        KumoroPrefsNav.shared.open(section)
        preferences.show()
    }

    func openLibrary(_ pane: KumoroPane = .activity) {
        KumoroNav.shared.pane = pane
        window.show()
    }

    func openOnboarding() {
        onboarding.show()
    }

    /// ⌥Space and the menu entry: ends a running session, else starts listening (or, in Spotlight mode, opens the bar).
    func toggle() {
        if bringSetupForward() { return }
        if KumoroSession.shared.isActive {
            Task { await KumoroSession.shared.end(reason: nil) }
        } else if launcher.isVisible {
            launcher.close(restoreFocus: true)
        } else if !Self.spotlight {
            listenFromShortcut()
        } else {
            launcher.show()
            UISound.blink.play()
        }
    }

    private var requestingVoice = false

    /// `welcoming`: the first time, right after setup. The bar opens too, and says there are two ways to ask.
    func listenFromShortcut(welcoming: Bool = false) {
        guard !requestingVoice else { return }
        requestingVoice = true
        Task {
            defer { requestingVoice = false }
            let app = AppState.shared
            app.permissions.refresh()
            guard Self.missing(app.permissions).isEmpty else {
                KumoroNav.shared.error = "Kumoro still needs a permission before it can listen."
                showProblem()
                return
            }
            guard !KumoroSession.shared.isActive else { return }
            app.wakeWord.stop()
            let hears = KumoroVoice.permissions.allSatisfy { app.permissions.state($0) == .allowed }
            launch(goal: nil, voice: hears)
            if KumoroNav.shared.error != nil { showProblem(); return }
            guard welcoming || !hears else { return }
            for _ in 0..<20 where !KumoroSession.shared.isActive { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(0.6))   // the orb is on its way up
            guard KumoroSession.shared.isActive else { return }
            if welcoming { KumoroSession.shared.welcome(hears: hears) }
            KumoroControlController.openTyping()
            guard welcoming else { return }
            // The bar has shown it's there: away again, and a few things to try in its place.
            try? await Task.sleep(for: .seconds(5))
            KumoroControlState.shared.closeTyping += 1
            try? await Task.sleep(for: .seconds(0.4))
            KumoroSession.shared.offerStarters()
        }
    }

    /// Starts a session. With a goal it begins right away; with voice it listens.
    func launch(goal: String?, scope: KumoroScope? = nil, voice: Bool, waking: Bool = false) {
        let s = KumoroSession.shared
        let app = AppState.shared
        guard !app.speech.isRecording, !app.conversationActive, !app.meetingNotesActive,
              app.call == nil, !app.assistantActing, !app.routineRunning, !app.isGenerating,
              !app.coordinatorGenerating, app.speech.state != .speaking else {
            KumoroNav.shared.error = "Finish the current task, call or recording before starting a live session."
            return
        }
        let target = scope ?? Self.defaultScope()
        let started = ContinuousClock.now
        KumoroNav.shared.error = nil
        // Just opened from the Dock there's no last app yet: the front window on the pointer's screen is the one meant.
        let previousApp = launcher.takePreviousApp() ?? ScreenContextService.shared.lastExternalApp ?? {
            guard let desktop = KumoroDesktop.read() else { return nil }
            let here = desktop.windows.first { $0.display == KumoroDesktop.pointerDisplay() } ?? desktop.windows.first
            return here.flatMap { NSRunningApplication(processIdentifier: $0.pid) }
        }()
        launcher.close(restoreFocus: false)
        if window.isVisible { window.close() }
        // Hand the screen back to the app the user was in, so Kumoro works there and not on its own window.
        if !waking { previousApp?.activate() }
        Task {
            await s.start(scope: target, voice: voice)
            guard s.isActive else { showProblem(); return }
            if waking {
                guard s.voiceOn, !ScreenPrivacy.paused, !s.wakeMuted else { return }
                guard s.keyboardTarget(target) != nil else {
                    await s.end(reason: "The active window changed. Say “Hey Kumo” again.")
                    return
                }
                s.announceScope()
                if let goal, !goal.isEmpty { s.heardFinal(goal) }
                return
            }
            guard let goal, !goal.isEmpty else { return }
            // Let focus return to the target in parallel with capture startup.
            let revision = s.revision
            while previousApp?.isActive != true && ContinuousClock.now < started.advanced(by: .milliseconds(250)) {
                try? await Task.sleep(for: .milliseconds(15))
            }
            guard s.isActive, s.revision == revision, s.phase != .paused else { return }
            s.submit(goal)
            if KumoroNav.shared.draft.trimmingCharacters(in: .whitespacesAndNewlines) == goal {
                KumoroNav.shared.draft = ""
            }
        }
    }

    static func defaultScope() -> KumoroScope {
        let screen = ScreenDriver.screenUnderMouse() ?? NSScreen.main
        let id = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
        return .display(id)
    }

    static func screen(for scope: KumoroScope?) -> NSScreen? {
        if case .display(let id)? = scope {
            return NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id }
        }
        return ScreenDriver.screenUnderMouse()
    }
}

private extension ModelInfo {
    var codexTitle: String {
        if id == CodexRunner.defaultModel { return "Codex default" }
        return supportsVision == false ? id + " · text only" : id
    }
}

/// A single draft follows the user between panes. Project work is routed to the coding
/// agent, while live tasks use the screen planner and its approval gate.
struct KumoroStartView: View {
    @Bindable var session: KumoroSession
    @Bindable private var nav = KumoroNav.shared
    @State private var windows: [WindowChoice] = []
    @State private var dictation: KumoroVoice?
    @State private var startingMic = false
    @State private var localResult: (title: String, output: String)?
    @State private var pendingQuery: KumoroCommand?
    @State private var localTask: Task<Void, Never>?
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var goal: String { nav.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var project: Bool { nav.project != nil && !session.isActive }
    private var query: KumoroCommand? {
        guard session.preferShortcuts, !session.isActive, project || session.mode.acts else { return nil }
        return KumoroCommand.match(goal)
    }
    private var windowSelected: Bool { if case .window = nav.scope { return !project }; return false }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 17) {
                if let result = localResult {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label(result.title, systemImage: "terminal").font(.headline)
                            Spacer()
                            Button { localResult = nil; focused = true } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).accessibilityLabel("Dismiss output")
                        }
                        ScrollView([.horizontal, .vertical]) {
                            Text(result.output).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, maxHeight: 195, alignment: .topLeading)
                    }.padding(18).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                } else if project {
                    Image(systemName: "folder").font(.system(size: 35, weight: .light)).foregroundStyle(.secondary)
                } else {
                    KumoroOrb(phase: session.isActive ? session.phase : (nav.dictating ? .listening : .ready),
                               size: 43, connecting: startingMic || session.connectingVoice,
                               meter: session.orbMeter ?? dictation?.orbMeter)
                        .frame(height: 54)
                }
                if localResult == nil {
                    Text(project ? "What should we build?" : session.isActive ? session.phase.pill : "What should we do?")
                        .font(.system(size: 25, weight: .regular)).tracking(-0.5)
                }
                if session.isActive {
                    if let status = session.approval?.reason ?? session.goal ?? session.reply {
                        Text(status).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                    }
                    HStack {
                        Button(session.phase == .paused ? "Resume" : "Pause") {
                            if session.phase == .paused { Task { await session.resume() } } else { session.pause() }
                        }
                        Button("Show control") { KumoroApp.shared.window.close() }
                    }
                }
                if project, query == nil, let warning = nav.accessWarning {
                    Label(warning, systemImage: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
                }
                if let error = nav.error ?? (project ? nil : session.lastError) {
                    HStack {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        Text(error).font(.callout).lineLimit(4).textSelection(.enabled)
                        if error.contains("Accessibility") || error.contains("Recording") || error.contains("Microphone") {
                            Button("Permissions") { Router.shared.openSettings(.control) }
                        }
                        if error == session.lastError, session.offersClaude { Button("Use Claude") { session.switchToClaude() } }
                        Button { nav.error = nil; session.clearReply() } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }
            }.frame(maxWidth: 530)
            Spacer()
            composer.frame(maxWidth: 660).padding(.horizontal, 32).padding(.bottom, 20)
        }
        .onAppear { focused = true }
        .onChange(of: nav.focus) { _, _ in localTask?.cancel(); localResult = nil; focused = true }
        .onDisappear { stopDictation(); localTask?.cancel() }
        .confirmationDialog("Run this local command?", isPresented: Binding(
            get: { pendingQuery != nil }, set: { if !$0 { pendingQuery = nil } }
        ), presenting: pendingQuery) { command in
            Button("Run " + command.rawValue) { if query == command { runLocal(command) } }
            Button("Cancel", role: .cancel) {}
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notice in
            if (notice.object as? NSWindow)?.frameAutosaveName == "KumoroWindow" { stopDictation(); localTask?.cancel() }
        }
        .task { await refreshWindows() }
    }

    private func refreshWindows() async {
        windows = (try? await ScreenContextService.shared.windows()) ?? []
    }

    private var targetRow: some View {
        HStack(spacing: 16) {
            if session.isActive {
                Label(session.scope?.title ?? "Live session", systemImage: "waveform").lineLimit(1)
            } else {
                Button { nav.useScreen(KumoroApp.defaultScope()) } label: {
                    Label("This computer", systemImage: "laptopcomputer")
                }.foregroundStyle(!project && !windowSelected ? Color.primary : .secondary)
                Button { nav.chooseProject() } label: {
                    Label(project ? nav.project?.lastPathComponent ?? "Project" : "Choose project", systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle)
                }.foregroundStyle(project ? Color.primary : .secondary)
                Menu {
                    ForEach(windows) { w in
                        Button(w.label) { nav.useScreen(.window(w.id, app: w.appName, title: w.title)) }
                    }
                    Divider()
                    Button("Refresh windows") { Task { await refreshWindows() } }
                } label: {
                    Label(windowSelected ? nav.scope.title : "Window", systemImage: "macwindow").lineLimit(1).truncationMode(.tail)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: 174, alignment: .leading)
                .foregroundStyle(windowSelected ? Color.primary : .secondary)
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 16).frame(height: 37).padding(.bottom, 14)
        .background(Color.primary.opacity(0.046), in: RoundedRectangle(cornerRadius: 15))
        .padding(.horizontal, 8)
    }

    private var composer: some View {
        VStack(spacing: -14) {
            targetRow
            VStack(spacing: 11) {
                TextField(project ? "Ask about this project or describe a change" : nav.dictating ? "Listening…" : session.isActive ? "Steer or ask…" : "Ask Kumoro to do anything on your Mac", text: $nav.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...6)
                    .focused($focused).onSubmit { submit() }
                    .frame(minHeight: 30, alignment: .topLeading)
                    .padding(.horizontal, 5).padding(.top, 5)
                HStack(spacing: 10) {
                    Menu {
                        Button("Choose project…") { nav.chooseProject() }.disabled(session.isActive)
                        Button("Annotate screen") { Router.shared.showOverlay() }.disabled(session.isActive)
                        Divider()
                        Button("Rules and triggers") { KumoroApp.shared.openPreferences(.automations) }
                        Button("Session settings") { KumoroApp.shared.openPreferences(.general) }
                    } label: { Image(systemName: "plus").font(.system(size: 15)).frame(width: 22) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("More tools")
                    if let query {
                        Label("Local · " + query.rawValue, systemImage: "terminal")
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        if nav.submitting { ProgressView().controlSize(.small) }
                    } else if project {
                        projectControls
                    } else {
                        Menu {
                            ForEach(KumoroMode.allCases) { m in
                                Button { session.mode = m } label: { Label(m.title, systemImage: m.symbol) }
                            }
                        } label: {
                            Label(session.mode.title, systemImage: session.mode.symbol).lineLimit(1)
                        }
                        .menuStyle(.borderlessButton).fixedSize().foregroundStyle(.secondary)
                        .help("Auto: tutorials when you ask to learn something, drawing when you ask for a sketch or annotation, otherwise it does it for you.")
                        Menu {
                            ForEach(KumoroPermission.allCases) { p in
                                Button { session.permission = p } label: { Label(p.title, systemImage: p.symbol) }
                            }
                        } label: {
                            Label(session.permission.title, systemImage: session.permission.symbol).lineLimit(1)
                        }
                        .menuStyle(.borderlessButton).fixedSize().foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        modelMenu
                    }
                    if session.isActive {
                        Button { session.toggleMicrophone() } label: {
                            Image(systemName: session.voiceOn ? "mic.fill" : "mic.slash")
                        }.help(session.voiceOn ? "Mute" : "Turn on voice")
                        .accessibilityLabel(session.voiceOn ? "Mute Kumoro microphone" : "Reconnect Kumoro microphone")
                        Button { session.speakReplies.toggle() } label: {
                            Image(systemName: session.speakReplies ? "speaker.wave.2.fill" : "speaker.slash")
                        }
                        .help(session.speakReplies ? "Stop speaking replies (you can still talk to it)" : "Speak replies out loud")
                        .accessibilityLabel(session.speakReplies ? "Stop speaking replies" : "Speak replies")
                    } else {
                        Button { toggleDictation() } label: {
                            Image(systemName: nav.dictating ? "stop.circle.fill" : "mic")
                                .font(.system(size: 15)).foregroundStyle(nav.dictating ? Color.red : .primary).frame(width: 24, height: 27)
                        }.disabled(startingMic).help(nav.dictating ? "Finish dictating" : "Dictate into the composer")
                    }
                    if !project && !session.isActive && !goal.isEmpty {
                        Button { submit(live: true) } label: {
                            Image(systemName: "waveform").font(.system(size: 15, weight: .medium))
                                .frame(width: 25, height: 29).foregroundStyle(Color.accentColor)
                        }
                        .help("Send and keep listening").accessibilityLabel("Send and keep listening")
                        .disabled(startingMic)
                    }
                    actionButton
                }
                .buttonStyle(.plain).font(.system(size: 12))
            }
            .padding(12)
            .background(scheme == .dark ? Color(white: 0.164) : Color.white, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(Color.primary.opacity(focused ? 0.14 : 0.10), lineWidth: 0.8))
            .shadow(color: .black.opacity(scheme == .dark ? 0.18 : 0.075), radius: 15, y: 4)
        }
    }

    private var modelMenu: some View {
        Menu {
            Section("Codex · Headless") {
                ForEach(session.codexChoices) { model in
                    Button { session.useCodex(model.id) } label: {
                        if session.chosenEngine == .codex && session.codexModel == model.id {
                            Label(model.codexTitle, systemImage: "checkmark")
                        } else {
                            Text(model.codexTitle)
                        }
                    }
                }
                Picker("Reasoning", selection: $session.codexEffort) {
                    ForEach(KumoroCodexEffort.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.menu)
                Button(session.findingCodexModels ? "Loading Codex models…" : "Refresh Codex models") {
                    Task { await session.refreshCodexModels() }
                }
                .disabled(session.findingCodexModels)
            }
            Section("Claude Code") {
                ForEach(KumoroSpeed.allCases) { s in
                    Button(KumoroClaudeModels.title(s, versions: session.claudeVersions)) { session.useClaude(s.modelAlias) }
                }
                Menu("Exact version") {
                    ForEach(KumoroClaudeModels.exact, id: \.self) { id in
                        Button(KumoroClaudeModels.name(id)) { session.useClaude(id) }
                    }
                }
            }
            KumoroAPIModelMenu(session: session)
            Section("Apple (Siri's model)") {
                Button(KumoroAppleModel.problem.map { "Apple on-device · \($0)" } ?? "Apple on-device · free, offline") { session.useApple() }
                    .disabled(KumoroAppleModel.problem != nil)
            }
            Section("Open source, on this Mac") {
                ForEach(session.localModels) { m in
                    Button("\(m.id) · \(m.server)\(m.vision ? "" : " · text only")") { session.useLocal(m) }
                }
                if session.localModels.isEmpty {
                    Text(session.findingLocalModels ? "Looking…" : "None running (start LM Studio, Ollama or the Qwen runtime)")
                }
                Button("Find local models") { Task { await session.refreshLocalModels() } }
            }
        } label: {
            HStack(spacing: 3) {
                Text(session.modelLabel).lineLimit(1).truncationMode(.middle)
                if session.engineChosen && session.engine != .codex && session.engine != .api {
                    Text(session.usingLocal ? "Local" : session.speed.title).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .menuStyle(.borderlessButton).frame(maxWidth: 210, alignment: .trailing)
        .task { await session.refreshLocalModels() }
    }

    @ViewBuilder private var projectControls: some View {
        Menu {
            Button("Read only") { nav.edits = false }
            Button("Allow edits and configured commands") { nav.edits = true }
        } label: {
            Label(nav.edits ? "Allow edits" : "Read only", systemImage: nav.edits ? "pencil" : "lock")
        }.menuStyle(.borderlessButton).fixedSize()
        Spacer()
        Menu {
            ForEach(nav.agents) { agent in
                Button(agent.title) { nav.agent = agent }
            }
            Button("Set up coding agents…") { Router.shared.openSettings(.integrations) }
        } label: { Text(nav.selectedAgent?.title ?? "Choose coding agent") }
        .menuStyle(.borderlessButton).fixedSize()
    }

    private var actionButton: some View {
        let voice = !project && !session.isActive && goal.isEmpty
        return Button { submit() } label: {
            Image(systemName: voice ? "waveform" : "arrow.up")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(Color(red: 0.12, green: 0.41, blue: 0.91), in: Circle())
        }
        .help(voice ? "Start live voice" : query != nil ? "Run locally" : project ? "Send to coding agent" : "Send")
        .accessibilityLabel(voice ? "Start live voice" : query != nil ? "Run locally" : project ? "Send to coding agent" : "Send")
        .disabled((!voice && goal.isEmpty) || nav.submitting || startingMic || (project && query == nil && nav.accessWarning != nil))
        .keyboardShortcut(.return, modifiers: [.command])
    }

    private func submit(live: Bool = false) {
        guard !nav.submitting, !startingMic else { return }
        stopDictation()
        localResult = nil
        if !live, let query {
            if !project && session.permission == .observeOnly {
                nav.error = "Local commands are off in Watch and point only mode."
            } else if !project && session.permission == .askEveryTime {
                pendingQuery = query
            } else { runLocal(query) }
            return
        }
        if project { Task { await nav.submitProject() }; return }
        let prompt = goal
        if session.isActive {
            guard !prompt.isEmpty else { return }
            session.submit(prompt)
            nav.draft = ""
            KumoroApp.shared.window.close()
            return
        }
        if live || prompt.isEmpty {
            let scope = nav.scope
            withMicPermission {
                guard !session.isActive, nav.project == nil, goal == prompt, nav.scope == scope else { return }
                KumoroApp.shared.launch(goal: prompt.isEmpty ? nil : prompt, scope: scope, voice: true)
            }
        } else {
            KumoroApp.shared.launch(goal: prompt, scope: nav.scope, voice: false)
        }
    }

    private func runLocal(_ command: KumoroCommand) {
        guard !nav.submitting else { return }
        let folder = nav.project, request = nav.draft
        nav.error = nil
        nav.submitting = true
        session.clearReply()
        localTask = Task {
            defer { nav.submitting = false; localTask = nil }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let output = try await command.run(in: folder)
                guard !Task.isCancelled, folder == nav.project else { return }
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                localResult = ("\(command.rawValue) · \(ms) ms", output)
                if nav.draft == request { nav.draft = "" }
            } catch {
                if !Task.isCancelled { nav.error = error.localizedDescription }
            }
            focused = true
        }
    }

    private func withMicPermission(_ action: @escaping @MainActor () -> Void) {
        startingMic = true
        Task { @MainActor in
            defer { startingMic = false }
            let app = AppState.shared
            guard !app.speech.isRecording, !app.conversationActive, !app.meetingNotesActive, app.call == nil else {
                nav.error = "Finish the current voice or meeting session before using the microphone."
                return
            }
            for kind in KumoroVoice.permissions where app.permissions.state(kind) != .allowed {
                guard await app.permissions.ensure(kind) else {
                    nav.error = "Allow the requested microphone permissions to speak to Kumoro."
                    return
                }
            }
            guard nav.pane == .new, (KumoroApp.shared.window.isVisible || KumoroApp.shared.launcher.isVisible) else { return }
            nav.error = nil
            app.wakeWord.stop()
            action()
        }
    }

    private func toggleDictation() {
        if nav.dictating { stopDictation(); return }
        withMicPermission {
            let voice = KumoroVoice()
            let prefix = goal.isEmpty ? "" : goal + " "
            voice.onError = { message in stopDictation(); nav.error = message }
            voice.onPartial = { nav.draft = prefix + $0 }
            voice.onFinal = { text, _ in
                nav.draft = prefix + text
                stopDictation()
                focused = true
            }
            do {
                try voice.start()
                dictation = voice
                nav.dictating = true
            } catch { nav.error = error.localizedDescription }
        }
    }

    private func stopDictation() {
        dictation?.stop()
        dictation = nil
        nav.dictating = false
    }
}

struct KumoroRulesView: View {
    @Bindable var session: KumoroSession
    @State private var when = ""
    @State private var then = ""
    var body: some View {
        Form {
            Section {
                Text("Standing rules repeat an action when you say a phrase or snap your fingers. Rules can’t approve sensitive actions.")
                    .foregroundStyle(.secondary)
            }
            Section("Your rules") {
                if session.rules.isEmpty { Text("No rules yet").foregroundStyle(.tertiary) }
                ForEach(session.rules) { r in
                    HStack {
                        Toggle(isOn: Binding(get: { r.enabled }, set: { _ in session.toggleRule(r.id) })) { Text(r.title) }
                        Spacer()
                        Button(role: .destructive) { session.deleteRule(r.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }
            Section("Add a rule") {
                TextField("When I… (a phrase, or “snap”)", text: $when)
                TextField("Then… (“open Mail”)", text: $then)
                Button("Add") {
                    session.rules.append(KumoroRule(when: when.lowercased().contains("snap") ? "snap" : when, then: then))
                    when = ""; then = ""
                }
                .disabled(when.trimmingCharacters(in: .whitespaces).isEmpty || then.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .formStyle(.grouped)
    }
}

struct KumoroActivityView: View {
    @Bindable var session: KumoroSession
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("This session's activity is kept in memory only and cleared when you quit.").font(.callout).foregroundStyle(.secondary)
                .padding(16)
            if session.log.isEmpty {
                ContentUnavailableView("No activity yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Your instructions, Kumoro’s replies and actions will appear here during a session."))
            } else {
                history
            }
        }
    }

    private var history: some View {
        List(session.log.reversed()) { line in
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol(line.kind)).foregroundStyle(color(line.kind)).frame(width: 16)
                Text(line.text).textSelection(.enabled)
                Spacer()
                Text(line.at, style: .time).font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
    private func symbol(_ k: KumoroLogLine.Kind) -> String {
        switch k {
        case .user: "person.fill"
        case .say: "sparkles"
        case .step: "cursorarrow.click"
        case .result: "checkmark"
        case .reply: "text.bubble"
        case .warning: "exclamationmark.triangle"
        }
    }
    private func color(_ k: KumoroLogLine.Kind) -> Color {
        switch k {
        case .warning: .orange
        case .user: .blue
        default: .secondary
        }
    }
}

struct KumoroUsageView: View {
    @Bindable var session: KumoroSession
    var body: some View {
        Form {
            Section("Today") {
                LabeledContent("Listening", value: Self.minutes(session.usage.listeningSeconds))
                LabeledContent("Acting", value: Self.minutes(session.usage.actingSeconds))
                LabeledContent("Model calls", value: "\(session.usage.calls)")
            }
            Section("This session") {
                LabeledContent("Model calls", value: session.callCap > 0 ? "\(session.callsThisSession) of \(session.callCap)" : "\(session.callsThisSession)")
                Toggle("Limit model calls per session", isOn: Binding(get: { session.callCap > 0 },
                                                                      set: { session.callCap = $0 ? 200 : 0 }))
                if session.callCap > 0 {
                    Stepper("Stop after \(session.callCap) calls", value: $session.callCap, in: 10...2000, step: 10)
                }
            }
            Section("Task results (all time)") {
                let m = session.metrics
                LabeledContent("Tasks", value: "\(m.tasks)")
                LabeledContent("Verified complete", value: m.tasks == 0 ? "–" : "\(m.verified) (\(Int(m.verifiedRate * 100))%)")
                LabeledContent("Finished without a model", value: "\(m.localOnly)")
                LabeledContent("Replayed from memory", value: "\(m.replayed)")
                LabeledContent("Actions", value: "\(m.localActions) local · \(m.modelActions) from a model")
                LabeledContent("Model calls", value: "\(m.modelCalls)")
                LabeledContent("Time to first action", value: m.firstActionCount == 0 ? "–" : String(format: "%.2f s average", m.meanFirstAction))
                LabeledContent("Task time", value: m.tasks == 0 ? "–" : String(format: "%.1f s average", m.meanTask))
                LabeledContent("Failed steps", value: "\(m.failedSteps)")
                LabeledContent("Stopped on a focus change", value: "\(m.staleStops)")
            }
            Section {
                Text("Each request to Codex or Claude counts toward your account’s usage limits. Kumoro applies the session limit when you use a cloud model. On-device models can keep running past the limit.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
    static func minutes(_ s: Double) -> String {
        s < 60 ? "\(Int(s)) s" : String(format: "%d min", Int(s / 60))
    }
}

extension Color {
    /// "#RRGGBB", as the overlay colours are saved.
    var hexRGB: String {
        let n = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X", Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255))
    }
}
