import Foundation
import Security

/// Whose API the user's own key belongs to.
enum KumoroAPIProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case anthropic, openAI
    var id: String { rawValue }
    var title: String { self == .anthropic ? "Anthropic (Claude)" : "OpenAI or compatible" }
}

/// One checked address. A key is saved under its host and is only ever sent to that host, over https.
struct KumoroAPIEndpoint: Equatable, Sendable {
    let base: String   // "https://api.openai.com/v1", no slash at the end
    let host: String   // "api.openai.com" (with the port if one was given); also the Keychain account

    static let anthropic = KumoroAPIEndpoint(base: "https://api.anthropic.com/v1", host: "api.anthropic.com")

    private init(base: String, host: String) {
        self.base = base
        self.host = host
    }

    /// nil unless it's a plain https address of a server elsewhere. Servers on this Mac belong to the open-source engine.
    init?(_ address: String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let name = parts.host?.lowercased(), name.contains("."), !KumoroLocalServers.isLoopback(text),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let host = name + (parts.port.map { ":\($0)" } ?? "")
        self.init(base: "https://" + host + path, host: host)
    }

    func url(_ path: String) -> URL? { URL(string: base + path) }
}

/// The company, address and model used with the user's own key. Holds no secret, so it can live in settings.
struct KumoroAPIChoice: Codable, Equatable, Sendable {
    static let defaultsKey = "kumoro.api"
    static let openAIBase = "https://api.openai.com/v1"

    var provider: KumoroAPIProvider = .anthropic
    var claudeModel = "claude-sonnet-5-6"
    var openAIBase = KumoroAPIChoice.openAIBase
    var openAIModel = ""

    var model: String { provider == .anthropic ? claudeModel : openAIModel.trimmingCharacters(in: .whitespacesAndNewlines) }
    var endpoint: KumoroAPIEndpoint? { provider == .anthropic ? .anthropic : KumoroAPIEndpoint(openAIBase) }

    /// The name used in messages: "Anthropic", "OpenAI", or another server's host.
    var who: String {
        if provider == .anthropic { return "Anthropic" }
        guard let host = endpoint?.host else { return "the API server" }
        return host == "api.openai.com" ? "OpenAI" : host
    }

    /// What the model menu shows: "Claude API · Sonnet 5.6".
    var label: String {
        if provider == .anthropic { return "Claude API · " + KumoroClaudeModels.name(claudeModel) }
        return who + " API · " + (model.isEmpty ? "choose a model" : model)
    }

    static func saved(_ defaults: UserDefaults = .standard) -> KumoroAPIChoice {
        guard let data = defaults.data(forKey: defaultsKey),
              var choice = try? JSONDecoder().decode(KumoroAPIChoice.self, from: data) else { return .init() }
        if !KumoroClaudeModels.exact.contains(choice.claudeModel) { choice.claudeModel = KumoroAPIChoice().claudeModel }
        return choice
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.defaultsKey)
    }
}

/// Looks at a pasted key before it is saved, so a key for one company is never sent to another.
enum KumoroAPIKeyCheck {
    enum Problem: LocalizedError, Equatable {
        case empty, notAKey, adminKey, otherCompany(String)
        var errorDescription: String? {
            switch self {
            case .empty: "Paste your API key first."
            case .notAKey: "That doesn’t look like a single API key. Copy it again without spaces or line breaks."
            case .adminKey: "That’s an Admin key, which can’t run models. Create a normal API key and paste that."
            case .otherCompany(let who): "That key isn’t for \(who). Check which company you chose above."
            }
        }
    }

    static func clean(_ raw: String, for choice: KumoroAPIChoice) throws -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw Problem.empty }
        // Printable ASCII only: anything else can't be a key and could break out of the request header.
        guard (8...500).contains(key.count), key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { throw Problem.notAKey }
        let isAnthropicKey = key.hasPrefix("sk-ant-")
        if choice.provider == .anthropic {
            if key.hasPrefix("sk-ant-admin") { throw Problem.adminKey }
            if key.hasPrefix("sk-"), !isAnthropicKey { throw Problem.otherCompany(choice.who) }
        } else if isAnthropicKey, choice.endpoint?.host != KumoroAPIEndpoint.anthropic.host {
            throw Problem.otherCompany(choice.who)
        }
        return key
    }
}

/// The user's own API keys: one Keychain item per host, through the same Keychain code as Kumoro's local MCP servers.
/// They never go into settings, logs, transcripts or error text. (Kumoro's older `ProviderKeys` keeps its keys in
/// private files instead, so it isn't used here.)
final class KumoroAPIKeys: @unchecked Sendable {
    static let service = "dev.kumoro.kumoro.api-key"
    static let shared = KumoroAPIKeys()

    private let store: @Sendable (String) -> any KumoroTokenStoring
    private let isStored: @Sendable (String) -> Bool
    private let lock = NSLock()
    /// Held while the Keychain is being read, apart from `lock`: macOS may be asking the user, and the UI must not wait for that.
    private let reading = NSLock()
    /// Kept in memory after the first read, so macOS asks at most once per run.
    private var cache: [String: String] = [:]
    /// Hosts whose key couldn't be read this run: a dismissed question must not come back on every request.
    private var unreadable: Set<String> = []
    /// Goes up when a key is saved or removed, so a slow Keychain read can't bring the old one back.
    private var changes: [String: Int] = [:]

    init(store: @escaping @Sendable (String) -> any KumoroTokenStoring = { KumoroScopedKeychain(service: KumoroAPIKeys.service, account: $0) },
         isStored: @escaping @Sendable (String) -> Bool = KumoroAPIKeys.isInKeychain) {
        self.store = store
        self.isStored = isStored
    }

    func key(for host: String) -> String? {
        reading.withLock {
            if let known = lock.withLock({ cache[host] }) { return known }
            guard !lock.withLock({ unreadable.contains(host) }) else { return nil }
            let before = lock.withLock { changes[host] ?? 0 }
            let found = store(host).load()
            return lock.withLock {
                guard changes[host] ?? 0 == before else { return cache[host] }
                if let found { cache[host] = found } else { unreadable.insert(host) }
                return found
            }
        }
    }

    /// Whether a key is saved, without reading it (so macOS never asks just to draw a settings page).
    func has(_ host: String) -> Bool {
        lock.withLock { cache[host] != nil } || isStored(host)
    }

    func save(_ key: String, for host: String) throws {
        try store(host).save(key)
        lock.withLock { cache[host] = key; unreadable.remove(host); changes[host, default: 0] += 1 }
    }

    func delete(_ host: String) {
        store(host).delete()
        lock.withLock { cache[host] = nil; unreadable.remove(host); changes[host, default: 0] += 1 }
    }

    /// The user asked again (Test key), so the Keychain may be asked again too.
    func retry(_ host: String) { lock.withLock { _ = unreadable.remove(host) } }

    /// Finds the item without asking for its secret.
    @Sendable static func isInKeychain(_ host: String) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: host,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
}

extension KumoroEngine {
    /// Engines that answer in plain action lines instead of one JSON object.
    var usesActionLines: Bool { self == .claude || self == .local || self == .api }
    /// Engines whose complete lines run while the rest of the answer is still arriving.
    var actsWhileStreaming: Bool { self == .claude || self == .api }
}

extension KumoroModelPreset {
    /// The exact Claude model a preset means with the user's own key, where there's no CLI to choose the version.
    var claudeAPIModel: String {
        switch self {
        case .fast: "claude-haiku-5-5"
        case .balanced: "claude-sonnet-5-6"
        case .deep: "claude-opus-5-6"
        }
    }
}
