import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let home = HomePanelController()
    private let overlay = OverlayController()
    private let cursor = CursorCompanionController()
    private let guide = GuideOverlayController()
    private let pill = WalkthroughPillController()
    private let alarmCard = AlarmCardController()
    private let circle = CircleSelectController()
    private var lastIcon = ""

    /// ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z only reach text fields through an Edit menu; a menu-bar app has none by default.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(item("About Kumoro", #selector(openKumoroAbout)))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", #selector(openKumoroSettings), key: ","))
        appMenu.addItem(item("Welcome Guide…", #selector(openKumoroOnboarding)))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Kumoro", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(item("Show Launcher", #selector(openKumoroWindow)))
        winMenu.addItem(item("Library", #selector(openKumoroLibrary), key: "l"))
        winMenu.addItem(item("Settings", #selector(openKumoroSettings), key: ","))
        windowItem.submenu = winMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let app = AppState.shared
        app.lastRunProblem = LastRun.begin()
        app.bootstrap()
        if let p = app.lastRunProblem { app.record("last_run.\(p.kind == .crashed ? "crashed" : "froze")", p.during ?? "") }
        HangDetector.shared.start()
        UISound.warmUp()
        Task { await ScreenGuide.warmUp() }
        MemoryGuard.shared.start()
        installMainMenu()
        _ = ScreenContextService.shared  // start tracking the app you were using
        Task { await KumoroUpdate.shared.checkDaily() }

        let router = Router.shared
        router.openSettings = { KumoroApp.shared.openPreferences($0) }
        router.expandHome = { [weak self] in self?.home.expand() }
        router.toggleHome = { [weak self] in self?.home.toggle() }
        router.showOverlay = { [weak self] in
            guard let self else { return }
            self.home.collapse()
            self.overlay.show()
        }
        router.hotkeysChanged = { [weak self] in self?.registerHotKeys() }
        router.appearanceChanged = { [weak self] in self?.applyAppearance() }
        router.clearGuide = { [weak self] in self?.guide.hide() }
        router.tourCursor = { [weak self] points, pause, arrived, finished in self?.cursor.tour(points, pause: pause, arrived: arrived, finished: finished) }
        router.stopTour = { [weak self] in self?.cursor.stopScript() }
        router.updateGuide = { [weak self] screen, result, start in self?.guide.update(on: screen, result: result, since: start, seconds: 90) }
        router.hideHomeForCapture = { [weak self] in self?.home.collapse() }
        router.isHomeExpanded = { [weak self] in self?.home.model.mode == .expanded }
        router.walkthroughChanged = { [weak self] in self?.pill.update() }
        router.showCall = { CallWindowController.shared.show() }
        router.hideCall = { CallWindowController.shared.hide() }
        router.showAlarm = { [weak self] in self?.alarmCard.update() }
        router.cursorWake = { [weak self] in self?.cursor.sync(active: true) }
        router.bridgePoint = { [weak self] p, caption, hold in self?.cursor.fly(to: p, hold: hold, caption: caption) }
        router.bridgeMarkers = { [weak self] m, seconds in self?.cursor.showMarkers(m, for: seconds) }
        router.bridgeHighlight = { [weak self] r in self?.cursor.highlight(r) }
        router.bridgeClear = { [weak self] in self?.cursor.clearMarkers() }
        router.cursorHighlight = { [weak self] screen, r in
            let f = screen.frame
            self?.cursor.highlight(CGRect(x: f.minX + r.minX * f.width, y: f.maxY - r.maxY * f.height, width: r.width * f.width, height: r.height * f.height))
        }
        router.circleBegin = { [weak self] in self?.circle.begin() }
        router.circleEnd = { [weak self] in self?.circle.end() }
        // A coding agent waiting for an answer: Code review is where you give it.
        router.showNotchMessage = { if AppState.shared.pendingQuestion != nil { KumoroApp.shared.openLibrary(.code) } }
        router.tuckNotchMessage = { [weak self] in self?.home.tuckMessage() }
        router.showGuide = { [weak self] screen, result in
            guard let self else { return }
            let seconds = !result.drawing.isEmpty ? 60 : (AppState.shared.walkthrough != nil ? 300 : AppState.shared.settings.guideSecondsVisible)
            self.guide.show(on: screen, result: result, seconds: seconds)
            if let m = result.marks.first {
                // Normalized top-left → global AppKit coordinates.
                let f = screen.frame
                self.cursor.fly(to: NSPoint(x: f.minX + m.rect.midX * f.width, y: f.maxY - m.rect.midY * f.height))
            }
        }
        router.homePanelSettingChanged = { [weak self] in
            guard let self else { return }
            if AppState.shared.settings.homePanelEnabled { self.home.show() } else { self.home.hide() }
        }

        // Kumoro lives in the Dock (once; the user can turn it off in Settings).
        if !UserDefaults.standard.bool(forKey: "kumoro.dockDefaulted") {
            UserDefaults.standard.set(true, forKey: "kumoro.dockDefaulted")
            app.settings.showInDock = true
        }
        KumoroApp.shared.liveChanged = { [weak self] live in
            guard let self else { return }
            if live {
                self.home.hide()
                app.wakeWord.stop()
                self.cursor.sync(active: false)
                HotKeyCenter.shared.unregister(90)
                self.escHotKeyOn = false
                self.registerKumoroHotKey()
            } else {
                if !Edition.kumoroOnly, app.settings.homePanelEnabled { self.home.show() }
                self.registerHotKeys()
            }
        }
        setupStatusItem()
        registerHotKeys()
        if !Edition.kumoroOnly, app.settings.homePanelEnabled { home.show() }
        VoiceServer.shared.ensureRunning()   // your chosen voice (VibeVoice) for spoken replies
        applyAppearance()

        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppState.shared.permissions.refresh()
                if !ModifierMonitor.shared.isRunning && AXIsProcessTrusted() { self.registerHotKeys() }  // Accessibility may have just been granted
            }
        }
        var ticks = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor [weak self] in
                // Permissions granted or revoked while running show up (and take effect) within 2 s, no restart.
                ticks += 1
                if ticks % 4 == 0 { AppState.shared.permissions.refresh() }
                if Edition.kumoroOnly, let button = self?.statusItem.button {
                    let agent = KumoroSession.shared
                    let listening = agent.standbyListening || agent.voiceLive
                    let title = agent.standbyListening ? "Listening for “Hey Kumo”" : agent.connectingVoice ? "Connecting microphone…" : listening ? "Kumoro microphone on" : "Kumoro"
                    if button.toolTip != title {
                        button.toolTip = title
                        button.setAccessibilityLabel(title)
                        button.image = KumoroMenuBarIcon.image(listening: listening)
                    }
                }
                guard !Edition.kumoroOnly, !KumoroSession.shared.isActive else { return }   // the rest is Kumoro's notch, eye and companion
                self?.updateEscHotKey()
                if ticks % 60 == 1 { AppState.shared.updateEyeRest() }
                self?.updateStatusIcon()
                let fullScreen = AppState.shared.settings.hideInFullScreen && FullScreenDetector.frontAppIsFullScreen()
                self?.home.setSuppressed(fullScreen)
                let app = AppState.shared
                // During a call the call window is the stage: no cursor companion or caption bubble.
                self?.cursor.sync(active: app.call == nil && (app.speech.state != .idle || app.talkBusy || app.cursorBubble != nil
                                  || app.ringingAlarm != nil || app.circling || app.conversationActive))
            }
        }

        _ = KumoroSession.shared.engineChosen   // looks for a first launch, so it must run before the next line records one
        let firstLaunch = !UserDefaults.standard.bool(forKey: "launchedBefore")
        UserDefaults.standard.set(true, forKey: "launchedBefore")
        let args = ProcessInfo.processInfo.arguments
        let otherWindow = args.contains { ["--open-settings", "--expand-home"].contains($0) }
        if KumoroOnboardingStore().shouldShowOnLaunch(isKumoroOnly: Edition.kumoroOnly, hasOtherWindowArg: otherWindow) {
            KumoroApp.shared.openOnboarding()
        } else if (firstLaunch || args.contains("--kumoro")) && KumoroApp.spotlight {
            KumoroApp.shared.showWindow()
        } else if app.settings.showInDock, !Self.openedAtLogin(), !otherWindow, !args.contains("--kumoro") {
            // Opened from the Dock: start listening, like clicking its icon later. Never when the Mac just started.
            KumoroApp.shared.listenFromShortcut()
        }
        KumoroSession.shared.resumeParakeetInstall()
        if args.contains("--open-settings") { router.openSettings(.general) }
        if ProcessInfo.processInfo.arguments.contains("--expand-home") { home.expand() }
        // "--listen": start a live voice session right away (for checking the microphone after a rebuild).
        if args.contains("--listen") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                KumoroApp.shared.launch(goal: nil, voice: true)
            }
        }
    }

    /// macOS says so in the launch event. The uptime check is a second guard: the microphone must not come on by itself.
    private static func openedAtLogin() -> Bool {
        let why = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        return why == OSType(keyAELaunchedAsLogInItem) || AppState.shared.settings.launchAtLogin && ProcessInfo.processInfo.systemUptime < 180
    }

    func applicationWillTerminate(_ notification: Notification) {
        LastRun.end()
        KumoroParakeetInstaller.shared.cancel()
        AppState.shared.saveNow()
        VoiceServer.shared.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !Edition.kumoroOnly, AppState.shared.call != nil { CallWindowController.shared.show(); return false }   // don't pop the main window over a call
        // During setup the Dock icon brings that back instead of starting to listen.
        if KumoroApp.shared.bringSetupForward() { return false }
        // The Dock icon starts listening. During a session it opens the orb's typing bar.
        if KumoroSession.shared.isActive { KumoroApp.shared.showWindow() } else { KumoroApp.shared.listenFromShortcut() }
        return false
    }

    private func updateActivationPolicy() {
        DispatchQueue.main.async {
            if AppState.shared.settings.showInDock {
                NSApp.setActivationPolicy(.regular)
            } else {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    private func applyAppearance() {
        let s = AppState.shared.settings
        if !Edition.kumoroOnly {
            cursor.apply()
            home.applySharing()
        }
        for w in NSApp.windows where !(w.contentView is NSHostingView<OverlayCanvasView>) {
            w.sharingType = s.showInScreenRecordings ? .readOnly : .none
        }
        KumoroCaptureVisibility.apply()   // the floating windows have their own switch
        updateActivationPolicy()
    }

    // MARK: hot keys

    private func registerHotKeys() {
        if Edition.kumoroOnly || KumoroSession.shared.isActive { registerKumoroHotKey(); return }
        ModifierMonitor.shared.kumoro = nil
        let s = AppState.shared.settings
        var problems: [String] = []
        if !HotKeyCenter.shared.register(id: 1, s.hotkeyToggle, handler: { [weak self] pressed in if pressed { self?.home.toggle() } }) {
            problems.append("\(s.hotkeyToggle.display) is already in use; choose another shortcut to open Kumoro.")
        }
        // One talk trigger at a time: holding ⌃⌥ (needs Accessibility) or the ⌃⌥T fallback, never both,
        // because pressing T during a ⌃⌥ hold would cancel the recording.
        let chordActive = s.modifierPushToTalk && AXIsProcessTrusted()
        if s.pushToTalkEnabled && !chordActive {
            if !HotKeyCenter.shared.register(id: 2, s.hotkeyPushToTalk, handler: { pressed in
                AppState.shared.pushToTalk(pressed)
            }) {
                problems.append("\(s.hotkeyPushToTalk.display) is already in use; push-to-talk needs another shortcut.")
            }
        } else {
            HotKeyCenter.shared.unregister(2)
        }
        // ⌥Space starts listening (or opens the bar in Spotlight mode) or ends the running session.
        if !HotKeyCenter.shared.register(id: 20, HotKeySpec(keyCode: 49, modifiers: 2048), handler: { pressed in
            if pressed { MainActor.assumeIsolated { KumoroApp.shared.toggle() } }
        }) {
            problems.append("⌥Space is already in use, so it can't start Kumoro. Use the Dock icon or menu bar instead.")
        }
        if !HotKeyCenter.shared.register(id: 3, s.hotkeyScreen, handler: { pressed in
            if pressed { Task { await AppState.shared.attachRegion() } }
        }) {
            problems.append("\(s.hotkeyScreen.display) is already in use; choose another screen shortcut.")
        }
        if !HotKeyCenter.shared.register(id: 5, s.hotkeyGuide, handler: { [weak self] pressed in
            guard pressed else { return }
            AppState.shared.routeOverride = .screen
            self?.home.expand(focusComposer: true)
        }) {
            problems.append("\(s.hotkeyGuide.display) is already in use; choose another “show on screen” shortcut.")
        }
        if !HotKeyCenter.shared.register(id: 4, s.hotkeyHandsFreeDictation, handler: { pressed in
            if pressed { AppState.shared.toggleHandsFreeDictation() }
        }) {
            problems.append("\(s.hotkeyHandsFreeDictation.display) is already in use; choose another dictation shortcut.")
        }
        // Hold-modifier chords (need Accessibility; the Carbon shortcuts above keep working without it).
        ModifierMonitor.shared.set("ptt", s.pushToTalkEnabled && s.modifierPushToTalk
            ? .init(chord: s.pushToTalkChord,
                    onChange: { pressed in AppState.shared.pushToTalk(pressed) },
                    onCancel: {
                        Router.shared.circleEnd()
                        if AppState.shared.voiceMode == .assistant || AppState.shared.voiceMode == .talk { AppState.shared.speech.cancelListening() }
                    },
                    onDoubleTap: { AppState.shared.toggleConversation() })
            : nil)
        ModifierMonitor.shared.set("dictate", s.dictationEnabled
            ? .init(chord: s.dictationChord,
                    onChange: { pressed in AppState.shared.dictate(pressed) },
                    onCancel: { if AppState.shared.voiceMode == .dictation { AppState.shared.speech.cancelListening() } })
            : nil)
        ModifierMonitor.shared.onDoubleControl = s.doubleControlTextMode ? { [weak self] in
            self?.home.expand(focusComposer: true)
        } : nil
        ModifierMonitor.shared.restart()
        if s.dictationEnabled && s.dictationChord == s.pushToTalkChord && s.modifierPushToTalk {
            problems.append("Push-to-talk and dictation use the same keys (\(s.dictationChord.title)); pick different ones.")
        }
        AppState.shared.hotkeyProblems = problems
        let perms = AppState.shared.permissions
        perms.refresh()
        AppState.shared.record("diag", "ax=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess()) mic=\(perms.state(.microphone).rawValue) speech=\(perms.state(.speechRecognition).rawValue) chordMonitor=\(ModifierMonitor.shared.isRunning) fallbackPTT=\(s.pushToTalkEnabled && !chordActive) problems=\(problems.count)")
    }

    /// Kumoro shortcuts replace companion bindings during a live session.
    private func registerKumoroHotKey() {
        for id in [1, 2, 3, 4, 5] { HotKeyCenter.shared.unregister(UInt32(id)) }
        ModifierMonitor.shared.set("ptt", nil)
        // Hold to dictate in any app, tidied by Kumoro's model.
        let s = AppState.shared.settings
        ModifierMonitor.shared.set("dictate", s.dictationEnabled
            ? .init(chord: s.dictationChord,
                    onChange: { pressed in AppState.shared.dictate(pressed) },
                    onCancel: {
                        KumoroSession.shared.heldDictationUntil = .distantPast
                        if AppState.shared.voiceMode == .dictation { AppState.shared.speech.cancelListening() }
                    })
            : nil)
        KumoroSession.shared.spaceCircle = { [weak self] on in
            guard let self else { return nil }
            if on { self.circle.begin(search: true, lesson: true); return nil }
            guard let (screen, crop) = self.circle.end(), let main = NSScreen.screens.first else { return nil }
            // From the screen's own corner to global points, like the lesson's sheet.
            return crop.offsetBy(dx: screen.frame.minX, dy: main.frame.height - screen.frame.maxY)
        }
        ModifierMonitor.shared.onDoubleControl = nil
        ModifierMonitor.shared.kumoro = { [weak self] action in
            guard let self else { return }
            switch action {
            case .listen:
                if KumoroApp.shared.launcher.listenForCircle() { return }
                let session = KumoroSession.shared
                if session.isActive {
                    session.listenFromShortcut()
                } else {
                    KumoroApp.shared.listenFromShortcut()
                }
            case .begin:
                self.circle.begin(search: true)
            case .finish:
                if let (screen, crop) = self.circle.end() {
                    KumoroApp.shared.launcher.searchCircle(screen, crop: crop)
                }
            case .cancel: self.circle.end(commit: false)
            default: break
            }
        }
        var problems: [String] = []
        if !HotKeyCenter.shared.register(id: 20, HotKeySpec(keyCode: 49, modifiers: 2048), handler: { pressed in
            if pressed { MainActor.assumeIsolated { KumoroApp.shared.toggle() } }
        }) {
            problems.append("⌥Space is already in use, so it can't start Kumoro. Use the Dock icon or menu bar instead.")
        }
        // ⌘⇧. stops Kumoro from any app (Esc does too, and Esc twice closes it).
        if !HotKeyCenter.shared.register(id: 21, HotKeySpec(keyCode: 47, modifiers: 256 | 512), handler: { pressed in
            if pressed { MainActor.assumeIsolated { KumoroSession.shared.stopFromShortcut() } }
        }) {
            problems.append("⌘⇧. is already in use, so it can't stop Kumoro. Press Esc or use the stop button instead.")
        }
        AppState.shared.hotkeyProblems = problems
    }

    // MARK: menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.setAccessibilityLabel("Kumoro")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        if Edition.kumoroOnly {
            statusItem.button?.image = KumoroMenuBarIcon.image(listening: false)
            return
        }
        updateStatusIcon()
    }

    private var seenResults = 0
    private var thinkingSince: Date?
    private var hummed = false
    private var slowHinted = false
    private var escHotKeyOn = false

    /// While Kumoro is busy (listening, speaking, thinking, acting, drawing), Esc is a system hot key that stops it —
    /// works in every app without depending on key monitoring. Released the moment it's idle, so Esc is yours again.
    private func updateEscHotKey() {
        let app = AppState.shared
        let busy = app.speech.state != .idle || app.isGenerating || app.talkBusy || app.assistantWorking
            || app.drawingTask != nil || app.assistantLoop != nil || app.conversationActive
        guard busy != escHotKeyOn else { return }
        escHotKeyOn = busy
        if busy {
            _ = HotKeyCenter.shared.register(id: 90, HotKeySpec(keyCode: 53, modifiers: 0)) { pressed in
                if pressed { MainActor.assumeIsolated { _ = AppState.shared.escapeEverything() } }
            }
        } else {
            HotKeyCenter.shared.unregister(90)
        }
    }

    /// The menu bar eye: the mic while listening (so it's always clear the mic is on), otherwise the eye in the
    /// app's mood — red while it works on your screen, a blink with a soft tick when a result arrives.
    private func updateStatusIcon() {
        let app = AppState.shared
        let mood = app.eyeMood()
        if app.resultsArrived != seenResults {
            let first = seenResults == 0 && lastIcon.isEmpty
            seenResults = app.resultsArrived
            if !first { blinkStatusIcon() }
        }
        // "Hmm" once when something you asked out loud has been thinking for over 3 s.
        let voiceThinking = app.voiceState == .thinking || app.voiceState == .transcribing || (app.talkBusy && app.voiceState == .idle)
        if voiceThinking {
            if thinkingSince == nil { thinkingSince = Date(); hummed = false; slowHinted = false }
            // A drawing takes a while by nature, and you're watching it happen: no nudge then.
            if !slowHinted, app.drawingTask == nil, let t = thinkingSince, Date().timeIntervalSince(t) > 15 { slowHinted = true; app.slowModelHint() }
            if !hummed, let t = thinkingSince, Date().timeIntervalSince(t) > 3 {
                hummed = true
                if app.cursorBubble == nil { app.showBubble(KumoroPhrases.line(.thinking), seconds: 3) }
            }
        } else {
            thinkingSince = nil
        }
        let key = app.voiceState == .listening ? "mic" : mood.rawValue
        guard key != lastIcon else { return }
        lastIcon = key
        if app.voiceState == .listening {
            let img = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Kumoro: listening")
            img?.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.image = Self.statusEye(mood)
        }
        statusItem.button?.setAccessibilityLabel(app.assistantWorking ? "Kumoro: \(app.editMode ? "edit mode on" : "working on your screen")"
                                                 : "Kumoro: \(app.voiceState.rawValue)")
    }

    private static func statusEye(_ mood: EyeMood, open: CGFloat? = nil) -> NSImage {
        EyeDrawing.menuBarImage(open: open ?? (mood == .error ? 0.3 : max(mood.openness, mood == .asleep ? 0 : 0.55)),
                                smile: mood == .speaking, dilation: mood.pupil,
                                tint: mood == .working ? .systemRed : nil)
    }

    private func blinkStatusIcon() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { UISound.blink.play(); return }
        UISound.blink.play()
        let mood = AppState.shared.eyeMood()
        guard AppState.shared.voiceState != .listening else { return }
        statusItem.button?.image = Self.statusEye(mood, open: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self else { return }
            self.lastIcon = ""   // redraw the open eye on the next tick
            self.updateStatusIcon()
        }
    }

    /// A submenu listing every model by provider (✓ current, 👁 sees the screen). Picking one switches right away.
    private func modelMenu(title: String, current: ModelTarget?, forComputer: Bool) -> NSMenuItem {
        let app = AppState.shared
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if forComputer {
            let same = NSMenuItem(title: "Same as main model", action: #selector(pickComputerModel(_:)), keyEquivalent: "")
            same.target = self
            same.state = current == nil ? .on : .off
            sub.addItem(same)
            sub.addItem(.separator())
        }
        for choice in app.modelChoices {
            let header = NSMenuItem(title: choice.provider.name + (choice.provider.isLocal ? "" : " (external)"), action: nil, keyEquivalent: "")
            header.isEnabled = false
            sub.addItem(header)
            for m in choice.models where !forComputer || m.supportsVision == true {
                let t = ModelTarget(providerID: choice.provider.id, model: m.id)
                let it = NSMenuItem(title: "  " + m.id + (m.supportsVision == true ? "  👁" : ""),
                                    action: forComputer ? #selector(pickComputerModel(_:)) : #selector(pickModel(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = "\(t.providerID.uuidString)|\(t.model)"
                it.state = current == t ? .on : .off
                sub.addItem(it)
            }
        }
        sub.addItem(.separator())
        if let p = app.hiddenExternalProvider {
            let show = NSMenuItem(title: "Show \(p.name) models (allows external providers)", action: #selector(showExternalModels), keyEquivalent: "")
            show.target = self
            sub.addItem(show)
        }
        let refresh = NSMenuItem(title: "Refresh model list", action: #selector(refreshModelList), keyEquivalent: "")
        refresh.target = self
        sub.addItem(refresh)
        top.submenu = sub
        return top
    }

    private func target(from item: NSMenuItem) -> ModelTarget? {
        guard let s = item.representedObject as? String, let bar = s.firstIndex(of: "|"),
              let id = UUID(uuidString: String(s[..<bar])) else { return nil }
        return ModelTarget(providerID: id, model: String(s[s.index(after: bar)...]))
    }

    @objc private func pickModel(_ item: NSMenuItem) {
        guard let t = target(from: item) else { return }
        AppState.shared.useForEverything(t)
    }

    @objc private func pickComputerModel(_ item: NSMenuItem) {
        AppState.shared.useForComputer(target(from: item))
    }

    @objc private func showExternalModels() {
        AppState.shared.settings.allowExternalProviders = true
        Task { await AppState.shared.refreshModels() }
    }

    @objc private func openKumoroWindow() { KumoroApp.shared.showWindow() }
    @objc private func openKumoroLibrary() { KumoroApp.shared.openLibrary() }
    @objc private func openKumoroTools() { KumoroApp.shared.showWindow(.tools) }
    @objc private func openKumoroSettings() { KumoroApp.shared.showWindow(.settings) }
    @objc private func openKumoroAbout() { KumoroApp.shared.openPreferences(.about) }
    @objc private func openKumoroOnboarding() { KumoroApp.shared.openOnboarding() }

    @objc private func refreshModelList() { Task { await AppState.shared.refreshModels() } }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let app = AppState.shared
        menu.removeAllItems()
        if Edition.kumoroOnly || KumoroSession.shared.isActive {
            let agent = KumoroSession.shared
            menu.addItem(item(agent.isActive ? "Stop Kumoro   ⌥Space" : KumoroApp.spotlight ? "Open Spotlight Bar   ⌥Space" : "Start Listening   ⌥Space", #selector(toggleKumoro)))
            if agent.isActive {
                menu.addItem(item(agent.phase == .paused ? "Resume Kumoro" : "Pause Kumoro", #selector(pauseKumoro)))
            }
            if agent.isActive { menu.addItem(item("Type to Kumoro", #selector(openKumoroWindow))) }
            if !agent.isActive {
                menu.addItem(item("Open Library", #selector(openKumoroLibrary), key: "l"))
                menu.addItem(item("Tools", #selector(openKumoroTools)))
            }
            if agent.installingParakeet {
                let progress = NSMenuItem(title: "Installing the natural voice: \(Int(agent.parakeetPart * 100))%", action: nil, keyEquivalent: "")
                progress.isEnabled = false
                menu.addItem(progress)
            }
            menu.addItem(.separator())
            menu.addItem(item("Settings…", #selector(openKumoroSettings), key: ","))
            menu.addItem(item("Quit Kumoro", #selector(quit), key: "q"))
            return
        }
        let status = NSMenuItem(title: "Status: \(app.voiceState.rawValue)\(app.isGenerating ? " · generating" : "")", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(modelMenu(title: "Model: \(app.currentModel?.model ?? "none")", current: app.currentModel, forComputer: false))
        menu.addItem(modelMenu(title: "Clicking & typing: \(app.settings.computerUseTarget?.model ?? "same as main")",
                               current: app.settings.computerUseTarget, forComputer: true))
        menu.addItem(.separator())
        let agent = KumoroSession.shared
        menu.addItem(item(agent.isActive ? "End Kumoro Session   ⌥Space" : "Start Kumoro Session…   ⌥Space", #selector(toggleKumoro)))
        if agent.isActive {
            menu.addItem(item(agent.phase == .paused ? "Resume Kumoro" : "Pause Kumoro", #selector(pauseKumoro)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Open Companion Panel   \(app.settings.hotkeyToggle.display)", #selector(openHome)))
        menu.addItem(item(app.speech.isRecording ? "Stop Listening" : "Start Voice Input   (hold \(app.settings.hotkeyPushToTalk.display))", #selector(toggleVoice)))
        if app.speech.state == .speaking || app.speech.state == .paused { menu.addItem(item("Stop Speaking", #selector(stopSpeaking))) }
        let screen = NSMenuItem(title: "Ask About Screen", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.addItem(item("Front Window", #selector(captureFront)))
        sub.addItem(item("Select Region…   \(app.settings.hotkeyScreen.display)", #selector(captureRegion)))
        sub.addItem(item("Entire Display", #selector(captureDisplay)))
        screen.submenu = sub
        menu.addItem(screen)
        if app.settings.overlayEnabled { menu.addItem(item("Annotate Screen…", #selector(showOverlay))) }
        menu.addItem(item(app.conversationActive ? "End Conversation" : "Start Conversation   (double-tap \(app.settings.pushToTalkChord.title))", #selector(toggleConversation)))
        menu.addItem(item("Show Me on Screen…   \(app.settings.hotkeyGuide.display)", #selector(guideMe)))
        menu.addItem(item("Clear Screen Marks", #selector(clearMarks)))
        if app.settings.dictationEnabled {
            menu.addItem(item(app.handsFreeDictation ? "Stop Dictation" : "Start Hands-free Dictation   \(app.settings.hotkeyHandsFreeDictation.display)", #selector(toggleDictation)))
        }
        menu.addItem(item(app.settings.cursorDocked ? "Undock Companion Cursor" : "Dock Companion Cursor", #selector(toggleCursorDock)))
        menu.addItem(item(app.editMode ? "Exit Edit Mode" : "Edit Mode (let the assistant use the screen)…", #selector(toggleEditMode)))
        let coding = app.runningCodingJobs
        if !coding.isEmpty {
            let w = NSMenuItem(title: coding.count == 1 ? "Working on code…" : "Working on \(coding.count) code jobs…", action: nil, keyEquivalent: "")
            w.isEnabled = false
            menu.addItem(w)
        }
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openKumoroSettings), key: ","))
        menu.addItem(item("Quit Kumoro", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func openHome() { home.expand() }
    @objc private func toggleKumoro() { KumoroApp.shared.toggle() }
    @objc private func pauseKumoro() {
        let s = KumoroSession.shared
        if s.phase == .paused { Task { await s.resume() } } else { s.pause() }
    }
    @objc private func toggleVoice() { home.expand(); AppState.shared.toggleVoice() }
    @objc private func stopSpeaking() { AppState.shared.speech.stopSpeaking() }
    @objc private func captureFront() { Task { await AppState.shared.attachFrontWindow() } }
    @objc private func captureRegion() { Task { await AppState.shared.attachRegion() } }
    @objc private func captureDisplay() { Task { await AppState.shared.attachDisplay() } }
    @objc private func showOverlay() { Router.shared.showOverlay() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func guideMe() { AppState.shared.routeOverride = .screen; home.expand(focusComposer: true) }
    @objc private func clearMarks() { guide.hide() }
    @objc private func toggleEditMode() { AppState.shared.setEditMode(!AppState.shared.editMode) }
    @objc private func toggleConversation() { AppState.shared.toggleConversation() }
    @objc private func toggleDictation() { AppState.shared.toggleHandsFreeDictation() }
    @objc private func toggleCursorDock() { AppState.shared.settings.cursorDocked.toggle() }
}

// Developer aid: `--render-previews <dir>` draws the companion cursor and avatars to PNGs and exits.
if let i = CommandLine.arguments.firstIndex(of: "--render-previews"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated {
        let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        AppState.shared.settings.shinobiEyes = true   // show the patterns too (nothing is saved here)
        // Every mood of the eye, small and large, on dark and light (for design review).
        let looks: [EyeMood: CGVector] = [.idle: CGVector(dx: 0.6, dy: 0.3), .attentive: .zero, .thinking: CGVector(dx: -0.7, dy: -0.75),
                                          .needsYou: CGVector(dx: 1, dy: 0), .working: CGVector(dx: -0.3, dy: 0.4)]
        let sheet = VStack(alignment: .leading, spacing: 14) {
            ForEach([Color(white: 0.0), Color(white: 0.96)], id: \.self) { bg in
                HStack(alignment: .bottom, spacing: 18) {
                    ForEach(EyeMood.allCases, id: \.self) { m in
                        VStack(spacing: 6) {
                            EyeStill(mood: m, size: 96, look: looks[m] ?? .zero)
                            HStack(spacing: 6) {
                                EyeStill(mood: m, size: 16, look: looks[m] ?? .zero)
                                EyeStill(mood: m, size: 32, look: looks[m] ?? .zero)
                            }
                            Text(m.rawValue).font(.caption).foregroundStyle(bg == .black ? .white : .black)
                        }
                    }
                }
                .padding(16).background(bg)
            }
        }
        let bar = HStack(spacing: 14) {
            ForEach(EyeMood.allCases, id: \.self) { m in
                let img = EyeDrawing.menuBarImage(open: m == .asleep ? 0 : max(m.openness, 0.55), smile: m == .speaking,
                                                  dilation: m.pupil, tint: m == .working ? .systemRed : nil)
                Image(nsImage: img).renderingMode(m == .working ? .original : .template).foregroundStyle(.white)
            }
        }
        .padding(10).background(Color(white: 0.2))
        let br = ImageRenderer(content: bar); br.scale = 4
        if let img = br.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("menubar-eyes.png"))
        }
        // The notch in its collapsed states (nothing is saved: the app isn't bootstrapped here).
        @MainActor func island(_ configure: (HomePanelModel) -> Void) -> some View {
            let c = HomePanelController()
            c.model.notch = NotchGeometry(hasNotch: true, width: 185, height: 32)
            configure(c.model)
            return HomePanelView(model: c.model, controller: c)
                .frame(width: HomePanelController.collapsedSize.width + 60, height: 32)
        }
        let islands = VStack(alignment: .leading, spacing: 10) {
            ForEach(["idle", "revealed", "holding", "drop"], id: \.self) { k in
                HStack {
                    Text(k).font(.caption).foregroundStyle(.white).frame(width: 70, alignment: .leading)
                    island { m in
                        m.revealed = k == "revealed"
                        m.holding = k == "holding"
                        m.dropTargeted = k == "drop"
                    }
                }
            }
        }
        .padding(12).background(Color(white: 0.45))
        // Edge lighting while thinking / working, on the island and on the open panel.
        let glows = HStack(alignment: .top, spacing: 20) {
            ForEach([true, false], id: \.self) { think in
                VStack(spacing: 14) {
                    ZStack { NotchShape(flare: 7, bottom: 11).fill(Color.black)
                             EdgeGlow(shape: NotchShape(flare: 7, bottom: 11), colors: think ? EdgeGlow<Circle>.thinking : EdgeGlow<Circle>.working, time: 1.3) }
                        .frame(width: 360, height: 34)
                    ZStack { NotchShape(flare: 12, bottom: 24).fill(Color.black)
                             EdgeGlow(shape: NotchShape(flare: 12, bottom: 24), colors: think ? EdgeGlow<Circle>.thinking : EdgeGlow<Circle>.working, time: 2.1) }
                        .frame(width: 400, height: 240)
                }
            }
        }
        .padding(20).background(Color(white: 0.35))
        let gr = ImageRenderer(content: glows); gr.scale = 2
        if let img = gr.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("glow.png"))
        }
        let ir = ImageRenderer(content: islands); ir.scale = 2
        if let img = ir.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("notch.png"))
        }
        // Notch messages: what pops out when something finishes, and the red badge / live activity it tucks into.
        let shared = AppState.shared
        let samples = [
            NotchMessage(from: "Kumoro", symbol: "sparkles", eye: true, text: "Made the Sign up button green in Hero.tsx.", target: .coding(UUID())),
            NotchMessage(from: "Researcher", symbol: "checkmark.bubble.fill", text: "SQLite wins for this: one file, no server, fast enough for 10k rows.", kind: .done),
            NotchMessage(from: "Writer", symbol: "questionmark.bubble.fill", text: "has a question about “Q4 launch post”", kind: .needsYou),
            NotchMessage(from: "Codex", symbol: CodingAgentKind.codex.symbol, text: "Couldn't finish: You've hit your usage limit.", kind: .failed),
        ]
        let messages = VStack(spacing: 14) {
            ForEach(Array(samples.enumerated()), id: \.offset) { i, m in
                ZStack(alignment: .top) {
                    NotchShape(flare: 12, bottom: 24).fill(Color.black)
                    NotchMessageView(message: m, more: i == 1 ? 2 : 0, popped: true).padding(.top, 32)
                }
                .frame(width: 380, height: 32 + 62)
            }
        }
        .padding(16).background(Color(white: 0.55))
        let mr = ImageRenderer(content: messages); mr.scale = 2
        if let img = mr.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("notch-messages.png"))
        }
        shared.notchInbox = samples
        let badge = VStack(alignment: .leading, spacing: 10) { island { _ in } ; island { $0.revealed = true } }.padding(12).background(Color(white: 0.45))
        let bdr = ImageRenderer(content: badge); bdr.scale = 2
        if let img = bdr.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("notch-badge.png"))
        }
        shared.codingJobs = [CodingJob(agent: .claudeCode, request: "make it green", folder: URL(fileURLWithPath: "/tmp"), activity: "Editing Hero.tsx")]
        let live = VStack(alignment: .leading, spacing: 10) { island { _ in } }.padding(12).background(Color(white: 0.45))
        let lr = ImageRenderer(content: live); lr.scale = 2
        if let img = lr.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("notch-live.png"))
        }
        shared.codingJobs = []
        shared.notchInbox = []
        let er = ImageRenderer(content: sheet); er.scale = 2
        if let img = er.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("eyes.png"))
        }
        let app = AppState.shared
        app.showBubble("Researcher finished: SQLite pros and cons", seconds: 60)
        let previewFrame = CGRect(x: 0, y: 0, width: 280, height: 90)
        let motion = CursorMotion()
        motion.shown = true
        motion.tip = NSPoint(x: 4, y: previewFrame.maxY - 4)   // top-left of the preview (AppKit y points up)
        let view = HStack(spacing: 24) {
            ForEach(0..<Palette.cursor.count, id: \.self) { c in
                CursorGlyph(style: .wisp, color: Palette.cursor[c].color, animated: false).frame(width: 23, height: 23)
            }
            ForEach(CursorStyle.allCases) { s in
                CursorGlyph(style: s, color: Palette.cursor[0].color, animated: false).frame(width: 20, height: 20)
            }
            CursorCompanionView(screenFrame: previewFrame, motion: motion).frame(width: 280, height: 90)
            ForEach(Array([AgentAvatar.Mood.idle, .working, .waiting, .happy, .worried, .dozing].enumerated()), id: \.offset) { i, m in
                AgentFace(color: Palette.avatars[i], mood: m, size: 44)
            }
        }
        .padding(20)
        .background(Color(white: 0.16))
        let chars = VStack(alignment: .leading, spacing: 10) {
            ForEach(AnimeCharacter.allCases) { c in
                HStack(spacing: 10) {
                    Text(c.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).frame(width: 80, alignment: .leading)
                    ForEach(Array([AgentAvatar.Mood.idle, .working, .happy, .worried, .dozing].enumerated()), id: \.offset) { _, m in
                        AnimeAvatar(character: c, mood: m, size: 64)
                    }
                    AnimeAvatar(character: c, mood: .idle, size: 28)
                }
            }
        }.padding(20).background(Color(white: 0.16))
        let cr = ImageRenderer(content: chars); cr.scale = 1.5
        if let img = cr.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("characters.png"))
        }
        let r = ImageRenderer(content: view)
        r.scale = 2
        if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("cursor-preview.png"))
        }
        // Kumoro: the orb in every phase and the caption styles, on dark and light (for design review).
        let phases: [KumoroPhase] = [.ready, .listening, .thinking, .working, .pointing, .awaitingApproval, .paused]
        let kumoro = VStack(alignment: .leading, spacing: 0) {
            ForEach([Color(white: 0.08), Color(white: 0.95)], id: \.self) { bg in
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 22) {
                        ForEach(phases, id: \.self) { p in
                            VStack(spacing: 8) {
                                KumoroOrb(phase: p, level: p == .listening ? 0.6 : 0, size: 46)
                                Text(p.pill).font(.system(size: 11.5, weight: .medium))
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .foregroundStyle(bg == Color(white: 0.08) ? .white : .black)
                            }.frame(width: 92)
                        }
                    }
                    KumoroSubtitle(text: "Opening Poki and searching for Stickman Hook.", tag: nil,
                                    background: .black.opacity(0.72), foreground: .white)
                    KumoroSubtitle(text: "Book the table for Friday?", tag: "Say yes or no",
                                    background: .black.opacity(0.72), foreground: .white)
                    HStack(alignment: .top, spacing: 16) {
                        ForEach([false, true], id: \.self) { open in
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Dark mode is on and email notifications are off.").font(.system(size: 14.5))
                                ActivityList(lines: KumoroSession.activitySummary(["Click “Dark mode”", "Click “Email notifications”",
                                                                                    "Press tab", "Press tab", "Press tab"]), total: 5, open: open)
                            }
                            .padding(12).frame(width: 330, alignment: .leading)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(bg == Color(white: 0.08) ? .white : .black)
                        }
                    }
                }
                .padding(24).frame(width: 830, alignment: .leading).background(bg)
            }
        }
        let rs = ImageRenderer(content: kumoro)
        rs.scale = 2
        if let img = rs.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("kumoro-states.png"))
        }
    }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
    let dir = URL(fileURLWithPath: i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : FileManager.default.currentDirectoryPath)
    // Needs a real AppKit run loop: SwiftUI's ImageRenderer syncs with the main thread.
    NSApplication.shared.setActivationPolicy(.prohibited)
    let only = i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : nil
    Task { @MainActor in exit(await SelfTest.run(outDir: dir, only: only)) }
    NSApplication.shared.run()
}

MainActor.assumeIsolated { KumoroSelfInstall.runIfNeeded() }
let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
