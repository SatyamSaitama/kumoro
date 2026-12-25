import SwiftUI

/// The three ways to give Kumoro a model, in the order the setup guide shows them. Apple's on-device model is a
/// smaller extra below them.
enum KumoroConnectWay: String, CaseIterable, Identifiable {
    case apiKey, signedIn, openSource
    var id: String { rawValue }

    var title: String {
        switch self {
        case .apiKey: "Use your own API key"
        case .signedIn: "Use Claude Code or Codex"
        case .openSource: "Run an open-source model on this Mac"
        }
    }
    var detail: String {
        switch self {
        case .apiKey: "Anthropic, OpenAI or a compatible service. You pay them per request."
        case .signedIn: "Already signed in on this Mac? No key needed."
        case .openSource: "Free and private, through LM Studio, Ollama or llama.cpp."
        }
    }
    var symbol: String {
        switch self {
        case .apiKey: "key"
        case .signedIn: "terminal"
        case .openSource: "desktopcomputer"
        }
    }

    /// The way an engine belongs to; nil for Apple's model.
    static func of(_ engine: KumoroEngine) -> KumoroConnectWay? {
        switch engine {
        case .api: .apiKey
        case .claude, .codex: .signedIn
        case .local: .openSource
        case .apple: nil
        }
    }
}

/// What Kumoro actually found on this Mac. The words claim no more than was checked: an installed command line tool is
/// "installed", not "ready", because only a request can show whether it's signed in.
struct KumoroConnectFacts: Equatable {
    var keySaved: Bool?          // nil: not looked yet
    var claudeInstalled = false
    var codexInstalled = false
    var localModels = 0
    var looking = false

    func status(_ way: KumoroConnectWay) -> String {
        switch way {
        case .apiKey:
            return keySaved == nil ? "Checking…" : keySaved == true ? "Key saved" : "No key yet"
        case .signedIn:
            switch (claudeInstalled, codexInstalled) {
            case (true, true): return "Both installed"
            case (true, false): return "Claude Code installed"
            case (false, true): return "Codex installed"
            case (false, false): return "Not installed"
            }
        case .openSource:
            if localModels > 0 { return localModels == 1 ? "1 model found" : "\(localModels) models found" }
            return looking ? "Looking…" : "None found"
        }
    }

    func found(_ way: KumoroConnectWay) -> Bool {
        switch way {
        case .apiKey: keySaved == true
        case .signedIn: claudeInstalled || codexInstalled
        case .openSource: localModels > 0
        }
    }
}

/// The setup guide's model step: three plain choices, each opening its own small set-up area in place.
struct KumoroConnectChoices: View {
    @Bindable var session: KumoroSession
    var account = KumoroAPIAccount.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open: KumoroConnectWay?
    @State private var claudeInstalled = false
    @State private var codexInstalled = false
    @State private var looked = false

    private var facts: KumoroConnectFacts {
        KumoroConnectFacts(keySaved: account.hasKey(session.apiChoice), claudeInstalled: claudeInstalled, codexInstalled: codexInstalled,
                            localModels: session.localModels.count, looking: !looked || session.findingLocalModels)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(KumoroConnectWay.allCases) { card($0) }
                if session.chosenEngine == nil {
                    Label("Kumoro only looked at which apps are installed. Nothing is connected until you press Use.", systemImage: "hand.raised")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 11)
                }
                appleLine
            }
            .padding(.vertical, 2)
        }
        .anchorPreference(key: KumoroSetupTargets.self, value: .bounds) { open == nil ? [.brains: $0] : [:] }
        .onAppear {
            open = session.chosenEngine.flatMap(KumoroConnectWay.of)
            account.refresh(session.apiChoice)
            findTools()
        }
        .task {
            await session.refreshLocalModels()
            looked = true
        }
    }

    private func findTools() {
        claudeInstalled = ClaudeCodeRunner.cli != nil
        codexInstalled = CodexRunner.cli != nil
    }

    // MARK: cards

    private func card(_ way: KumoroConnectWay) -> some View {
        let isOpen = open == way
        let inUse = session.chosenEngine.flatMap(KumoroConnectWay.of) == way
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { open = isOpen ? nil : way }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: way.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 30, height: 30)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(way.title).font(.callout.weight(.semibold))
                        Text(way.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    chip(inUse ? "In use" : facts.status(way), good: inUse)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(facts.status(way) + (inUse ? ", in use" : "") + (isOpen ? ", open" : ", closed"))
            if isOpen {
                VStack(alignment: .leading, spacing: 8) { setUp(way) }
                    .font(.callout)
                    .controlSize(.small)
                    .padding(.top, 12)
                    .padding(.leading, 42)
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 11).fill(inUse ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(inUse ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1))
    }

    private func chip(_ text: String, good: Bool) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(good ? Color.green : .secondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .fixedSize()
    }

    @ViewBuilder private func setUp(_ way: KumoroConnectWay) -> some View {
        switch way {
        case .apiKey: KumoroAPISetup(session: session, account: account)
        case .signedIn: signedIn
        case .openSource: openSource
        }
    }

    // MARK: Claude Code or Codex

    @ViewBuilder private var signedIn: some View {
        tool("Claude Code", engine: .claude, installed: claudeInstalled,
             help: "Install Claude Code, then run `claude` once in Terminal to sign in.")
        if session.chosenEngine == .claude, claudeInstalled { KumoroClaudeModelPicker(session: session) }
        tool("Codex", engine: .codex, installed: codexInstalled,
             help: "Install the Codex command line tool, then run `codex login` in Terminal.")
        if claudeInstalled || codexInstalled {
            Text("Kumoro can see they’re installed, but only finds out whether you’re signed in on your first request. It tells you if you need to sign in.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !claudeInstalled || !codexInstalled { Button("Check again", action: findTools) }
    }

    private func tool(_ name: String, engine: KumoroEngine, installed: Bool, help: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).font(.callout.weight(.medium)).frame(width: 92, alignment: .leading)
            if installed {
                Text("Installed on this Mac").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            useButton(engine, enabled: installed) { session.engine = engine }
        }
    }

    @ViewBuilder private func useButton(_ engine: KumoroEngine, enabled: Bool, _ use: @escaping () -> Void) -> some View {
        if session.chosenEngine == engine && enabled {
            Label("In use", systemImage: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
        } else {
            Button("Use", action: use).disabled(!enabled)
        }
    }

    // MARK: open source, and Apple

    @ViewBuilder private var openSource: some View {
        if session.localModels.isEmpty {
            Text(facts.looking ? "Looking for LM Studio, Ollama, llama.cpp and the Qwen runtime…"
                               : "Nothing found yet. Install LM Studio or Ollama, download a model there, then look again.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Picker("Model", selection: Binding(
                get: { session.chosenEngine == .local ? session.localModel : nil },
                set: { if let model = $0 { session.useLocal(model) } }
            )) {
                Text("Choose…").tag(KumoroLocalModel?.none)
                ForEach(session.localModels) { m in
                    Text("\(m.id) · \(m.server)" + (m.vision ? "" : " · text only")).tag(KumoroLocalModel?.some(m))
                }
            }
            Text("Your requests and screen stay on this Mac. Small models are slower and make more mistakes.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Button("Look again") { Task { await session.refreshLocalModels() } }.disabled(session.findingLocalModels)
    }

    private var appleLine: some View {
        HStack(spacing: 8) {
            Image(systemName: "apple.logo").foregroundStyle(.secondary)
            Text(KumoroAppleModel.problem.map { "Apple’s on-device model: \($0)" }
                 ?? "Or use Apple’s on-device model: free, offline, best for short tasks.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            useButton(.apple, enabled: KumoroAppleModel.problem == nil) { session.useApple() }.controlSize(.small)
        }
        .padding(.horizontal, 11).padding(.top, 4)
    }
}
