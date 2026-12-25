import AppKit
import SwiftUI

/// Lightweight controller state connecting AppKit key events to the SwiftUI Launcher view.
@MainActor @Observable
final class KumoroLauncherState {
    var contextMode: KumoroContextMode = .thisMac
    var apps: [KumoroAppEntry] = []
    var files: [KumoroFileEntry] = []
    var windows: [WindowChoice] = []
    var selectedIndex = 0
    var browsingCommands = false
    var showHistory = false
    var historyQuery = ""
    var inlineMath: (expression: String, answer: String)?
    var circleTask: Task<Void, Never>?
    var circlePlanner: KumoroPlanning?
    var circleURL: URL?

    var selection: KumoroSelection?
    var circleVoice: KumoroVoice?
    var circleTimeout: Task<Void, Never>?

    func stopCircleVoice() {
        circleTimeout?.cancel()
        circleTimeout = nil
        if let mic = circleVoice {
            if mic.running { UISound.listenEnd.play() }
            mic.stop()
            circleVoice = nil
        }
    }

    func cancelCircle() {
        if let selection {
            selection.capture.cancel()
            KumoroSession.shared.circleQuestion = nil
        }
        selection = nil
        stopCircleVoice()
        cancelAnswer()
    }

    func cancelAnswer() {
        circleTask?.cancel()
        circleTask = nil
        circlePlanner?.cancel()
        circlePlanner = nil
        circleURL = nil
    }

    var localResult: (title: String, output: String)? {
        willSet { if newValue?.title != KumoroLookup.title { cancelCircle() } }
    }
    var pendingLocalCommand: KumoroCommand?
    var focusTick = 0

    /// Leave the draft and its attachments available for the next invocation.
    func resetForDismissal() {
        showHistory = false
        browsingCommands = false
        localResult = nil
        inlineMath = nil
        pendingLocalCommand = nil
        selectedIndex = 0
    }

    /// Handles commands fired from the Launcher's local keyboard monitor.
    var onMoveSelection: ((Int) -> Void)?
    var onSubmitSelection: (() -> Void)?
    var onSecondarySubmit: (() -> Void)?
    var onAutocomplete: (() -> Void)?
    var onQuickSelect: ((Int) -> Void)?
    var onToggleCommands: (() -> Void)?
    var onToggleHistory: (() -> Void)?
    var onOpenPrefs: (() -> Void)?
    var onOpenLibrary: (() -> Void)?
    var onChooseProject: (() -> Void)?
}

/// Floating, draggable, Spotlight-style NSPanel that acts as Kumoro's primary entry point.
@MainActor
final class KumoroLauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Ensures AppKit treats non-control areas of the borderless SwiftUI Launcher as draggable window background.
@MainActor
private final class KumoroLauncherHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
}

/// Transparent AppKit drag surface that initiates a native window drag without stealing clicks from controls above it.
private struct KumoroWindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

@MainActor
final class KumoroLauncherController: NSObject, NSWindowDelegate {
    static let width: CGFloat = 660
    /// Horizontal center, vertically positioned in the upper-center (28% down from top of visibleFrame, Spotlight/Safari style).
    static let defaultCenterFromTopFraction: CGFloat = 0.28

    static func centeredOrigin(visibleFrame vf: NSRect, width: CGFloat, height: CGFloat) -> CGPoint {
        let centerY = vf.maxY - vf.height * defaultCenterFromTopFraction
        return CGPoint(
            x: round(vf.midX - width / 2),
            y: round(centerY - height / 2)
        )
    }

    let state = KumoroLauncherState()
    private var panel: KumoroLauncherPanel?
    private var keyMonitor: Any?
    private var globalEscapeMonitor: Any?
    private var previousApp: NSRunningApplication?
    private var userMovedFrame = false
    private var customTopLeft: CGPoint?
    private var lastHeight: CGFloat = 142
    private var appsTask: Task<Void, Never>?
    private var focusGeneration: UInt64 = 0
    private var userSwitchedAway = false
    var onClose: (() -> Void)?

    var isVisible: Bool { panel?.isVisible == true }
    var isKeyWindow: Bool { panel?.isKeyWindow == true }
    var capturedPreviousApp: NSRunningApplication? { previousApp }

    func show() {
        if !isVisible {
            let front = NSWorkspace.shared.frontmostApplication
            if let front, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApp = front
            }
        }
        syncContextFromNav()
        ensurePanel()
        installKeyMonitor()
        positionPanel(height: lastHeight, preserveTop: userMovedFrame)
        focusGeneration &+= 1
        userSwitchedAway = false
        let token = focusGeneration
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        focusInputNow(token: token)
        DispatchQueue.main.async { [weak self] in
            self?.focusInputNow(token: token)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, self.isVisible, !self.userSwitchedAway, self.focusGeneration == token else { return }
            self.focusInputNow(token: token)
        }
        refreshAppsAsync()
        refreshWindowsAsync()
    }

    /// Reliably moves keyboard focus into the Launcher's text field on borderless NSPanel activation.
    /// Deferred retries pass `token` so dismissed or app-switched interactions never steal focus back.
    func focusInputNow(token: UInt64? = nil) {
        if let token, token != focusGeneration || userSwitchedAway { return }
        guard let panel, panel.isVisible else { return }
        if !panel.isKeyWindow { panel.makeKey() }
        state.focusTick += 1
        guard !state.showHistory, let content = panel.contentView else { return }
        if let field = Self.findFirstTextInput(in: content) {
            let delegateMatches = (panel.firstResponder as? NSTextView)?.delegate as AnyObject === field
            if panel.firstResponder !== field && !delegateMatches {
                panel.makeFirstResponder(field)
            }
        }
    }

    private static func findFirstTextInput(in root: NSView) -> NSView? {
        if let tv = root as? NSTextView, tv.isEditable { return tv }
        if let tf = root as? NSTextField, tf.isEditable { return tf }
        for sub in root.subviews {
            if let found = findFirstTextInput(in: sub) { return found }
        }
        return nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        let token = focusGeneration
        userSwitchedAway = false
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, !self.userSwitchedAway, self.focusGeneration == token,
                  !self.state.showHistory, let panel = self.panel, let content = panel.contentView else { return }
            if let field = Self.findFirstTextInput(in: content), panel.firstResponder == nil || panel.firstResponder === panel {
                panel.makeFirstResponder(field)
            }
            self.state.focusTick += 1
        }
    }

    /// Closes the Launcher, optionally restoring focus to the app the user was working in.
    func close(restoreFocus: Bool = false) {
        focusGeneration &+= 1
        userSwitchedAway = false
        removeKeyMonitor()
        let appToRestore = restoreFocus ? previousApp : nil
        if state.localResult?.title == KumoroLookup.title { state.localResult = nil }
        onClose?()
        panel?.orderOut(nil)
        if let appToRestore, !appToRestore.isTerminated {
            appToRestore.activate()
        }
    }

    func resetPosition() {
        userMovedFrame = false
        customTopLeft = nil
        if isVisible {
            positionPanel(height: lastHeight, preserveTop: false)
        }
    }

    func takePreviousApp() -> NSRunningApplication? {
        let app = previousApp
        previousApp = nil
        return app
    }

    func syncContextFromNav() {
        let nav = KumoroNav.shared
        if let project = nav.project {
            state.contextMode = .project(project)
        } else if case .window(let id, let app, let title) = nav.scope {
            state.contextMode = .window(id, app: app, title: title)
        } else {
            state.contextMode = .thisMac
        }
    }

    private func ensurePanel() {
        if panel != nil { return }
        let rect = NSRect(x: 0, y: 0, width: Self.width, height: lastHeight)
        let p = KumoroLauncherPanel(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        p.title = "Kumoro"
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.isMovable = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        KumoroCaptureVisibility.manage(p)
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.setAccessibilityLabel("Kumoro launcher")
        p.delegate = self

        let view = KumoroLauncherView(
            session: KumoroSession.shared,
            state: state,
            onHeightChange: { [weak self] h in self?.updateHeight(h) },
            onDismiss: { [weak self] restoreFocus in self?.close(restoreFocus: restoreFocus) }
        )
        let host = KumoroLauncherHostingView(rootView: view)
        host.sizingOptions = []
        p.contentView = host
        panel = p
    }

    private func updateHeight(_ rawHeight: CGFloat) {
        guard let panel else { return }
        let screen = panel.screen ?? ScreenDriver.screenUnderMouse() ?? NSScreen.main
        let maxHeight = min(610, (screen?.visibleFrame.height ?? 900) * 0.72)
        let clamped = max(96, min(maxHeight, ceil(rawHeight)))
        guard abs(clamped - lastHeight) > 1 else { return }
        let oldFrame = panel.frame
        let topY = oldFrame.maxY
        lastHeight = clamped
        let shouldKeepCentered = !userMovedFrame
            && KumoroNav.shared.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && state.localResult == nil
            && !state.browsingCommands
        let next: NSRect
        if shouldKeepCentered {
            let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let origin = Self.centeredOrigin(visibleFrame: vf, width: Self.width, height: clamped)
            next = NSRect(origin: origin, size: NSSize(width: Self.width, height: clamped))
        } else {
            next = NSRect(x: oldFrame.minX, y: topY - clamped, width: Self.width, height: clamped)
            if customTopLeft != nil { customTopLeft = CGPoint(x: oldFrame.minX, y: topY) }
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if isVisible && !reduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(next, display: true)
            }
        } else {
            panel.setFrame(next, display: true)
        }
    }

    private func positionPanel(height: CGFloat, preserveTop: Bool) {
        guard let panel else { return }
        let screen = ScreenDriver.screenUnderMouse() ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin: CGPoint
        if preserveTop, let saved = customTopLeft,
           saved.x >= vf.minX - 120, saved.x + Self.width <= vf.maxX + 120,
           saved.y <= vf.maxY, saved.y >= vf.minY + 120 {
            origin = CGPoint(x: saved.x, y: saved.y - height)
        } else {
            origin = Self.centeredOrigin(visibleFrame: vf, width: Self.width, height: height)
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: Self.width, height: height)), display: true)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel, panel.isVisible else { return }
        userMovedFrame = true
        customTopLeft = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    func windowDidResignKey(_ notification: Notification) {
        // Intentional app switch or click away invalidates pending deferred focus retries without losing draft.
        focusGeneration &+= 1
        userSwitchedAway = true
    }

    func windowWillClose(_ notification: Notification) {
        removeKeyMonitor()
        if state.localResult?.title == KumoroLookup.title { state.localResult = nil }
        onClose?()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, !event.isARepeat,
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag else { return }
            MainActor.assumeIsolated { self?.dismissOnEscape(restoreFocus: false) }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.keyCode == 53, !event.isARepeat, panel.isVisible,
               event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag {
                let active = panel.isKeyWindow || event.window === panel
                self.dismissOnEscape(restoreFocus: active)
                return active ? nil : event
            }
            guard event.window === panel else { return event }
            return self.handleKeyDown(event)
        }
    }

    private func dismissOnEscape(restoreFocus: Bool) {
        guard isVisible else { return }
        state.resetForDismissal()
        close(restoreFocus: restoreFocus)
    }

    private func removeKeyMonitor() {
        if let globalEscapeMonitor {
            NSEvent.removeMonitor(globalEscapeMonitor)
            self.globalEscapeMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Command shortcuts inside the Launcher
        if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if let digit = Int(chars), (1...9).contains(digit) {
                state.onQuickSelect?(digit - 1)
                return nil
            }
            switch chars {
            case ",":
                state.onOpenPrefs?()
                return nil
            case "k":
                state.onToggleCommands?()
                return nil
            case "f":
                state.onToggleHistory?()
                return nil
            case "l":
                state.onOpenLibrary?()
                return nil
            case "o":
                state.onChooseProject?()
                return nil
            default:
                break
            }
        }
        switch event.keyCode {
        case 125: // Down arrow
            if flags.isEmpty {
                state.onMoveSelection?(1)
                return nil
            }
        case 126: // Up arrow
            if flags.isEmpty {
                state.onMoveSelection?(-1)
                return nil
            }
        case 48: // Tab — autocomplete selected suggestion title
            if flags.isEmpty {
                state.onAutocomplete?()
                return nil
            }
        case 36, 76: // Return / Enter
            // Never submit while an input method (IME) is actively composing marked text.
            if let editor = panel?.firstResponder as? NSTextInputClient, editor.hasMarkedText() {
                return event
            }
            if flags == .command, let url = state.circleURL {
                if !event.isARepeat { NSWorkspace.shared.open(url) }
                return nil
            }
            if flags == .command {
                state.onSecondarySubmit?()
                return nil
            }
            if flags.contains(.shift) {
                return event // Let Shift+Return insert a newline
            }
            if flags.isEmpty {
                state.onSubmitSelection?()
                return nil
            }
        default:
            break
        }
        return event
    }

    private func refreshAppsAsync() {
        appsTask?.cancel()
        let running = NSWorkspace.shared.runningApplications
        appsTask = Task.detached(priority: .userInitiated) {
            let scanned = KumoroLauncherIndex.scanApplications(running: running)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                self?.state.apps = scanned
            }
        }
    }

    private func refreshWindowsAsync() {
        Task { @MainActor [weak self] in
            let list = (try? await ScreenContextService.shared.windows()) ?? []
            self?.state.windows = list
        }
    }
}

/// Compact floating Launcher: universal search, unified context picker, progressive-disclosure composer,
/// and inline answer view.
struct KumoroLauncherView: View {
    @Bindable var session: KumoroSession
    @Bindable var state: KumoroLauncherState
    var onHeightChange: (CGFloat) -> Void
    var onDismiss: (Bool) -> Void

    @Bindable private var nav = KumoroNav.shared
    @Bindable private var app = AppState.shared
    @State private var dictation: KumoroVoice?
    @State private var startingMic = false
    @State private var localTask: Task<Void, Never>?
    @State private var fileSearchTask: Task<Void, Never>?
    @State private var submitDeduper = KumoroSubmitDeduper()
    @State private var hoveredItemID: String?
    @State private var orbHovered = false
    @FocusState private var inputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaqueLauncher
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private var trimmedDraft: String { nav.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isProject: Bool {
        if case .project = state.contextMode { return !session.isActive }
        return false
    }

    private var searchItems: [KumoroLauncherItem] {
        guard !session.isActive else { return [] }
        if state.browsingCommands && trimmedDraft.isEmpty {
            return KumoroLauncherIndex.browseCommands()
        }
        guard !trimmedDraft.isEmpty else { return [] }
        let wf = session.raycastSettings
        return KumoroLauncherIndex.search(
            query: trimmedDraft,
            projects: nav.projects,
            recents: session.recents,
            apps: state.apps,
            files: state.files,
            quicklinks: (wf.enabled && wf.quicklinksEnabled) ? wf.library.quicklinks : [],
            snippets: (wf.enabled && wf.snippetsEnabled) ? wf.library.snippets : [],
            hasProjectSelected: isProject,
            includeAskFallback: true
        )
    }

    private var hasResultsPanel: Bool {
        !searchItems.isEmpty && state.localResult == nil
    }

    private var mathPreview: String? {
        guard !session.isActive, !trimmedDraft.isEmpty else { return nil }
        return KumoroLauncherIndex.evaluateSimpleMath(trimmedDraft)
    }

    var body: some View {
        VStack(spacing: 0) {
            dragHandleBar
            if session.isActive {
                activeSessionStrip
                Divider().opacity(0.35)
            }
            composerHeader
            if let math = mathPreview, state.localResult == nil {
                Divider().opacity(0.35)
                mathBanner(expression: trimmedDraft, answer: math)
            }
            if let error = nav.error ?? (isProject ? nil : session.lastError) {
                Divider().opacity(0.35)
                errorBanner(error)
            }
            if let result = state.localResult {
                Divider().opacity(0.35)
                localResultCard(title: result.title, output: result.output)
            } else if let math = state.inlineMath {
                Divider().opacity(0.35)
                mathCard(expression: math.expression, answer: math.answer)
            } else if hasResultsPanel {
                Divider().opacity(0.35)
                resultsList
            }
            Divider().opacity(0.3)
            composerFooter
            if showsQuickHints {
                Divider().opacity(0.22)
                quickHintsBar
            }
        }
        .frame(width: KumoroLauncherController.width)
        .background(surfaceBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(
                    scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                    lineWidth: 0.75
                )
        )
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
        .onAppear {
            wireKeyHandlers()
            DispatchQueue.main.async { inputFocused = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { inputFocused = true }
        }
        .onChange(of: state.focusTick) { _, _ in
            wireKeyHandlers()
            if !state.showHistory {
                DispatchQueue.main.async { inputFocused = true }
            }
        }
        .onChange(of: nav.draft) { _, newValue in
            state.selectedIndex = 0
            if state.inlineMath != nil { state.inlineMath = nil }
            scheduleFileSearch(for: newValue)
        }
        .onChange(of: nav.project) { _, project in
            if let project { state.contextMode = .project(project) }
            else if case .project = state.contextMode { state.contextMode = .thisMac }
        }
        .onDisappear {
            stopDictation()
            localTask?.cancel()
            fileSearchTask?.cancel()
        }
        .confirmationDialog(
            "Run this local command?",
            isPresented: Binding(
                get: { state.pendingLocalCommand != nil },
                set: { if !$0 { state.pendingLocalCommand = nil } }
            ),
            presenting: state.pendingLocalCommand
        ) { command in
            Button("Run \(command.rawValue)") { runLocal(command) }
            Button("Cancel", role: .cancel) {}
        }
        .environment(\.colorScheme, scheme)
    }

    private var dragHandleBar: some View {
        ZStack {
            KumoroWindowDragArea()
            Capsule()
                .fill(scheme == .dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18))
                .frame(width: 36, height: 4)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 12)
        .contentShape(Rectangle())
        .help("Drag to move Kumoro")
        .accessibilityLabel("Move Kumoro launcher")
    }

    private var surfaceBackground: some View {
        ZStack {
            if opaqueLauncher {
                Color(nsColor: .windowBackgroundColor)
            } else {
                Rectangle().fill(.ultraThinMaterial)
                (scheme == .dark ? Color(white: 0.13).opacity(0.76) : Color.white.opacity(0.84))
            }
            KumoroWindowDragArea()
        }
    }

    // MARK: - Active Session Banner

    private var activeSessionStrip: some View {
        HStack(spacing: 10) {
            let review = session.phase == .awaitingApproval
            let tint = review ? Color.orange : Color.accentColor
            Label(session.pausedForUser ? "Your turn" : session.phase.pill,
                  systemImage: session.pausedForUser ? "hand.raised.fill" : review ? "exclamationmark.shield.fill" : "waveform")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(tint.opacity(0.16), in: Capsule())
            Text(session.approval?.reason ?? session.goal ?? session.scope?.title ?? "Live session active")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button(session.phase == .paused ? "Resume" : "Pause") {
                if session.phase == .paused { Task { await session.resume() } } else { session.pause() }
            }.controlSize(.small)
            Button("Show Kumoro") { onDismiss(true) }.controlSize(.small)
            Button("End") { Task { await session.end(reason: nil) } }.controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    // MARK: - Composer Header

    private var composerHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            TextField(placeholderText, text: $nav.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16.5, weight: .regular))
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.vertical, 4)

            if !nav.draft.isEmpty {
                Button {
                    nav.draft = ""
                    state.localResult = nil
                    state.inlineMath = nil
                    inputFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear input")
                .accessibilityLabel("Clear input")
            }

            orbVoiceButton
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .padding(.top, 6)
        .padding(.bottom, 11)
    }

    private var orbVoiceButton: some View {
        Button {
            if KumoroApp.shared.launcher.listenForCircle() { return }
            if session.isActive {
                session.toggleMicrophone()
            } else {
                stopDictation()
                startVoiceSession(goal: trimmedDraft.isEmpty ? nil : trimmedDraft)
            }
        } label: {
            KumoroOrb(phase: session.isActive ? session.phase : (nav.dictating || state.circleVoice != nil ? .listening : .ready),
                       size: 30, connecting: startingMic || session.connectingVoice,
                       meter: session.orbMeter ?? state.circleVoice?.orbMeter ?? dictation?.orbMeter)
                .frame(width: 34, height: 34)
                .scaleEffect(orbHovered && !reduceMotion ? 1.04 : 1.0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: orbHovered)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(startingMic || nav.submitting)
        .onHover { orbHovered = $0 }
        .help(session.connectingVoice ? "Cancel connection" : session.isActive ? (session.voiceOn ? "Mute microphone" : "Turn on voice") : "Start voice mode")
        .accessibilityLabel(session.connectingVoice ? "Cancel connection" : session.isActive ? (session.voiceOn ? "Mute microphone" : "Turn on voice") : "Start voice mode")
    }

    private var placeholderText: String {
        if startingMic || session.connectingVoice { return "Connecting…" }
        if nav.dictating { return "Listening…" }
        if session.isActive { return "Steer or ask Kumoro…" }
        if isProject { return "Ask about \(state.contextMode.title) or describe a change…" }
        return KumoroUserName.greeting(UserDefaults.standard.string(forKey: KumoroUserName.key) ?? "").map { $0 + ". What should we do?" } ?? "Ask Kumoro anything…"
    }

    // MARK: - Inline Previews & Results

    private func mathBanner(expression: String, answer: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "equal.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
            Text(answer)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .textSelection(.enabled)
            Spacer()
            Button("Copy") { copyText(answer) }
                .controlSize(.small)
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(scheme == .dark ? 0.08 : 0.05))
    }

    private func mathCard(expression: String, answer: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(expression)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(answer)
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .textSelection(.enabled)
            HStack {
                Button { copyText(answer) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .buttonStyle(.bordered)
                Spacer()
                Button("Dismiss") { state.inlineMath = nil; inputFocused = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .controlSize(.small)
        }
        .padding(18)
    }

    private func errorBanner(_ raw: String) -> some View {
        let friendly = friendlyError(raw)
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(friendly.message)
                .font(.callout)
                .lineLimit(3)
                .textSelection(.enabled)
            Spacer()
            if let actionTitle = friendly.actionTitle, let action = friendly.action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
            if raw == session.lastError, session.offersClaude { Button("Use Claude") { session.switchToClaude() }.controlSize(.small) }
            Button {
                nav.error = nil
                session.clearReply()
            } label: { Image(systemName: "xmark").font(.caption) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.08))
    }

    private func localResultCard(title: String, output: String) -> some View {
        let lookup = title == KumoroLookup.title
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: lookup ? "magnifyingglass" : "terminal").font(.callout.weight(.semibold))
                Spacer()
                if lookup, state.selection != nil {
                    Text(state.circleVoice != nil ? "Listening…" : "⌃⌥ Ask aloud").font(.caption)
                }
                if lookup, let url = state.circleURL {
                    Link("Search Google ⌘↩", destination: url).font(.callout)
                }
                Button { copyText(output) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .buttonStyle(.bordered).controlSize(.small)
                Button {
                    state.localResult = nil
                    inputFocused = true
                } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss output")
            }
            ScrollView(lookup ? .vertical : [.vertical, .horizontal]) {
                Text(output)
                    .font(.system(.callout, design: lookup ? .default : .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
        }
        .padding(16)
    }

    // MARK: - Universal Search Results

    private var resultsList: some View {
        let items = searchItems
        let grouped = groupedResults(items)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if state.browsingCommands && trimmedDraft.isEmpty {
                        HStack {
                            Text("COMMANDS")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Close") { state.browsingCommands = false }
                                .font(.caption)
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 4)
                    }
                    ForEach(grouped, id: \.category) { section in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(section.category.header)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.top, 6)
                                .padding(.bottom, 2)
                            ForEach(section.items, id: \.item.id) { entry in
                                resultRow(entry.item, position: entry.index, isSelected: entry.index == state.selectedIndex)
                                    .id(entry.item.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .frame(maxHeight: 330)
            .onChange(of: state.selectedIndex) { _, idx in
                if items.indices.contains(idx) {
                    if reduceMotion { proxy.scrollTo(items[idx].id, anchor: .center) }
                    else { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(items[idx].id, anchor: .center) } }
                }
            }
        }
    }

    private func resultRow(_ item: KumoroLauncherItem, position: Int, isSelected: Bool) -> some View {
        let hovered = hoveredItemID == item.id
        return Button {
            execute(item)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: item.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05))
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(isSelected ? Color.primary.opacity(0.84) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if isSelected, case .openFile = item.action {
                    Text("⌘↵ Finder")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.primary)
                }
                let badge = (position < 9 && !isSelected) ? "⌘\(position + 1)" : item.shortcut
                if let badge {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(isSelected ? Color.primary : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isSelected ? Color.primary.opacity(0.10) : Color.primary.opacity(0.06))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                        ? Color.accentColor.opacity(scheme == .dark ? 0.25 : 0.13)
                        : (hovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(contrast == .increased ? 1 : 0.52), lineWidth: contrast == .increased ? 2 : 1)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { on in
            hoveredItemID = on ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
        }
    }

    private func groupedResults(_ items: [KumoroLauncherItem]) -> [(category: KumoroLauncherCategory, items: [(index: Int, item: KumoroLauncherItem)])] {
        var order: [KumoroLauncherCategory] = []
        var map: [KumoroLauncherCategory: [(Int, KumoroLauncherItem)]] = [:]
        for (idx, item) in items.enumerated() {
            if map[item.category] == nil {
                order.append(item.category)
                map[item.category] = []
            }
            map[item.category]?.append((idx, item))
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    // MARK: - Progressive-Disclosure Footer

    private var showsQuickHints: Bool {
        !session.isActive && trimmedDraft.isEmpty && !state.browsingCommands
            && state.localResult == nil && state.inlineMath == nil
    }

    private var composerFooter: some View {
        HStack(spacing: 8) {
            moreMenu
            contextPicker
            if isProject {
                projectControls
            } else {
                permissionBadge
            }
            Spacer(minLength: 4)
            historyButton
            Button {
                onDismiss(false)
                KumoroApp.shared.openLibrary()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .help("Open Library (⌘L)")
            .accessibilityLabel("Open Library")
            Button {
                onDismiss(false)
                KumoroApp.shared.openPreferences(.general)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
            actionButton
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var quickHintsBar: some View {
        HStack(spacing: 14) {
            quickHintChip("Commands", shortcut: "⌘K") {
                state.browsingCommands = true
                state.selectedIndex = 0
            }
            quickHintChip("Library", shortcut: "⌘L") {
                onDismiss(false)
                KumoroApp.shared.openLibrary()
            }
            quickHintChip("Settings", shortcut: "⌘,") {
                onDismiss(false)
                KumoroApp.shared.openPreferences(.general)
            }
            quickHintChip("About", shortcut: nil) {
                onDismiss(false)
                KumoroApp.shared.openPreferences(.about)
            }
            Spacer(minLength: 0)
            Text("g/yt/gh/f · ⌘1–9")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Text("·")
                .font(.system(size: 10))
                .foregroundStyle(.quaternary)
            Text("Esc to hide")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(scheme == .dark ? 0.035 : 0.025))
    }

    private func quickHintChip(_ title: String, shortcut: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var moreMenu: some View {
        Menu {
            Button("Choose a folder…") { nav.chooseProject() }.disabled(session.isActive)
            Divider()
            Button("Browse commands") {
                state.browsingCommands.toggle()
                state.selectedIndex = 0
            }
            Button("Teach me mode") { session.mode = .teach; state.contextMode = .thisMac }
            Button("Annotate screen") { onDismiss(true); Router.shared.showOverlay() }.disabled(session.isActive)
            Divider()
            Menu("Model preset") {
                ForEach(KumoroModelPreset.allCases) { preset in
                    Button {
                        if !KumoroModelPreset.apply(preset, to: session) {
                            nav.error = session.engine == .api
                                ? "Presets are for Claude models. Choose your API model in Model Settings."
                                : "Your active model runs on this Mac. Open Model Settings to switch engines."
                        }
                    } label: {
                        let active = KumoroModelPreset.current(engine: session.engine, speed: session.speed, codexEffort: session.codexEffort, apiModel: session.apiChoice.model) == preset
                        if active { Label(preset.title, systemImage: "checkmark") }
                        else { Text(preset.title) }
                    }
                }
                Divider()
                Button("All model settings…") {
                    onDismiss(false)
                    KumoroApp.shared.openPreferences(.intelligence)
                }
            }
            Divider()
            Button("Open Library  ⌘L") { onDismiss(false); KumoroApp.shared.openLibrary() }
            Button("Settings…  ⌘,") { onDismiss(false); KumoroApp.shared.openPreferences(.general) }
            Button("Welcome guide…") { onDismiss(false); KumoroApp.shared.openOnboarding() }
            Button("About Kumoro") { onDismiss(false); KumoroApp.shared.openPreferences(.about) }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.06), in: Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("More actions")
    }

    private var contextPicker: some View {
        Menu {
            Section("Work with") {
                Button {
                    let scope = KumoroApp.defaultScope()
                    nav.useScreen(scope)
                    state.contextMode = .thisMac
                } label: {
                    if case .thisMac = state.contextMode { Label("This Mac", systemImage: "checkmark") }
                    else { Label("This Mac", systemImage: "laptopcomputer") }
                }
                Button {
                    selectFrontWindow()
                } label: {
                    Label("Current window", systemImage: "macwindow.on.rectangle")
                }
                Menu("Choose a window…") {
                    if state.windows.isEmpty {
                        Text("No open windows found")
                    }
                    ForEach(state.windows) { w in
                        Button(w.label) {
                            let scope = KumoroScope.window(w.id, app: w.appName, title: w.title)
                            nav.useScreen(scope)
                            state.contextMode = .window(w.id, app: w.appName, title: w.title)
                        }
                    }
                    Divider()
                    Button("Refresh windows") {
                        Task { state.windows = (try? await ScreenContextService.shared.windows()) ?? [] }
                    }
                }
                Button {
                    nav.chooseProject()
                } label: {
                    Label("Choose a folder…", systemImage: "folder")
                }.disabled(session.isActive)
            }
            if !nav.projects.isEmpty {
                Section("Recent folders") {
                    ForEach(nav.projects.prefix(4), id: \.self) { path in
                        let url = URL(fileURLWithPath: path)
                        Button(url.lastPathComponent) {
                            nav.selectProject(url)
                            state.contextMode = .project(url)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: state.contextMode.symbol)
                Text(state.contextMode.title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .foregroundStyle(.primary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose what Kumoro works with: \(state.contextMode.subtitle)")
    }

    private var permissionBadge: some View {
        Menu {
            ForEach(KumoroPermission.allCases) { p in
                Button { session.permission = p } label: {
                    if session.permission == p { Label(p.title, systemImage: "checkmark") }
                    else { Label(p.title, systemImage: p.symbol) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: session.permission.symbol)
                Text(shortPermissionTitle(session.permission))
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.045), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(session.permission.title)
    }

    private func shortPermissionTitle(_ p: KumoroPermission) -> String {
        switch p {
        case .pauseOnRisk: "Ask on risk"
        case .askEveryTime: "Ask first"
        case .observeOnly: "Watch only"
        }
    }

    @ViewBuilder private var projectControls: some View {
        Menu {
            Button("Read only") { nav.edits = false }
            Button("Allow edits") { nav.edits = true }
        } label: {
            Label(nav.edits ? "Allow edits" : "Read only", systemImage: nav.edits ? "pencil" : "lock")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.primary.opacity(0.045), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var historyButton: some View {
        Button {
            state.showHistory.toggle()
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
        }
        .help("History (⌘F)")
        .accessibilityLabel("History")
        .popover(isPresented: $state.showHistory, arrowEdge: .bottom) {
            historyPopover
        }
    }

    private var historyPopover: some View {
        let matchingRecents = session.recents.filter {
            state.historyQuery.isEmpty || $0.goal.localizedCaseInsensitiveContains(state.historyQuery)
        }
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Search history", text: $state.historyQuery)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !matchingRecents.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("RECENT TASKS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(matchingRecents.prefix(6)) { recent in
                                Button {
                                    state.showHistory = false
                                    nav.reuse(recent.goal)
                                    state.focusTick += 1
                                } label: {
                                    Label(recent.goal, systemImage: "arrow.up.left")
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if matchingRecents.isEmpty {
                        ContentUnavailableView("No history yet", systemImage: "clock", description: Text("Completed tasks appear here."))
                            .frame(height: 150)
                    }
                }
            }
            .frame(maxHeight: 280)
            Divider()
            HStack {
                Button("Open Library") {
                    state.showHistory = false
                    onDismiss(false)
                    KumoroApp.shared.openLibrary()
                }
                .controlSize(.small)
                Spacer()
                Text("Temporary activity clears on quit").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 310)
    }

    @ViewBuilder private var actionButton: some View {
        if !trimmedDraft.isEmpty {
            Button {
                submitSelectionOrDraft()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Color(red: 0.12, green: 0.45, blue: 0.96), in: Circle())
            }
            .disabled(nav.submitting || startingMic)
            .help("Run (↵)")
            .accessibilityLabel("Run")
        }
    }

    // MARK: - Actions & Keyboard Wiring

    private func wireKeyHandlers() {
        state.onMoveSelection = { delta in
            let count = searchItems.count
            guard count > 0 else { return }
            state.selectedIndex = (state.selectedIndex + delta + count) % count
        }
        state.onSubmitSelection = { submitSelectionOrDraft() }
        state.onSecondarySubmit = {
            let items = searchItems
            guard hasResultsPanel, items.indices.contains(state.selectedIndex) else {
                if let math = mathPreview { copyText(math); nav.draft = ""; state.localResult = ("Copied", math) }
                return
            }
            executeSecondary(items[state.selectedIndex])
        }
        state.onQuickSelect = { index in
            let items = searchItems
            guard hasResultsPanel, items.indices.contains(index) else { return }
            execute(items[index])
        }
        state.onAutocomplete = {
            let items = searchItems
            guard hasResultsPanel, items.indices.contains(state.selectedIndex) else { return }
            let item = items[state.selectedIndex]
            switch item.action {
            case .openApp(let name, _): nav.draft = name
            case .openFile: nav.draft = item.title
            case .openQuicklink(let title, _): nav.draft = title
            case .copySnippet(let title, _): nav.draft = title
            case .runLocal(let cmd): nav.draft = cmd.rawValue
            default: nav.draft = item.title
            }
            state.focusTick += 1
        }
        state.onToggleCommands = {
            state.browsingCommands.toggle()
            state.selectedIndex = 0
        }
        state.onToggleHistory = {
            state.showHistory.toggle()
        }
        state.onOpenPrefs = {
            onDismiss(false)
            KumoroApp.shared.openPreferences(.general)
        }
        state.onOpenLibrary = {
            onDismiss(false)
            KumoroApp.shared.openLibrary()
        }
        state.onChooseProject = {
            nav.chooseProject()
        }
    }

    private func submitSelectionOrDraft() {
        guard !nav.submitting, !startingMic else { return }
        stopDictation()
        let items = searchItems
        if hasResultsPanel, items.indices.contains(state.selectedIndex) {
            execute(items[state.selectedIndex])
            return
        }
        if let math = mathPreview {
            state.inlineMath = (trimmedDraft, math)
            return
        }
        let prompt = trimmedDraft
        if session.isActive {
            guard !prompt.isEmpty else { return }
            session.submit(prompt)
            nav.draft = ""
            onDismiss(true)
            return
        }
        if prompt.isEmpty {
            guard !isProject else { return }
            startVoiceSession(goal: nil)
        } else {
            submitPrompt(prompt)
        }
    }

    private func execute(_ item: KumoroLauncherItem) {
        state.browsingCommands = false
        switch item.action {
        case .openPrefs(let section):
            nav.draft = ""
            onDismiss(false)
            KumoroApp.shared.openPreferences(section)
        case .openSystemSettings:
            nav.draft = ""
            onDismiss(false)
            if let url = URL(string: "x-apple.systempreferences:") {
                NSWorkspace.shared.open(url)
            }
        case .openLibrary(let pane):
            nav.draft = ""
            onDismiss(false)
            KumoroApp.shared.openLibrary(pane)
        case .openOnboarding:
            nav.draft = ""
            onDismiss(false)
            KumoroApp.shared.openOnboarding()
        case .reuseRecent(let text):
            nav.draft = text
            state.focusTick += 1
        case .selectProject(let url):
            nav.selectProject(url)
            state.contextMode = .project(url)
            nav.draft = ""
            state.focusTick += 1
        case .chooseProject:
            nav.chooseProject()
        case .startVoice:
            nav.draft = ""
            startVoiceSession(goal: nil)
        case .annotateScreen:
            nav.draft = ""
            onDismiss(true)
            Router.shared.showOverlay()
        case .runLocal(let command):
            if !isProject && session.permission == .observeOnly {
                nav.error = "Local commands are off in Watch and point only mode."
            } else if !isProject && session.permission == .askEveryTime {
                state.pendingLocalCommand = command
            } else {
                runLocal(command)
            }
        case .openApp(_, let url):
            nav.draft = ""
            onDismiss(false)
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .openFile(let url):
            nav.draft = ""
            onDismiss(false)
            NSWorkspace.shared.open(url)
        case .copyInline(let label, let value):
            copyText(value)
            nav.draft = ""
            state.localResult = (label, "Copied \(value) to clipboard.")
        case .openWeb(_, let url):
            nav.draft = ""
            onDismiss(false)
            openInDefaultBrowser(url)
        case .openQuicklink(_, let url):
            nav.draft = ""
            onDismiss(false)
            openInDefaultBrowser(url)
        case .copySnippet(let title, let text):
            copyText(text)
            nav.draft = ""
            state.localResult = (title, "Copied snippet (\(text.count) chars) to clipboard.")
        case .openSpotlight(let query):
            nav.draft = ""
            submitPrompt("search spotlight for \(query)")
        case .askKumoro(let query):
            if let math = KumoroLauncherIndex.evaluateSimpleMath(query) {
                state.inlineMath = (query, math)
            } else {
                submitPrompt(query)
            }
        }
    }

    private func executeSecondary(_ item: KumoroLauncherItem) {
        switch item.action {
        case .openFile(let url):
            nav.draft = ""
            onDismiss(false)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .openQuicklink(_, let url), .openWeb(_, let url):
            copyText(url.absoluteString)
            state.localResult = ("Copied URL", url.absoluteString)
        case .openApp(let name, let url):
            copyText(url.path)
            state.localResult = (name, "Copied \(url.path)")
        case .copyInline(let label, let value):
            copyText(value)
            state.localResult = (label, "Copied \(value)")
        default:
            execute(item)
        }
    }

    private func openInDefaultBrowser(_ url: URL) {
        if let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: cfg)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private func scheduleFileSearch(for raw: String) {
        fileSearchTask?.cancel()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !session.isActive,
              KumoroWebBangs.parseExplicit(trimmed) == nil,
              KumoroQuickConverter.evaluate(trimmed) == nil,
              KumoroLauncherIndex.evaluateSimpleMath(trimmed) == nil,
              let info = KumoroFileSearch.parseQuery(trimmed) else {
            state.files = []
            return
        }
        let query = info.query
        fileSearchTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = KumoroFileSearch.search(query: query)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                state.files = found
            }
        }
    }

    private func submitPrompt(_ prompt: String) {
        if isProject {
            nav.draft = prompt
            Task {
                await nav.submitProject()
                if nav.pane == .code {
                    onDismiss(false)
                    KumoroApp.shared.openLibrary(.code)
                }
            }
            return
        }
        // Live computer-use / teaching / drawing session: Launcher disappears and Orb takes over.
        guard submitDeduper.shouldAccept(prompt, at: ProcessInfo.processInfo.systemUptime) else { return }
        let scope = effectiveScope()
        KumoroApp.shared.launch(goal: prompt, scope: scope, voice: false)
    }

    private func effectiveScope() -> KumoroScope {
        switch state.contextMode {
        case .window(let id, let app, let title): .window(id, app: app, title: title)
        case .thisMac, .project: KumoroApp.defaultScope()
        }
    }

    private func startVoiceSession(goal: String?) {
        let scope = effectiveScope()
        withMicPermission {
            KumoroApp.shared.launch(goal: goal, scope: scope, voice: true)
        }
    }

    private func selectFrontWindow() {
        Task { @MainActor in
            let list = (try? await ScreenContextService.shared.windows()) ?? []
            state.windows = list
            if let first = list.first(where: { $0.appName != "Kumoro" }) ?? list.first {
                let scope = KumoroScope.window(first.id, app: first.appName, title: first.title)
                nav.useScreen(scope)
                state.contextMode = .window(first.id, app: first.appName, title: first.title)
            } else {
                nav.error = "No external window was found. Using This Mac instead."
                state.contextMode = .thisMac
            }
        }
    }

    private func runLocal(_ command: KumoroCommand) {
        guard !nav.submitting else { return }
        let folder = nav.project
        let request = nav.draft
        nav.error = nil
        nav.submitting = true
        session.clearReply()
        localTask = Task {
            defer { nav.submitting = false; localTask = nil }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let output = try await command.run(in: folder)
                guard !Task.isCancelled else { return }
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                state.localResult = ("\(command.rawValue) · \(ms) ms", output)
                if nav.draft == request { nav.draft = "" }
            } catch {
                if !Task.isCancelled { nav.error = error.localizedDescription }
            }
            inputFocused = true
        }
    }

    private func withMicPermission(_ action: @escaping @MainActor () -> Void) {
        startingMic = true
        Task { @MainActor in
            defer { startingMic = false }
            guard !app.speech.isRecording, !app.conversationActive, !app.meetingNotesActive, app.call == nil else {
                nav.error = "Finish the current voice or meeting session before using the microphone."
                return
            }
            for kind in KumoroVoice.permissions where app.permissions.state(kind) != .allowed {
                guard await app.permissions.ensure(kind) else {
                    nav.error = "Allow microphone access in System Settings to speak to Kumoro."
                    return
                }
            }
            nav.error = nil
            app.wakeWord.stop()
            action()
        }
    }

    private func toggleDictation() {
        if nav.dictating { stopDictation(); return }
        withMicPermission {
            let voice = KumoroVoice()
            let prefix = trimmedDraft.isEmpty ? "" : trimmedDraft + " "
            voice.onError = { message in stopDictation(); nav.error = message }
            voice.onPartial = { nav.draft = prefix + $0 }
            voice.onFinal = { text, _ in
                nav.draft = prefix + text
                stopDictation()
                inputFocused = true
            }
            do {
                try voice.start()
                dictation = voice
                nav.dictating = true
            } catch {
                nav.error = error.localizedDescription
            }
        }
    }

    private func stopDictation() {
        dictation?.stop()
        dictation = nil
        nav.dictating = false
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func friendlyError(_ raw: String) -> (message: String, actionTitle: String?, action: (() -> Void)?) {
        let lower = raw.lowercased()
        if lower.contains("accessibility") || lower.contains("recording") || lower.contains("screen") {
            return (raw, "Open Settings", { Router.shared.openSettings(.control) })
        }
        if lower.contains("microphone") || lower.contains("audio") {
            return (raw, "Voice Settings", {
                onDismiss(false)
                KumoroApp.shared.openPreferences(.voice)
            })
        }
        if lower.contains("model") || lower.contains("codex") || lower.contains("claude") || lower.contains("quota") {
            return (raw, "Model Settings", {
                onDismiss(false)
                KumoroApp.shared.openPreferences(.intelligence)
            })
        }
        return (raw, nil, nil)
    }
}
