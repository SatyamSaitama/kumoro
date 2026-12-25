import AppKit
import SwiftUI

enum KumoroPane: String, CaseIterable, Identifiable {
    case new = "New session", code = "Code review", tools = "Tools"
    case rules = "Rules", activity = "Activity", usage = "Usage", settings = "Settings"
    var id: String { rawValue }
    var title: String { rawValue }
    var symbol: String {
        switch self {
        case .new: "square.and.pencil"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .tools: "square.grid.2x2"
        case .rules: "repeat"
        case .activity: "clock.arrow.circlepath"
        case .usage: "chart.bar"
        case .settings: "gearshape"
        }
    }
}

@MainActor @Observable
final class KumoroNav {
    static let shared = KumoroNav()
    var pane: KumoroPane = .new
    var draft = ""
    var scope: KumoroScope
    var project: URL?
    var edits = false
    var agent: CodingAgentKind?
    var dictating = false
    var submitting = false
    var error: String?
    var focus = 0
    private let defaults: UserDefaults
    private(set) var projects: [String] {
        didSet { defaults.set(projects, forKey: "kumoro.projects") }
    }

    init(defaults: UserDefaults = .standard, scope: KumoroScope? = nil) {
        self.defaults = defaults
        self.scope = scope ?? KumoroApp.defaultScope()
        projects = defaults.stringArray(forKey: "kumoro.projects") ?? []
    }

    var accessWarning: String? {
        guard project != nil, let selectedAgent else { return nil }
        return Self.accessWarning(for: selectedAgent, edits: edits)
    }

    static func accessWarning(for kind: CodingAgentKind, edits: Bool) -> String? {
        guard !edits, kind == .openCode else { return nil }
        return "OpenCode can’t enforce read-only access. Choose another agent or allow project edits."
    }

    func useScreen(_ target: KumoroScope) {
        scope = target
        edits = false
        project = nil
        error = nil
        pane = .new
        focus += 1
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose project"
        if panel.runModal() == .OK, let url = panel.url { selectProject(url) }
    }

    private func available(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    func selectProject(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard available(url) else {
            error = "This folder is unavailable. Choose the project again."
            pane = .new
            return
        }
        projects = Array(([path] + projects.filter { $0 != path }).prefix(10))
        project = url.standardizedFileURL
        edits = false
        pane = .new
        error = nil
        focus += 1
    }

    func forget(_ path: String) {
        projects.removeAll { $0 == path }
        if project?.path == path { useScreen(KumoroApp.defaultScope()) }
    }

    func reuse(_ text: String) {
        useScreen(KumoroApp.defaultScope())
        draft = text
    }

    var agents: [CodingAgentKind] {
        AppState.shared.settings.enabledCodingAgents.filter { CodingAgents.path(for: $0) != nil }
    }

    var selectedAgent: CodingAgentKind? {
        if let agent, agents.contains(agent) { return agent }
        return agents.first
    }

    func submitProject() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let folder = project, !text.isEmpty, !submitting else { return }
        guard available(folder) else {
            error = "This project is unavailable. Choose the folder again."
            return
        }
        guard let kind = selectedAgent else { Router.shared.openSettings(.integrations); return }
        guard Self.accessWarning(for: kind, edits: edits) == nil else { return }
        let app = AppState.shared
        guard !app.runningCodingJobs.contains(where: { $0.folder == folder }) else {
            error = "A task is already running in this project. See Code review."
            return
        }
        error = nil
        submitting = true
        defer { submitting = false }
        let previous = app.codingJobs.last?.id
        let target = CodingTarget(kind: kind, intent: edits ? .task : .question)
        await app.sendToCodingAgent(text, target: target, fromVoice: false, folder: folder)
        if let job = app.codingJobs.last, job.id != previous, job.folder == folder {
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            pane = .code
        } else { error = "The task didn’t start. Your draft is still here." }
    }
}

struct KumoroHomeView: View {
    @Bindable var session: KumoroSession
    @Bindable private var nav = KumoroNav.shared
    @Bindable private var app = AppState.shared
    @State private var sidebar = true
    @State private var searching = false
    @State private var query = ""
    @State private var showDetails = false
    @FocusState private var searchFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            if sidebar {
                side.frame(width: 216)
                    .background(.ultraThinMaterial, ignoresSafeAreaEdges: .all)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                Divider().opacity(0.45).ignoresSafeArea()
            }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { sidebar.toggle() } } label: {
                        Image(systemName: "sidebar.left").frame(width: 22, height: 24)
                    }
                    .help("Toggle sidebar").keyboardShortcut("s", modifiers: [.command, .control])
                    if nav.pane != .new {
                        Text(nav.pane.title)
                            .font(.headline).lineLimit(1).foregroundStyle(.primary)
                    }
                    Spacer()
                    Button {
                        KumoroApp.shared.showWindow()
                    } label: {
                        Label("Launcher", systemImage: "magnifyingglass")
                            .font(.callout)
                    }
                    .help("Open floating Launcher (⌥Space)")
                    if session.isActive {
                        Button { nav.pane = .new } label: { Label(session.phase.pill, systemImage: "waveform") }
                            .foregroundStyle(Color.accentColor)
                        Button("End session") { Task { await session.end(reason: nil) } }
                    }
                    Button { showDetails.toggle() } label: {
                        Image(systemName: "sidebar.right").frame(width: 22, height: 24)
                    }
                    .help("Session details").popover(isPresented: $showDetails, arrowEdge: .bottom) {
                        KumoroDetails(session: session) { pane in showDetails = false; open(pane) }
                    }
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .padding(.horizontal, 17).frame(height: 36)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background((scheme == .dark ? Color(white: 0.115) : .white).ignoresSafeArea())
        }
        .frame(minWidth: 850, minHeight: 548)
        .task { await session.refreshCodexModels() }
    }

    @ViewBuilder private var detail: some View {
        switch nav.pane {
        case .new: KumoroStartView(session: session)
        case .code: KumoroCodeView(session: session)
        case .tools: KumoroToolsView(session: session)
        case .activity: KumoroActivityView(session: session)
        // These open Kumoro Settings instead of a pane.
        case .rules, .usage, .settings: EmptyView()
        }
    }

    private var side: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Kumoro").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button {
                    searching.toggle()
                    if !searching { query = "" }
                    searchFocus = searching
                } label: { Image(systemName: searching ? "xmark" : "magnifyingglass").frame(width: 24, height: 24) }
                    .foregroundStyle(.secondary).help("Search projects and recents").keyboardShortcut("f")
            }
            .padding(.horizontal, 16).frame(height: 42)
            if searching {
                TextField("Search", text: $query)
                    .textFieldStyle(.roundedBorder).focused($searchFocus)
                    .onExitCommand { query = ""; searching = false }
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach([KumoroPane.new, .code, .tools, .rules, .activity]) { pane in
                        navigation(pane)
                    }
                    HStack {
                        Text("Projects").fontWeight(.medium)
                        Spacer()
                        Button { nav.chooseProject() } label: { Image(systemName: "folder.badge.plus").frame(width: 22, height: 20) }
                            .help("Choose project").keyboardShortcut("o").disabled(session.isActive)
                    }
                    .foregroundStyle(.secondary).padding(.horizontal, 9).padding(.top, 20).padding(.bottom, 4)
                    history
                }
                .padding(.horizontal, 9)
            }
            HStack {
                navigation(.settings)
                Button { open(.usage) } label: { Image(systemName: "chart.bar").frame(width: 28, height: 30) }
                    .foregroundStyle(.secondary).help("Usage")
            }.padding(10)
        }
        .font(.system(size: 13))
        .buttonStyle(.plain)
    }

    private func navigation(_ pane: KumoroPane) -> some View {
        KumoroSideButton(title: pane == .new && session.isActive ? "Live session" : pane.title, symbol: pane.symbol,
                          selected: nav.pane == pane && (pane != .new || nav.project == nil)) {
            open(pane)
        }
    }

    private func open(_ pane: KumoroPane) {
        switch pane {
        case .new: nav.useScreen(KumoroApp.defaultScope())
        case .settings, .usage, .rules: KumoroApp.shared.showWindow(pane)
        case .code, .tools, .activity: nav.pane = pane
        }
    }

    private func matches(_ name: String) -> Bool { query.isEmpty || name.localizedCaseInsensitiveContains(query) }

    @ViewBuilder private var history: some View {
        let folders = nav.projects.filter { matches(URL(fileURLWithPath: $0).lastPathComponent) }
        let recent = session.recents.filter { matches($0.goal) }
        if folders.isEmpty {
            Button(query.isEmpty ? "Choose a folder…" : "No matching projects") { nav.chooseProject() }
                .padding(.horizontal, 9).frame(height: 26).foregroundStyle(.secondary).disabled(!query.isEmpty || session.isActive)
        }
        ForEach(folders, id: \.self) { path in
            let url = URL(fileURLWithPath: path)
            KumoroSideButton(title: url.lastPathComponent, symbol: "folder", selected: nav.pane == .new && nav.project?.path == path) {
                nav.selectProject(url)
            }.disabled(session.isActive).help(path).contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.open(url) }
                Button("Remove from sidebar") { nav.forget(path) }
            }
        }
        Text("Recents").fontWeight(.medium).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.top, 20).padding(.bottom, 6)
        if recent.isEmpty {
            Text(query.isEmpty ? "No sessions yet" : "No results").foregroundStyle(.tertiary).padding(.horizontal, 9).padding(.top, 4)
        }
        ForEach(recent.prefix(12)) { r in
            KumoroSideButton(title: r.goal, symbol: "arrow.up.left", selected: false) { nav.reuse(r.goal) }
                .help(r.outcome + " · Copy to composer")
        }
    }
}

private struct KumoroSideButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).frame(height: 31).contentShape(Rectangle())
            .background(Color.primary.opacity(selected ? 0.085 : hovering ? 0.045 : 0), in: RoundedRectangle(cornerRadius: 8))
        }
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct KumoroDetails: View {
    @Bindable var session: KumoroSession
    let navigate: (KumoroPane) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Session details").font(.headline)
            LabeledContent("Status", value: session.isActive ? session.presentation.title : "Ready")
            LabeledContent("Model", value: session.modelLabel)
            LabeledContent("Control", value: session.permission.title)
            LabeledContent("Screen feed", value: session.feedStatus).monospacedDigit()
            LabeledContent("Listened today", value: KumoroUsageView.minutes(session.usage.listeningSeconds))
            LabeledContent("Acted today", value: KumoroUsageView.minutes(session.usage.actingSeconds))
            Divider()
            if let last = session.log.last {
                Text(last.text).font(.callout).lineLimit(3)
            }
            HStack {
                Button("Activity") { navigate(.activity) }
                Button("Usage") { navigate(.usage) }
                Spacer()
                Button("Settings") { navigate(.settings) }
            }
        }.padding(18).frame(width: 315)
    }
}

struct KumoroCodeView: View {
    @Bindable var session: KumoroSession
    @Bindable private var nav = KumoroNav.shared
    @Bindable private var app = AppState.shared
    @State private var answer = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Project tasks").font(.title2.weight(.medium))
                    Spacer()
                    Button("Coding agents") { Router.shared.openSettings(.integrations) }
                    Button("Choose project…") { nav.chooseProject() }.buttonStyle(.borderedProminent).disabled(session.isActive)
                }
                if let q = app.pendingQuestion {
                    NotchQuestionView(question: q, answer: { app.answerQuestion(q.id, $0) }, mode: app.settings.codingAgentAccess,
                                      setMode: { app.setCodingAccess($0, answering: q) })
                    if q.freeText {
                        TextField("Or type an answer", text: $answer).textFieldStyle(.roundedBorder)
                            .onSubmit { if !answer.isEmpty { app.answerQuestion(q.id, answer); answer = "" } }
                    }
                }
                if app.codingJobs.isEmpty {
                    ContentUnavailableView("No project tasks yet", systemImage: "folder", description: Text("Choose a folder to review code or ask your coding agent to make changes."))
                        .frame(minHeight: 230)
                }
                ForEach(app.codingJobs.reversed()) { job in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Label(job.folder.lastPathComponent, systemImage: "folder").font(.headline)
                            Text(job.agent.shortName).foregroundStyle(.secondary)
                            Spacer()
                            Text(job.started, style: .relative).foregroundStyle(.secondary)
                        }
                        Text(readableTitle(job.request)).font(.body.weight(.medium)).lineLimit(2).textSelection(.enabled)
                        Text(job.summary ?? job.activity).foregroundStyle(job.state == .failed ? .orange : .secondary).textSelection(.enabled)
                        if let reply = job.reply, reply != job.summary {
                            DisclosureGroup("Full answer") {
                                Text(reply).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if !job.changed.isEmpty {
                            DisclosureGroup("Changed files (\(job.changed.count))") {
                                ForEach(job.changed, id: \.self) { path in
                                    Text(shortPath(path, relativeTo: job.folder)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        HStack {
                            if job.state == .running {
                                ProgressView().controlSize(.small)
                                Button("Stop") { app.cancelCodingJob(job.id) }
                            } else {
                                Button("Ask about project") { nav.selectProject(job.folder) }.disabled(session.isActive)
                                if job.canUndo || job.canRedo {
                                    Button(job.canUndo ? "Undo changes…" : "Redo changes…") {
                                        let op = job.canUndo ? "undo" : "redo"
                                        if let url = URL(string: "kumoro://\(op)/\(job.id.uuidString)") { _ = app.handleKumoroLink(url) }
                                    }
                                }
                            }
                            Spacer()
                            Button("Show in Finder") { NSWorkspace.shared.open(job.folder) }
                        }.controlSize(.small)
                    }
                    .padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                }
            }.padding(24).frame(maxWidth: 780)
        }
        .onAppear { app.markCodingSeen() }
    }

    private func readableTitle(_ request: String) -> String {
        let first = request.split(whereSeparator: \.isNewline).first.map(String.init) ?? request
        let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 120 ? String(trimmed.prefix(117)) + "…" : trimmed
    }

    private func shortPath(_ path: String, relativeTo folder: URL) -> String {
        let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}

struct KumoroToolsView: View {
    @Bindable var session: KumoroSession
    var body: some View {
        Form {
            Section("Draw on the screen") {
                KumoroToolRow("Annotate screen", symbol: "pencil.tip") { Router.shared.showOverlay() }
            }.disabled(session.isActive)
            LocalRoutinesView().disabled(session.isActive)
        }.formStyle(.grouped)
    }
}

struct KumoroToolRow: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 18)
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4).contentShape(Rectangle())
            .background { RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovered ? 0.05 : 0)).padding(-6) }
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
