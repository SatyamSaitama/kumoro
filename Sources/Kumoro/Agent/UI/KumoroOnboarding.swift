import AppKit
import SwiftUI

/// First launch, in six short steps: your name, your voice, your AI, how you like it, the Mac permissions, and go. The
/// permissions come last because Screen Recording makes macOS reopen the app: by then there is nothing left to redo.
/// Every step can be passed over, and nothing here runs a task by itself.
enum KumoroOnboardingStep: Int, CaseIterable, Identifiable {
    case hello = 0, voice, brain, yours, permissions, ready
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .hello: "Welcome to Kumoro"
        case .voice: "Talk to it"
        case .brain: "Choose its brain"
        case .permissions: "Let it see and click"
        case .yours: "Make it yours"
        case .ready: "You’re all set"
        }
    }
    var subtitle: String {
        switch self {
        case .hello: "It sees your screen, does things for you, and shows you how."
        case .voice: "Say what you want instead of typing it."
        case .brain: "Bring your own key, use a plan you already have, or run a free model on this Mac."
        case .permissions: "The last step. Press Allow and Kumoro shows you what to do."
        case .yours: "Everything here can be changed later in Settings."
        case .ready: "Kumoro stays out of your way until you call it."
        }
    }
}

struct KumoroOnboardingView: View {
    static let size = CGSize(width: 680, height: 620)

    @Bindable var session: KumoroSession
    @Bindable private var app = AppState.shared
    private let store = KumoroOnboardingStore()
    @AppStorage(KumoroUserName.key) private var name = ""
    @State private var step: KumoroOnboardingStep
    /// When Continue was last pressed: the cursor resting there taps along.
    @State private var tappedAt = 0.0
    @State private var arrived = Date.timeIntervalSinceReferenceDate
    @State private var introOver = false
    /// Parakeet was being installed while this was open, so say when it's done.
    @State private var sawInstall = false
    @State private var wantsVoice = true
    /// Ticked for you, and only true once you press Continue here. What you chose before macOS reopens the app is kept.
    @State private var wantsSight = UserDefaults.standard.object(forKey: "kumoro.pictures") as? Bool ?? true
    /// The window keeps this view when it closes; nothing should move meanwhile.
    @State private var closed = false
    @FocusState private var nameFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let resumes: Bool
    /// Called at the end: true to be greeted and shown around, false when setup was skipped.
    var onFinish: (Bool) -> Void

    /// `start` shows one step as it is, for previews.
    init(session: KumoroSession, start: KumoroOnboardingStep? = nil, onFinish: @escaping (Bool) -> Void) {
        self.session = session
        self.onFinish = onFinish
        resumes = start == nil
        _step = State(initialValue: start ?? .hello)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 5) {
                if step != .hello {
                    Text(step == .ready && !missing.isEmpty ? "Almost there" : step.title).font(.system(size: 24, weight: .semibold)).tracking(-0.3)
                    Text(step.subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Group {
                    switch step {
                    case .hello: helloStep
                    case .voice: voiceStep
                    case .brain: KumoroConnectChoices(session: session).padding(.top, 10)
                    case .permissions: permissionsStep
                    case .yours: yoursStep
                    case .ready: readyStep
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 40).padding(.top, 14)
            Divider().opacity(0.35)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlayPreferenceValue(KumoroSetupTargets.self) { anchors in
            GeometryReader { geo in
                KumoroSetupPointer(target: pointsAt, spot: pointsAt.flatMap { anchors[$0] }.map { geo[$0] },
                                    orb: step == .hello ? Self.helloOrb : CGPoint(x: 48, y: 34), tappedAt: tappedAt, paused: closed)
                KumoroSetupNote(shown: step == .brain && !session.engineChosen && anchors[.brains] != nil && !closed)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .onAppear {
            KumoroAPIAccount.shared.refresh(session.apiChoice)
            guard resumes else { return }
            if case .inProgress(let saved) = store.status, let restored = KumoroOnboardingStep(rawValue: saved) {
                app.permissions.refresh()
                // Back from the restart macOS asked for, with nothing left to allow: go on, don't ask again.
                step = restored == .permissions && missing.isEmpty ? .ready : restored
            } else { store.recordStep(step.rawValue) }
        }
        .onChange(of: session.installingParakeet, initial: true) { _, on in if on { sawInstall = true } }
        .onChange(of: step) { _, next in if resumes { store.recordStep(next.rawValue) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in app.permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { if Self.isOurs($0) { closed = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard closed, Self.isOurs(note) else { return }
            closed = false
            // Opened again after finishing: from the start.
            if case .inProgress = store.status { return }
            step = .hello
            replayIntro()
        }
        .task(id: step) {
            // Only for someone who already uses Codex: looking at the choices must not start anything.
            guard step == .brain, session.chosenEngine == .codex else { return }
            await session.refreshCodexModels()
        }
    }

    // MARK: Frame

    private var header: some View {
        HStack(spacing: 10) {
            if step != .hello {
                KumoroOrb(phase: .ready, size: 34, arrowAway: pointsAt != nil).frame(width: 40, height: 40)
                if let hi = KumoroUserName.greeting(name) {
                    Text(hi).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
            }
            Spacer()
            HStack(spacing: 5) {
                ForEach(KumoroOnboardingStep.allCases) { item in
                    Capsule().fill(item.rawValue <= step.rawValue ? Color.accentColor : Color.primary.opacity(0.12))
                        .frame(width: item == step ? 26 : 12, height: 4)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step.rawValue + 1) of \(KumoroOnboardingStep.allCases.count)")
        }
        .frame(height: 44).padding(.horizontal, 28).padding(.top, 12)
    }

    private var footer: some View {
        HStack {
            Button(step == .hello ? "Skip setup" : "Back") {
                if step == .hello { store.markSkipped(at: step.rawValue); onFinish(false) } else { go(-1) }
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).focusEffectDisabled()
            Spacer()
            if session.installingParakeet, step != .voice {
                ProgressView(value: session.parakeetPart).progressViewStyle(.linear).frame(width: 90)
                Text("Installing the voice \(Int(session.parakeetPart * 100))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            } else if sawInstall, session.transcription == "parakeet", step != .voice {
                Label("Voice is ready", systemImage: "checkmark.circle.fill").font(.caption.weight(.medium)).foregroundStyle(.green)
                Spacer()
            }
            Button(step == .ready ? "Start using Kumoro" : "Continue") {
                if step == .ready { KumoroPermissionGuide.shared.close(); store.markCompleted(); onFinish(true) } else { go(1) }
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .setupTarget(.next)
            // Return in a field is for that field: it must not also skip a step.
            .keyboardShortcut(nameFocused || step == .brain ? nil : .defaultAction)
        }
        .padding(.horizontal, 28).padding(.vertical, 14)
    }

    private func go(_ by: Int) {
        name = KumoroUserName.clean(name)
        if step == .voice, by > 0, wantsVoice, !session.installingParakeet {
            app.settings.vibeVoice = KumoroSpeakingVoice.current(app.settings.vibeVoice).id
            if installed { session.useParakeet(); app.settings.ttsEngine = .local } else { session.installParakeet() }
        }
        if step == .permissions, by > 0 { session.sendPictures = wantsSight }
        guard let next = KumoroOnboardingStep(rawValue: step.rawValue + by) else { return }
        withAnimation(reduced ? nil : .easeInOut(duration: 0.2)) { step = next }
        if by > 0 { tappedAt = Date.timeIntervalSinceReferenceDate }
    }

    /// The one thing to press next. Nil keeps the cursor in the orb: choosing an AI is yours, not something to be steered to.
    private var pointsAt: KumoroSetupTarget? {
        guard !reduced, resumes else { return nil }
        switch step {
        case .hello: return introOver ? .next : nil
        case .brain: return session.engineChosen ? .next : nil
        case .permissions: return asked.first { app.permissions.state($0) != .allowed }.map { .permission($0) } ?? .next
        case .voice, .yours, .ready: return .next
        }
    }

    private func replayIntro() {
        introOver = false
        arrived = Date.timeIntervalSinceReferenceDate
    }

    private static func isOurs(_ note: Notification) -> Bool {
        (note.object as? NSWindow)?.frameAutosaveName == "KumoroOnboardingWindow"
    }

    // MARK: 1 Hello

    static let introStage = CGSize(width: 600, height: 230)
    /// The big orb's middle, in the window.
    static let helloOrb = CGPoint(x: size.width / 2, y: 70 + intro.home.y)
    /// In from the side, twice around, and home into the orb.
    static let intro = KumoroTour(from: CGPoint(x: -30, y: 190), home: CGPoint(x: 300, y: 118),
                                   stops: [.init(point: CGPoint(x: 150, y: 52), at: 0.3), .init(point: CGPoint(x: 470, y: 66), at: 0.95),
                                           .init(point: CGPoint(x: 430, y: 192), at: 1.6), .init(point: CGPoint(x: 168, y: 176), at: 2.2)],
                                   back: 2.85, speed: 0.6)

    private var helloStep: some View {
        VStack(spacing: 14) {
            let still = reduced || !resumes || introOver
            TimelineView(.animation(paused: still || closed)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate - arrived
                let flying = still ? nil : Self.intro.flight(t)
                let home = still || (t > Self.intro.back && flying == nil)
                ZStack(alignment: .topLeading) {
                    KumoroOrb(phase: home ? .listening : .ready, level: home ? 0.35 : 0, size: 104, arrowAway: !home || pointsAt != nil)
                        .position(Self.intro.home)
                    if let flying {
                        KumoroCursorArt(flight: flying.flight, now: t, settled: flying.settled, bounds: CGRect(origin: .zero, size: Self.introStage))
                    }
                }
            }
            .frame(width: Self.introStage.width, height: Self.introStage.height)
            .contentShape(Rectangle())
            .onTapGesture { replayIntro() }
            .task(id: arrived) { try? await Task.sleep(for: .seconds(Self.intro.back + 1.2)); if !Task.isCancelled { introOver = true } }
            .accessibilityHidden(true)
            Text(KumoroUserName.greeting(name) ?? step.title).font(.system(size: 30, weight: .semibold)).tracking(-0.5).lineLimit(1)
            Text(step.subtitle).font(.callout).foregroundStyle(.secondary)
            TextField("What should I call you?", text: $name)
                .textFieldStyle(.plain).font(.system(size: 16)).multilineTextAlignment(.center).focused($nameFocused)
                .padding(.vertical, 10).frame(width: 280)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .overlay(Capsule().strokeBorder(nameFocused ? Color.accentColor.opacity(0.6) : .clear))
                .accessibilityLabel("Your name")
                .onSubmit { go(1) }
            Text("Optional. It stays on this Mac.").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .onAppear { if resumes { nameFocused = true } }
    }

    // MARK: 2 Voice

    private var installed: Bool { KumoroParakeet.ready && KumoroParakeet.speaks }

    private var voiceStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    if installed { Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green) }
                    else { Toggle("Install the natural voice", isOn: $wantsVoice).labelsHidden().toggleStyle(.checkbox).controlSize(.large) }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(installed ? "Natural voice is already installed" : "Install the natural voice").font(.callout.weight(.semibold))
                            Text("Recommended").font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        Text("Parakeet to understand you, Kokoro to speak. Both run on this Mac. About 3.3 GB, once.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Voice", selection: Binding(get: { KumoroSpeakingVoice.current(app.settings.vibeVoice).id }, set: { app.settings.vibeVoice = $0 })) {
                        ForEach(KumoroSpeakingVoice.all) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize().disabled(!wantsVoice && !installed)
                }
                if session.installingParakeet {
                    HStack(spacing: 8) {
                        ProgressView(value: session.parakeetPart).progressViewStyle(.linear)
                        Text("\(Int(session.parakeetPart * 100))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            .padding(16).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            Label(session.parakeetStatus != nil && !session.installingParakeet ? session.parakeetStatus!
                      : "No need to wait. Press Continue and it installs in the background. Apple’s voice works until then.",
                  systemImage: session.parakeetStatus != nil && !session.installingParakeet ? "exclamationmark.triangle" : "arrow.down.circle")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider().opacity(0.4)
            Toggle(isOn: $session.speakReplies) {
                Text("Speak replies aloud (beta)")
                Text("Off for now: replies appear in a bubble. You can always turn this on in Settings.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 16)
        .onChange(of: wantsVoice) { _, on in if !on, session.installingParakeet { session.useAppleSpeech() } }
    }

    // MARK: 5 Permissions

    /// Screen Recording last: it is the one that makes macOS reopen the app.
    private var asked: [PermissionKind] { [.accessibility, .microphone, .speechRecognition, .screenRecording] }
    private var missing: [PermissionKind] { [PermissionKind.accessibility, .screenRecording].filter { app.permissions.state($0) != .allowed } }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                ForEach(asked) { kind in
                    if kind != asked.first { Divider().opacity(0.4) }
                    switch kind {
                    case .accessibility: permission(kind, "Click and type for you", "Needed to use apps on your behalf.")
                    case .microphone: permission(kind, "Hear you", "Only while you talk to it. You can always type instead.")
                    case .speechRecognition: permission(kind, "Turn speech into text", "Used until the natural voice is ready, and as a backup.")
                    case .screenRecording, .systemAudio: permission(kind, "See your screen", "Needed to know where things are, and to explain them.")
                    }
                }
            }
            .padding(.horizontal, 14).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            Toggle(isOn: $wantsSight) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let your AI see pictures of the screen").font(.callout.weight(.medium))
                    Text((session.usingLocal || session.engine == .apple ? "They stay on this Mac." : "When a request needs it, a screenshot goes to the AI you chose.")
                         + " Without them it only gets text and buttons, so photos, videos and charts are invisible to it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox).padding(.horizontal, 14).padding(.vertical, 4)
            .onChange(of: wantsSight) { _, on in session.sendPictures = on }
            Text("After “See your screen”, macOS asks to quit and reopen Kumoro. Say yes: it comes back right here and finishes.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("What it reads, and what leaves this Mac") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(KumoroPermissionDisclosure.list(engine: session.engine, localOnly: !session.engineChosen).filter { $0.tier != .typedLocal }) { info in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.title).font(.caption.weight(.semibold))
                            Text("\(info.whatIsRead). \(info.whatLeavesMac).").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
            .font(.callout)
        }
        .padding(.top, 14)
        .onAppear { app.permissions.refresh() }
        // Switched on in System Settings: come back by itself, a moment after the guide's tick.
        .onChange(of: asked.filter { app.permissions.state($0) == .allowed }) { before, now in
            guard now.count > before.count else { return }
            Task { try? await Task.sleep(for: .seconds(1.2)); KumoroApp.shared.bringSetupForward() }
        }
    }

    private func permission(_ kind: PermissionKind, _ title: String, _ detail: String) -> some View {
        let state = app.permissions.state(kind)
        return HStack(spacing: 12) {
            Image(systemName: kind.symbol).font(.system(size: 16)).foregroundStyle(Color.accentColor).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if state == .allowed {
                Label("Allowed", systemImage: "checkmark.circle.fill").font(.callout.weight(.medium)).foregroundStyle(.green)
            } else {
                // macOS can't tell a running app that its screen was switched on: a fresh start finds out.
                if kind == .screenRecording, state == .needsRecheck { Button("It’s on. Reopen") { KumoroPermissionGuide.reopen() } }
                Button(state == .notRequested ? "Allow" : "Open Settings") { Task { await app.permissions.allowDuringSetup(kind) } }
                    .setupTarget(.permission(kind))
            }
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
    }

    // MARK: 4 Yours

    private var yoursStep: some View {
        Form {
            Section("How careful it is") {
                Picker("Before it acts", selection: $session.permission) {
                    ForEach(KumoroPermission.allCases) { Text($0.title).tag($0) }
                }
                Picker("When you use the mouse", selection: $session.resumeAfterInput) {
                    ForEach(KumoroUserHold.choices, id: \.self) { Text(KumoroUserHold.title($0)).tag($0) }
                }
            }
            Section("Look and feel") {
                LabeledContent("Pen color") {
                    HStack(spacing: 8) {
                        ForEach(Palette.cursor.indices, id: \.self) { i in
                            Button { app.settings.cursorColor = i } label: {
                                Circle().fill(Palette.cursor[i].color).frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(.primary.opacity(app.settings.cursorColor == i ? 0.9 : 0), lineWidth: 2).padding(-3))
                            }
                            .buttonStyle(.plain).accessibilityLabel(Palette.cursor[i].name)
                            .accessibilityAddTraits(app.settings.cursorColor == i ? .isSelected : [])
                        }
                    }
                }
                LabeledContent("Kumoro’s cursor speed") {
                    Slider(value: $session.mouseSpeed, in: 0.3...4).frame(width: 190).accessibilityLabel("Kumoro’s cursor speed")
                }
                Toggle("Read lessons aloud", isOn: $session.speakLessons)
                Toggle("Play small sounds", isOn: $app.settings.uiSounds)
                Toggle("Open at login", isOn: $app.settings.launchAtLogin)
                Toggle("Keep it in the Dock", isOn: $app.settings.showInDock)
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).padding(.horizontal, -20).padding(.top, -8)
    }

    // MARK: 6 Ready

    private var readyStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                shortcut("⌥Space", "Start listening from any app, or stop")
                shortcut("⌃⌥", "Hold and circle something to ask about it")
                shortcut("Esc", "Stop and clear the screen. Press twice to close Kumoro")
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            Label(session.installingParakeet ? "Uses Apple’s voice until the natural one is installed (\(Int(session.parakeetPart * 100))%)"
                                             : session.transcription == "parakeet" ? "Natural voice is on" : "Uses Apple’s voice",
                  systemImage: session.installingParakeet ? "arrow.down.circle" : "checkmark.circle.fill").monospacedDigit()
            Toggle(isOn: $session.wakeEnabled) {
                Text("Start listening when I say “Hey Kumo”")
                Text("Hands-free. Your Mac listens for the word itself, and nothing is recorded.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Label(brainReady ? "Its brain: \(session.modelLabel)" : "No AI chosen yet. Quick answers and opening apps still work.",
                      systemImage: brainReady ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(brainReady ? Color.primary : .orange)
                if !brainReady { Button("Choose") { go(KumoroOnboardingStep.brain.rawValue - step.rawValue) }.controlSize(.small) }
            }
            if !missing.isEmpty {
                HStack {
                    Label("Still needed to act on your screen: \(missing.map(\.title).joined(separator: ", "))", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    Button("Allow") { go(KumoroOnboardingStep.permissions.rawValue - step.rawValue) }.controlSize(.small)
                }
            }
            Text("Find this guide again in Settings → About.").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.top, 16)
    }

    private var brainReady: Bool {
        guard session.engineChosen else { return false }
        return switch session.engine {
        case .api: KumoroAPIAccount.shared.hasKey(session.apiChoice) == true
        case .claude: ClaudeCodeRunner.cli != nil
        case .codex: CodexRunner.cli != nil
        case .local: session.localModel != nil
        case .apple: KumoroAppleModel.problem == nil
        }
    }

    private func shortcut(_ key: String, _ label: String) -> some View {
        HStack(spacing: 14) {
            Text(key).font(.system(size: 13, weight: .semibold, design: .rounded)).frame(width: 76).padding(.vertical, 5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            Text(label).font(.callout)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The cursor that shows what to press

enum KumoroSetupTarget: Hashable {
    case next, permission(PermissionKind)
    /// The AI choices, while none is open.
    case brains
}

struct KumoroSetupTargets: PreferenceKey {
    static let defaultValue: [KumoroSetupTarget: Anchor<CGRect>] = [:]
    static func reduce(value: inout [KumoroSetupTarget: Anchor<CGRect>], nextValue: () -> [KumoroSetupTarget: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func setupTarget(_ target: KumoroSetupTarget) -> some View {
        anchorPreference(key: KumoroSetupTargets.self, value: .bounds) { [target: $0] }
    }
}

/// "Pick your model" in chalk, floating beside the window's top right corner, with a curly arrow back to the choices. It
/// goes once a card is opened, and moves with the window.
private struct KumoroSetupNote: NSViewRepresentable {
    let shown: Bool

    @MainActor final class Holder {
        private var panel: NSPanel?

        func set(_ on: Bool, beside window: NSWindow?) {
            guard on, let window, window.isVisible else {
                if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil) }
                panel = nil
                return
            }
            guard panel == nil else { return }
            let size = KumoroSetupPencil.size
            // Room for it on the right, on a small screen or when the window was left at the edge.
            if let screen = window.screen?.visibleFrame, window.frame.maxX + size.width > screen.maxX {
                window.setFrameOrigin(NSPoint(x: max(screen.minX, screen.maxX - size.width - window.frame.width), y: window.frame.minY))
            }
            let p = NSPanel(contentRect: NSRect(x: window.frame.maxX, y: window.frame.maxY - 26 - size.height, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.isReleasedWhenClosed = false
            KumoroCaptureVisibility.manage(p)
            p.contentView = NSHostingView(rootView: KumoroSetupPencil())
            window.addChildWindow(p, ordered: .above)
            panel = p
        }
    }

    func makeCoordinator() -> Holder { Holder() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let holder = context.coordinator, shown = shown
        // The view joins its window only after this pass.
        Task { @MainActor [weak view] in holder.set(shown, beside: view?.window) }
    }
    static func dismantleNSView(_ view: NSView, coordinator: Holder) { coordinator.set(false, beside: nil) }
}

private struct KumoroSetupPencil: View {
    /// Wide enough for the words: a pen never lets one run past six tenths of its page.
    static let size = CGSize(width: 340, height: 330)
    /// Down from the words, once round itself, and in at the window's edge beside the choices.
    static let arrow = """
    <svg viewBox="0 0 340 330">
    <path d="M150 66 C 212 80 226 138 184 146 C 146 152 142 110 176 108 C 240 106 232 236 16 246" fill="none" stroke="#ffffff" stroke-width="3.5"/>
    <path d="M38 228 L 14 246 L 42 260" fill="none" stroke="#ffffff" stroke-width="3.5"/>
    </svg>
    """
    @State private var start = Date.distantFuture
    @State private var shapes: [DrawShape] = []

    var body: some View {
        DrawingLayer(shapes: shapes, viewBox: CGRect(origin: .zero, size: Self.size), start: start, size: Self.size, style: .chalk, paper: .chalkboard)
            .frame(width: Self.size.width, height: Self.size.height)
            // It lies on whatever is behind the window, so it brings its own contrast.
            .shadow(color: .black.opacity(0.9), radius: 1.5).shadow(color: .black.opacity(0.65), radius: 6)
            .accessibilityHidden(true)
            .task {
                try? await Task.sleep(for: .seconds(0.4))
                guard !Task.isCancelled else { return }
                var words = DrawShape(path: Path(), stroke: nil, width: 0, fill: .white, text: "Pick your model",
                                      textPoint: CGPoint(x: 126, y: 50), fontSize: 34, anchor: 1, length: 240)
                words.bare = true
                shapes = [words] + KumoroInkBuilder.sketch(Self.arrow, frame: CGRect(origin: .zero, size: Self.size), pictureSize: Self.size, color: .white)
                start = Date()
            }
    }
}

/// Kumoro's cursor in the setup window: out of the orb once, then resting on the button to press next. It taps when you
/// do and glides only when the next button is somewhere else, so it never comes from nowhere.
private struct KumoroSetupPointer: View {
    let target: KumoroSetupTarget?
    let spot: CGRect?
    let orb: CGPoint
    let tappedAt: Double
    let paused: Bool
    @State private var from: CGPoint?
    @State private var last: CGPoint?
    @State private var began = 0.0
    @State private var home = true

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1 / 60, paused: paused || (target == nil && home))) { ctx in
                let now = ctx.date.timeIntervalSinceReferenceDate
                let end = target == nil ? orb : spot.map(Self.tip)
                if let from, let end {
                    let flight = KumoroFlight(start: from, end: end, began: began, returning: target == nil, launchFraction: home ? 0 : 1, speed: 0.5)
                    let settled = flight.progress(now) >= 1
                    if !(settled && target == nil) {
                        let tap = min(1, max(0, (now - tappedAt) / 0.45))
                        if settled, tap < 1 {
                            Circle().strokeBorder(Color.accentColor.opacity(0.8 * (1 - tap)), lineWidth: 2)
                                .frame(width: 14 + 34 * tap, height: 14 + 34 * tap).position(end)
                        }
                        KumoroCursorArt(flight: flight, now: now, settled: settled, bounds: CGRect(origin: .zero, size: geo.size))
                    }
                }
            }
        }
        .onAppear { if target != nil { move(nil) } }
        .onChange(of: spot) { _, now in if let now { last = Self.tip(now) } }
        .onChange(of: target) { before, _ in move(before) }
    }

    private func move(_ before: KumoroSetupTarget?) {
        home = before == nil
        from = before == nil ? orb : last ?? orb
        began = Date.timeIntervalSinceReferenceDate + (before == nil ? 0.35 : 0)
        if let spot { last = Self.tip(spot) }
        guard target == nil else { return }
        home = false
        Task { try? await Task.sleep(for: .seconds(1.2)); if target == nil { home = true } }
    }

    /// Just inside the right end, so the words stay readable.
    private static func tip(_ r: CGRect) -> CGPoint { CGPoint(x: r.maxX - 10, y: r.midY + 5) }
}
