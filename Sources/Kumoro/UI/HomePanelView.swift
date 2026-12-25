import AppKit
import SwiftUI

struct HomePanelView: View {
    @Bindable var model: HomePanelModel
    let controller: HomePanelController
    @Bindable var app = AppState.shared
    @State private var search = ""
    @State private var hoveredAgent: UUID?
    @State private var sidebarVisible = true

    /// Something is waiting on your yes or an answer.
    private var needsYou: Bool { app.pendingConfirm != nil || app.pendingClarification != nil }
    private var voiceLive: Bool { app.voiceState != .idle || app.conversationActive }
    /// Something happening right now that's worth full ears: talking, thinking, agents at work or waiting for you,
    /// a timer, meeting notes, or a result that just arrived (for a few seconds). Unread results alone don't count:
    /// idle, the island is just the notch.
    private var hasActivity: Bool {
        voiceLive || !app.runningCodingJobs.isEmpty || app.isGenerating || app.talkBusy || app.meetingNotesActive || timer != nil
            || app.showingNewResult || model.dropTargeted || model.holding
    }
    /// The eye always lives in the notch (a small ear, with the amber dot / unread count); it only hides for a
    /// full-screen app (HomePanelController). Activity widens the ears.
    private var islandActive: Bool { true }
    private var earWidth: CGFloat { hasActivity ? NotchGeometry.ear : NotchGeometry.revealEar }
    /// The edge light's colors while it's thinking or working, nil when idle.
    private var thinkingGlow: [Color]? {
        if app.assistantWorking { return EdgeGlow<Circle>.working }
        let thinking = app.isGenerating || app.talkBusy || app.voiceState == .thinking || app.voiceState == .transcribing
        return thinking ? EdgeGlow<Circle>.thinking : nil
    }
    /// Something you turned on can't run: an amber dot on the ear until it's fixed (details in the peek).
    private var hasIssue: Bool { !app.healthIssues.isEmpty }
    /// A timer or alarm within the hour: counts down in the trailing ear.
    private var timer: ScheduledAlarm? { app.nextTimer() }

    private var shellSize: CGSize {
        switch model.mode {
        case .collapsed:
            let n = model.notch
            if n.hasNotch {
                return CGSize(width: n.width + earWidth * 2 + flare * 2, height: n.height)
            }
            return CGSize(width: (hasActivity || model.dropTargeted || model.holding ? 260 : 150) + flare * 2, height: n.height)
        case .message: return HomePanelController.messageSize
        case .peek: return CGSize(width: HomePanelController.peekSize.width, height: HomePanelController.peekSize.height)
        case .expanded: return CGSize(width: HomePanelController.expandedSize.width, height: HomePanelController.expandedSize.height)
        }
    }

    private var radius: CGFloat { model.mode == .collapsed ? min(11, model.notch.height / 2) : 24 }
    /// The little inward curves where the island meets the top edge of the screen.
    private var flare: CGFloat { model.mode == .collapsed ? 7 : 12 }

    var body: some View {
        // One black, notch-continuous shape that springs between capsule, peek and panel.
        // The window is resized instantly around it, so the motion itself is pure Core Animation.
        let shape = NotchShape(flare: flare, bottom: radius)
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            Group {
                switch model.mode {
                case .collapsed: collapsed.transition(.opacity)
                case .message:
                    Group {
                        if let q = app.pendingQuestion { NotchQuestionView(question: q, answer: { app.answerQuestion(q.id, $0) }, mode: app.settings.codingAgentAccess, setMode: { app.setCodingAccess($0, answering: q) }) }
                        else { NotchMessageView(message: app.notchMessage, more: max(0, app.unseenMessages.count - 1)) }
                    }
                    .padding(.top, model.notch.height)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                case .peek: PeekView(controller: controller).padding(.top, model.notch.height)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                case .expanded: expanded.padding(.top, model.notch.height)
                        .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                }
            }
        
            // A question that arrives while the notch is open or peeking is shown on top, so it's never hidden.
            if model.mode == .peek || model.mode == .expanded, let q = app.pendingQuestion {
                NotchQuestionView(question: q, answer: { app.answerQuestion(q.id, $0) }, mode: app.settings.codingAgentAccess, setMode: { app.setCodingAccess($0, answering: q) })
                    .padding(.top, model.notch.height + 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: shellSize.width, height: shellSize.height)
        .clipShape(shape)
        // Thinking: light runs around the island's edge (red while it works on your screen). No sound.
        .overlay { if thinkingGlow != nil { EdgeGlow(shape: shape, colors: thinkingGlow!) } }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: islandActive)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: earWidth)
        .shadow(color: .black.opacity(model.mode == .collapsed ? 0 : 0.35), radius: 18, y: 8)
        .contentShape(shape)
        .onHover { controller.hover($0) }
        // Drop files or text on the notch to ask about them.
        .onDrop(of: [.fileURL, .url, .plainText], delegate: NotchDropDelegate(model: model) { files, text in
            app.droppedOnNotch(files: files, text: text)
        })
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: collapsed capsule

    private var collapsed: some View {
        Group {
            if model.notch.hasNotch { island } else { pill }
        }
        // Click to open; press and hold to talk, let go to send (handled by HomePanelController, which sees the
        // first press even when Kumoro isn't the active app).
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Open Kumoro. \(statusText)")
        .accessibilityHint("Press and hold to talk.")
        .accessibilityAction { controller.expand(focusComposer: true) }
    }

    /// The leading ear's face: voice bars while listening/speaking, else the eye (with the recording and health dots).
    @ViewBuilder private func face(size: CGFloat) -> some View {
        if model.dropTargeted {
            Image(systemName: "tray.and.arrow.down.fill").font(.system(size: size * 0.8)).foregroundStyle(.white)
        } else if voiceLive && (app.voiceState == .listening || app.voiceState == .speaking) {
            VoiceBars(color: app.voiceState == .listening ? .red : Palette.cursor[app.settings.cursorColor % Palette.cursor.count].color)
        } else {
            KumoroEye(size: size, hovering: model.revealed || model.holding)
                .overlay(alignment: .topTrailing) { if hasIssue { HealthDot().offset(x: 3, y: -2) } }
                .overlay(alignment: .bottomTrailing) {
                    if app.meetingNotesActive {
                        Circle().fill(Color.red).frame(width: 6, height: 6).overlay(Circle().stroke(Color.black, lineWidth: 1))
                            .offset(x: 3, y: 2).help("Taking meeting notes")
                    }
                }
        }
    }

    /// Dynamic-Island style: status lives in the “ears” either side of the camera notch.
    private var island: some View {
        HStack(spacing: 0) {
            // Leading ear: the eye (or voice).
            HStack {
                if islandActive { face(size: 16) }   // no hidden eye animating behind a closed ear
                Spacer(minLength: 0)
            }
            .padding(.leading, earWidth > NotchGeometry.revealEar ? 14 : 11)
            .frame(width: earWidth)
            .opacity(islandActive ? 1 : 0)
            Color.clear.frame(width: model.notch.width)   // the camera
            // Trailing ear: a drop hint, who's working (with progress), a countdown, or unread results.
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                if model.dropTargeted {
                    Text("Ask").font(.caption.weight(.semibold))
                } else if model.holding {
                    Text("Talk").font(.caption.weight(.semibold)).foregroundStyle(.red)
                } else if let job = app.runningCodingJobs.last {
                    Text(job.activity).font(.system(size: 9, weight: .medium)).lineLimit(1).opacity(0.75)
                        .frame(maxWidth: 62, alignment: .trailing)
                        .help(job.activity)
                } else if let timer {
                    Label { Text(timerInterval: Date()...max(Date(), timer.fireAt), countsDown: true).monospacedDigit() }
                        icon: { Image(systemName: "timer") }
                        .font(.caption.weight(.semibold)).labelStyle(.titleAndIcon).lineLimit(1)
                        .foregroundStyle(.orange)
                        .help(timer.message)
                } else if newsCount > 0 {
                    InstaBadge(count: newsCount, symbol: app.notchMessage?.symbol ?? "bubble.left.fill",
                               small: earWidth <= NotchGeometry.revealEar)
                        .accessibilityLabel("\(newsCount) new")
                }
                if needsYou { Circle().fill(Color.orange).frame(width: 7, height: 7) }
            }
            .padding(.trailing, earWidth > NotchGeometry.revealEar ? 14 : 8)
            .frame(width: earWidth)
            .opacity(islandActive ? 1 : 0)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .help("\(statusText) — hover for details, click to open, hold to talk (\(app.settings.hotkeyToggle.display))")
    }

    /// Screens without a notch: a small pill in the menu bar, with the same eye, activities and gestures.
    private var pill: some View {
        HStack(spacing: 8) {
            face(size: 14)
            Text(model.dropTargeted ? "Drop to ask" : model.holding ? "Listening — let go to send" : statusText)
                .font(.caption.weight(.medium)).lineLimit(1)
                .contentTransition(.opacity)
            Spacer(minLength: 0)
            if let timer, app.runningCodingJobs.isEmpty {
                Text(timerInterval: Date()...max(Date(), timer.fireAt), countsDown: true).monospacedDigit()
                    .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
            } else if newsCount > 0 {
                InstaBadge(count: newsCount, symbol: app.notchMessage?.symbol ?? "bubble.left.fill", small: true)
                    .accessibilityLabel("\(newsCount) new")
            } else {
                Text(app.settings.hotkeyToggle.display).font(.caption2).opacity(0.6)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .animation(.easeInOut(duration: 0.2), value: statusText)
        .help("Open Kumoro (\(app.settings.hotkeyToggle.display)) — hold to talk")
    }

    /// New since you last opened Kumoro: finished results, agents waiting on you, and coding changes.
    private var newsCount: Int { app.notchUnread }

    private var statusText: String {
        let voice = app.voiceState
        if voice == .idle, !app.conversationActive, let issue = app.healthIssues.first, app.runningCodingJobs.isEmpty, newsCount == 0 {
            return issue.text
        }
        if app.conversationActive { return voice == .speaking ? "Speaking" : voice == .listening ? "Listening — just talk" : "Conversation" }
        if voice != .idle { return app.voiceMode == .dictation && voice == .listening ? "Dictating" : voice.rawValue }
        if app.settings.cursorDocked || !app.settings.cursorEnabled, let b = app.cursorBubble { return b }
        if let job = app.runningCodingJobs.last { return "Working — \(job.activity.prefix(1).lowercased() + job.activity.dropFirst())" }
        if needsYou { return "Waiting for your answer" }
        if newsCount > 0 { return "Results ready" }
        return "Ask"
    }

    // MARK: expanded

    private var expanded: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                sidebar.frame(width: 250)
                Divider()
            }
            main
        }
        .overlay(alignment: .bottomTrailing) { resizeHandle }
    }

    @State private var dragStart: CGSize?

    /// Drag to resize (grows evenly from the notch); double-click resets. Size is remembered.
    private var resizeHandle: some View {
        Image(systemName: "arrow.down.right.and.arrow.up.left")
            .font(.system(size: 9, weight: .bold))
            .rotationEffect(.degrees(90))
            .foregroundStyle(.white.opacity(0.35))
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let start = dragStart ?? CGSize(width: app.settings.homeWidth, height: app.settings.homeHeight)
                    dragStart = start
                    // Centered under the notch, so horizontal drags grow both sides.
                    app.settings.homeWidth = min(1600, max(640, start.width + v.translation.width * 2))
                    app.settings.homeHeight = min(1100, max(440, start.height + v.translation.height))
                    controller.resized()
                }
                .onEnded { _ in dragStart = nil })
            .onTapGesture(count: 2) {
                app.settings.homeWidth = 880; app.settings.homeHeight = 580
                controller.resized()
            }
            .help("Drag to resize · double-click to reset")
            .accessibilityLabel("Resize panel")
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                KumoroEye(size: 20)
                Text("Kumoro").font(.headline)
                Spacer()
                Button { sidebarVisible = false } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(.borderless).help("Hide sidebar").accessibilityLabel("Hide sidebar")
            }
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search conversations", text: $search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                Button { app.newConversation() } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(.borderless).help("New conversation").accessibilityLabel("New conversation")
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(filteredConversations) { c in conversationRow(c) }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button { controller.collapse(); Router.shared.openSettings(.general) } label: { Image(systemName: "gearshape") }
                    .help("Settings").accessibilityLabel("Settings")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
    }

    private var filteredConversations: [Conversation] {
        let all = app.conversations.sorted { $0.updatedAt > $1.updatedAt }
        guard !search.isEmpty else { return all }
        let q = search.lowercased()
        return all.filter { $0.title.lowercased().contains(q) }
    }

    private func conversationRow(_ c: Conversation) -> some View {
        let selected = app.currentConversationID == c.id
        return Button { app.currentConversationID = c.id } label: {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left").foregroundStyle(.secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.callout.weight(.medium)).lineLimit(1)
                    Text(c.updatedAt, style: .relative).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(selected ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Clear conversation", role: .destructive) { app.deleteConversation(c.id) } }
        .accessibilityLabel("Conversation: \(c.title)")
    }

    @ViewBuilder private var main: some View { chatMain }

    private var chatMain: some View {
        VStack(spacing: 0) {
            topBar
            ZStack(alignment: .trailing) {
                VStack(spacing: 10) {
                    content
                    ComposerView(compact: true, focusTrigger: model.focusComposer)
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
        }
    }

    private var topBar: some View {
        HStack {
            if !sidebarVisible {
                Button { sidebarVisible = true } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(.borderless).help("Show sidebar").accessibilityLabel("Show sidebar")
            }
            Spacer()
            Spacer()
            Button { controller.collapse() } label: { Image(systemName: "xmark") }
                .help("Dismiss (Esc)").accessibilityLabel("Dismiss")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ViewBuilder private var content: some View {
        if app.currentConversation?.messages.isEmpty ?? true {
            hero
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if let c = app.currentConversation {
                            ForEach(c.messages.suffix(12)) { m in MessageRow(message: m, conversationID: c.id, compact: true).id(m.id) }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                }
                .onChange(of: app.currentConversation?.messages.last?.text) { proxy.scrollTo("bottom") }
                .onChange(of: app.currentConversation?.messages.count) { proxy.scrollTo("bottom") }
                .onAppear { proxy.scrollTo("bottom") }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var pttLabel: String {
        app.settings.modifierPushToTalk && AXIsProcessTrusted() ? app.settings.pushToTalkChord.title : app.settings.hotkeyPushToTalk.display
    }

    private var hero: some View {
        VStack(spacing: 14) {
            Spacer()
            KumoroEye(size: 96)
            Text(app.greeting).font(.title2.weight(.semibold))
            Text("Hold \(pttLabel) and tell me what you need — or type it.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button { app.toggleVoice() } label: {
                    Label(app.speech.isRecording ? "Listening — click to stop" : "Hold \(pttLabel) to talk",
                          systemImage: app.speech.isRecording ? "waveform" : "mic.fill")
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(LinearGradient(colors: [Color(red: 0.36, green: 0.55, blue: 1.0), Color(red: 0.62, green: 0.36, blue: 0.98)],
                                                   startPoint: .leading, endPoint: .trailing), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(app.speech.isRecording ? "Stop listening" : "Start talking")
                Button { model.focusComposer += 1 } label: {
                    Label("Type…", systemImage: "keyboard")
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Type a message")
            }
            if app.settings.quickTarget == nil {
                Label("No local model found. Start LM Studio’s server or Ollama.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Hover peek: agents, what they're doing, and the latest files they saved.
struct PeekView: View {
    let controller: HomePanelController
    let app = AppState.shared
    @State private var playing: String?

    static let maxIssues = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                KumoroEye(size: 16, hovering: true)
                Text(app.greeting).font(.callout.weight(.semibold))
                Spacer()
                Button("Open") { controller.expand() }.controlSize(.small)
            }
            let issues = app.healthIssues
            if !issues.isEmpty { healthStrip(issues) }
            glance
            Spacer(minLength: 0)
        }
        .padding(12)
        .contentShape(Rectangle())
        .onTapGesture { controller.expand() }
        .task { playing = await AppState.nowPlaying() }
    }

    /// How many at-a-glance lines the peek will show (for its height): meeting, last answer (two lines), music.
    static func glanceRows(_ app: AppState) -> Int {
        app.peekCodingJobs.count * 2 + (app.nextMeeting() != nil ? 1 : 0) + (app.lastAnswer != nil ? 2 : 0)
            + (NSWorkspace.shared.runningApplications.contains { ["com.spotify.client", "com.apple.Music"].contains($0.bundleIdentifier ?? "") } ? 1 : 0)
    }

    /// The next meeting, the last answer and what's playing, one line each.
    @ViewBuilder private var glance: some View {
        let meeting = app.nextMeeting()
        let answer = app.lastAnswer
        let coding = app.peekCodingJobs
        if meeting != nil || answer != nil || playing != nil || !coding.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(coding) { job in CodingJobRow(job: job) }
                if let meeting {
                    Button {
                        if let link = CalendarBridge.meetingLink(meeting) { NSWorkspace.shared.open(link) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "calendar").foregroundStyle(.orange)
                            Text(meeting.title ?? "Meeting").lineLimit(1)
                            Spacer(minLength: 4)
                            Text(meeting.startDate <= Date() ? "now" : meeting.startDate.formatted(date: .omitted, time: .shortened))
                                .foregroundStyle(.secondary)
                            if CalendarBridge.meetingLink(meeting) != nil { Image(systemName: "video.fill").foregroundStyle(.green) }
                        }
                        .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .help(CalendarBridge.meetingLink(meeting) != nil ? "Join" : "Next meeting")
                }
                if let answer {
                    Button { controller.expand() } label: {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "text.bubble").foregroundStyle(.secondary)
                            Text(answer.text.replacingOccurrences(of: "\n", with: " ")).lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .help("Last answer — click to open")
                }
                if let playing {
                    HStack(spacing: 6) {
                        Image(systemName: "music.note").foregroundStyle(.pink)
                        Text(playing).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.caption)
                    .accessibilityLabel("Now playing: \(playing)")
                }
            }
        }
    }

    /// One line per thing that can't run, with the one click that fixes it.
    private func healthStrip(_ issues: [HealthIssue]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(issues.prefix(Self.maxIssues)) { issue in
                HStack(alignment: .top, spacing: 8) {
                    HealthDot().padding(.top, 4)
                    Text(issue.text).font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(issue.fixTitle) { app.fixHealth(issue) }.controlSize(.small)
                    if issue.dismissible {
                        Button { app.dismissHealth(issue) } label: { Image(systemName: "xmark").font(.caption2) }
                            .buttonStyle(.borderless).help("Dismiss").accessibilityLabel("Dismiss")
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if issues.count > Self.maxIssues {
                Button("\(issues.count - Self.maxIssues) more — run a health check") {
                    controller.expand()
                    Task { _ = await app.handlePowerCommand("health check") { _ in } }
                }
                .buttonStyle(.plain).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Drops on the notch: files first (asked for as file URLs, so a Finder drag of a text file comes as the file, not
/// its contents), otherwise links or text.
struct NotchDropDelegate: DropDelegate {
    let model: HomePanelModel
    let done: @MainActor ([URL], String?) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        model.mode != .expanded && info.hasItemsConforming(to: [.fileURL, .url, .plainText])
    }
    func dropEntered(info: DropInfo) { model.dropTargeted = true }
    func dropExited(info: DropInfo) { model.dropTargeted = false }

    func performDrop(info: DropInfo) -> Bool {
        model.dropTargeted = false
        guard validateDrop(info: info) else { return false }
        let fileProviders = info.itemProviders(for: [.fileURL])
        NotchDrop.load(files: fileProviders, other: fileProviders.isEmpty ? info.itemProviders(for: [.url, .plainText]) : [], done: done)
        return true
    }
}

enum NotchDrop {
    @MainActor static func load(files: [NSItemProvider], other: [NSItemProvider], done: @escaping @MainActor ([URL], String?) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = [], texts: [String] = []
        for p in files {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        for p in other {
            group.enter()
            if p.canLoadObject(ofClass: URL.self) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { lock.lock(); url.isFileURL ? urls.append(url) : texts.append(url.absoluteString); lock.unlock() }
                    group.leave()
                }
            } else {
                _ = p.loadObject(ofClass: String.self) { str, _ in
                    if let str { lock.lock(); texts.append(str); lock.unlock() }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { done(urls, texts.isEmpty ? nil : texts.joined(separator: "\n\n")) }
        }
    }
}

/// Edge lighting, in the spirit of Siri's glow: soft light in several colors flowing around the island's outline —
/// a thin bright rim, a wider bloom just inside it, and a slow breath. A steady rim with Reduce Motion.
struct EdgeGlow<S: Shape>: View {
    let shape: S
    let colors: [Color]
    var time: Double? = nil   // fixed time for previews
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var thinking: [Color] {
        [Color(red: 0.35, green: 0.78, blue: 1.0), Color(red: 0.48, green: 0.38, blue: 1.0), Color(red: 1.0, green: 0.37, blue: 0.62),
         Color(red: 1.0, green: 0.62, blue: 0.26), Color(red: 0.35, green: 0.78, blue: 1.0)]
    }
    static var working: [Color] {
        [Color(red: 1.0, green: 0.25, blue: 0.3), Color(red: 1.0, green: 0.55, blue: 0.2), Color(red: 1.0, green: 0.3, blue: 0.6),
         Color(red: 1.0, green: 0.25, blue: 0.3)]
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || time != nil)) { ctx in
            let t = time ?? ctx.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees(reduceMotion ? 30 : (t * 75).truncatingRemainder(dividingBy: 360))
            let breath = reduceMotion ? 0.85 : 0.75 + 0.25 * (sin(t * 2.2) + 1) / 2
            let gradient = AngularGradient(colors: colors, center: .center, angle: angle)
            ZStack {
                shape.stroke(gradient, lineWidth: 14).blur(radius: 10).opacity(0.55 * breath)   // bloom
                shape.stroke(gradient, lineWidth: 5).blur(radius: 2.5).opacity(0.85 * breath)   // glow
                shape.stroke(gradient, lineWidth: 1.5)                                              // rim
                shape.stroke(Color.white.opacity(0.35 * breath), lineWidth: 0.5)                    // highlight
            }
            .clipShape(shape)   // light stays inside the island's edge
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The amber "something needs fixing" dot.
struct HealthDot: View {
    var body: some View {
        Circle().fill(Color.orange).frame(width: 7, height: 7)
            .overlay(Circle().stroke(Color.black, lineWidth: 1))
            .accessibilityLabel("Needs attention")
    }
}

/// Live voice activity bars for the notch capsule.
struct VoiceBars: View {
    var color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let h = reduceMotion ? 0.6 : 0.35 + 0.65 * abs(sin(t * (5.5 + Double(i) * 1.3) + Double(i)))
                    Capsule().fill(color).frame(width: 2.5, height: 14 * h)
                }
            }
            .frame(width: 18, height: 14)
        }
        .accessibilityHidden(true)
    }
}
