import SwiftUI

/// Which keys are saved and how the last test went. Holds no key: the field hands it straight to the Keychain.
@MainActor @Observable
final class KumoroAPIAccount {
    static let shared = KumoroAPIAccount()

    enum Check: Equatable { case none, running, worked(String), failed(String) }
    private(set) var check: Check = .none
    /// Why the last key wasn't saved.
    private(set) var problem: String?
    private var saved: [String: Bool] = [:]
    @ObservationIgnored private let keys: KumoroAPIKeys
    @ObservationIgnored private let transport: KumoroAPITransport
    @ObservationIgnored private var testing: Task<Void, Never>?

    init(keys: KumoroAPIKeys = .shared, transport: @escaping KumoroAPITransport = KumoroAPILive.transport) {
        self.keys = keys
        self.transport = transport
    }

    /// nil until `refresh` has looked.
    func hasKey(_ choice: KumoroAPIChoice) -> Bool? { choice.endpoint.flatMap { saved[$0.host] } }

    /// Looks whether a key is saved for this choice, without reading it.
    func refresh(_ choice: KumoroAPIChoice) {
        forgetCheck()
        guard let host = choice.endpoint?.host else { return }
        saved[host] = keys.has(host)
    }

    @discardableResult
    func save(_ raw: String, for choice: KumoroAPIChoice) -> Bool {
        forgetCheck()
        guard let host = choice.endpoint?.host else { problem = KumoroAPIProblem.badAddress.localizedDescription; return false }
        do {
            try keys.save(KumoroAPIKeyCheck.clean(raw, for: choice), for: host)
            saved[host] = true
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func remove(_ choice: KumoroAPIChoice) {
        forgetCheck()
        guard let host = choice.endpoint?.host else { return }
        keys.delete(host)
        saved[host] = false
    }

    /// Only ever called by the Test key button.
    func test(_ choice: KumoroAPIChoice) {
        forgetCheck()
        check = .running
        testing = Task { [keys, transport] in
            let problem = await Self.result(choice, keys: keys, transport: transport)
            guard !Task.isCancelled else { return }
            check = problem.map { .failed($0.localizedDescription) } ?? .worked("It works. \(choice.label) answered.")
        }
    }

    /// Off the main actor: macOS may ask the user about the Keychain first.
    private nonisolated static func result(_ choice: KumoroAPIChoice, keys: KumoroAPIKeys, transport: KumoroAPITransport) async -> KumoroAPIProblem? {
        guard let host = choice.endpoint?.host else { return .badAddress }
        keys.retry(host)
        return await KumoroAPIKeyTest.run(choice, key: keys.key(for: host), transport: transport)
    }

    func forgetCheck() {
        testing?.cancel()
        testing = nil
        check = .none
        problem = nil
    }
}

/// Everything needed to use your own API key: the company, the model, the key and a test. Used in Settings and in the
/// setup guide.
struct KumoroAPISetup: View {
    @Bindable var session: KumoroSession
    var account = KumoroAPIAccount.shared
    @State private var pending = false
    @State private var draft = ""
    @State private var replacing = false

    private var choice: KumoroAPIChoice { session.apiChoice }
    private var saved: Bool { account.hasKey(choice) == true }

    var body: some View {
        Picker("Company", selection: $session.apiChoice.provider) {
            ForEach(KumoroAPIProvider.allCases) { Text($0.title).tag($0) }
        }
        .task(id: choice.endpoint?.host) {
            draft = ""
            replacing = false
            account.refresh(choice)
        }
        .onChange(of: choice.model) { _, _ in account.forgetCheck() }
        if choice.provider == .anthropic {
            Picker("Claude model", selection: $session.apiChoice.claudeModel) {
                ForEach(KumoroClaudeModels.exact, id: \.self) { Text(KumoroClaudeModels.name($0)).tag($0) }
            }
            if choice.claudeModel.contains("haiku") {
                Text("Haiku is quick and cheap for control. For drawings and lessons, choose Sonnet or Opus.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            KumoroAPIServerFields(session: session, pending: $pending)
        }
        if saved && !replacing { savedKey } else { newKey }
        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var note: String {
        let host = choice.endpoint?.host ?? "that server"
        let billing = choice.provider == .anthropic
            ? "Anthropic bills your API account for each request. That’s separate from a Claude subscription."
            : "\(choice.who) bills your account for each request."
        return "\(billing) The key stays in this Mac’s Keychain and is only sent to \(host)."
    }

    @ViewBuilder private var newKey: some View {
        HStack(spacing: 8) {
            SecureField("API key", text: $draft, prompt: Text("Paste your key"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Button(session.engine == .api ? "Save key" : "Save and use", action: save)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || choice.endpoint == nil || pending)
            if replacing { Button("Cancel") { draft = ""; replacing = false } }
        }
        .onDisappear { draft = "" }
        if let problem = account.problem { warning(problem) }
        if choice.provider == .anthropic, let page = URL(string: "https://platform.claude.com/keys/api-keys") {
            Link("Get a key from Anthropic", destination: page).font(.caption)
        }
    }

    @ViewBuilder private var savedKey: some View {
        HStack(spacing: 8) {
            Label("Key saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            Spacer()
            if session.engine != .api { Button("Use this") { session.engine = .api }.buttonStyle(.borderedProminent) }
            Button("Replace…") { replacing = true }
            Button("Remove", role: .destructive) { account.remove(choice) }
        }
        HStack(spacing: 8) {
            Button("Test key") { account.test(choice) }
                .disabled(account.check == .running || choice.model.isEmpty || pending)
            switch account.check {
            case .none:
                Text("Sends one very short request, which uses a tiny amount of your credit.").font(.caption).foregroundStyle(.secondary)
            case .running:
                ProgressView().controlSize(.small)
                Text("Asking \(choice.who)…").font(.caption).foregroundStyle(.secondary)
            case .worked(let text):
                Label(text, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
            case .failed(let text):
                warning(text)
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func save() {
        guard !pending, account.save(draft, for: choice) else { return }   // never under the address being replaced
        draft = ""
        replacing = false
        if session.engine != .api { session.engine = .api }
    }
}

/// The address and model of an OpenAI-compatible service. Typed text counts only once it's applied, so a half-typed
/// address never becomes the place a key is looked up for.
private struct KumoroAPIServerFields: View {
    @Bindable var session: KumoroSession
    /// Typed but not applied: a key saved now would go under the old address, and be sent there.
    @Binding var pending: Bool
    @State private var base = ""
    @State private var model = ""

    private var changed: Bool { base != session.apiChoice.openAIBase || model != session.apiChoice.openAIModel }

    var body: some View {
        TextField("Server address", text: $base, prompt: Text(KumoroAPIChoice.openAIBase))
            .textFieldStyle(.roundedBorder)
            .onSubmit(apply)
            .onAppear {
                base = session.apiChoice.openAIBase
                model = session.apiChoice.openAIModel
            }
        HStack(spacing: 8) {
            TextField("Model", text: $model, prompt: Text("The model’s exact name"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(apply)
            Button("Apply", action: apply).disabled(!changed || KumoroAPIEndpoint(base) == nil)
        }
        .onChange(of: changed, initial: true) { pending = changed }
        .onDisappear { pending = false }
        if changed, !base.isEmpty, KumoroAPIEndpoint(base) != nil {
            Text("Press Apply first, so the key is saved for this address.").font(.caption).foregroundStyle(.secondary)
        }
        if !base.isEmpty, KumoroAPIEndpoint(base) == nil {
            Text(KumoroAPIProblem.badAddress.localizedDescription).font(.caption).foregroundStyle(.orange)
        }
    }

    private func apply() {
        guard changed, KumoroAPIEndpoint(base) != nil else { return }
        var next = session.apiChoice
        next.openAIBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        next.openAIModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        base = next.openAIBase
        model = next.openAIModel
        session.apiChoice = next
    }
}

/// The “Your API key” part of the model menu.
struct KumoroAPIModelMenu: View {
    let session: KumoroSession

    var body: some View {
        Section("Your API key") {
            ForEach(KumoroClaudeModels.exact, id: \.self) { id in
                Button { session.useAPI(claude: id) } label: {
                    if session.engine == .api && session.apiChoice.provider == .anthropic && session.apiChoice.claudeModel == id {
                        Label(KumoroClaudeModels.name(id), systemImage: "checkmark")
                    } else {
                        Text(KumoroClaudeModels.name(id))
                    }
                }
            }
            Button("Set up API key…") { KumoroApp.shared.openPreferences(.intelligence) }
        }
    }
}
