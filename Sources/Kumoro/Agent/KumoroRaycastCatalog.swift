import Foundation
import Security

// MARK: - Core Types

enum KumoroRaycastCapability: String, CaseIterable, Codable, Sendable {
    case quicklinks
    case snippets

    var title: String {
        switch self {
        case .quicklinks: "Quicklinks"
        case .snippets: "Snippets"
        }
    }
}

enum KumoroRaycastSource: String, Codable, Equatable, Sendable {
    case raycastMCP
    case localLibrary
}

enum KumoroRaycastStatus: Equatable, Sendable {
    case off
    case disconnected
    case connecting
    case connected(tools: Int, resources: Int)
    case unavailable(String)
    case permissionRequired(String)

    var label: String {
        switch self {
        case .off: "Off"
        case .disconnected: "Disconnected"
        case .connecting: "Connecting…"
        case .connected(let t, let r): "Connected (\(t) tools, \(r) resources)"
        case .unavailable(let msg): "Unavailable: \(msg)"
        case .permissionRequired(let msg): "Permission required: \(msg)"
        }
    }
}

struct KumoroRaycastQuicklink: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var aliases: [String] = []
    var urlString: String
    var source: KumoroRaycastSource
}

struct KumoroRaycastSnippet: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var aliases: [String] = []
    var text: String
    var source: KumoroRaycastSource
}

// MARK: - Validation (Zero Dynamic Placeholders, Zero Secrets, Strict Loopback / HTTPS)

enum KumoroRaycastValidationError: LocalizedError, Equatable, Sendable {
    case emptyValue(String)
    case invalidURL
    case nonHTTPS
    case embeddedCredentials
    case disallowedHost(String)
    case privateNetworkHost
    case dynamicPlaceholder
    case secretDetected
    case tooLong(max: Int)
    case invalidLoopbackEndpoint
    case unsupportedScheme

    var errorDescription: String? {
        switch self {
        case .emptyValue(let field): "\(field) cannot be empty."
        case .invalidURL: "That is not a valid URL."
        case .nonHTTPS: "Quicklinks must use HTTPS."
        case .embeddedCredentials: "URLs must not include embedded usernames or passwords."
        case .disallowedHost(let host): "Host “\(host)” is not in your approved hosts list."
        case .privateNetworkHost: "Private, loopback, and local network URLs are blocked by default."
        case .dynamicPlaceholder: "Dynamic placeholders like {cursor}, {argument}, or {clipboard} are not supported yet."
        case .secretDetected: "That looks like a secret or credential. Kumoro won’t store or insert it."
        case .tooLong(let max): "Text exceeds the \(max)-character limit."
        case .invalidLoopbackEndpoint: "MCP endpoint must be a loopback address (http://127.0.0.1, localhost, or [::1]) without credentials, query, or fragment."
        case .unsupportedScheme: "Only static HTTPS web links are allowed."
        }
    }
}

enum KumoroRaycastValidation {
    static let maxSnippetLength = 4_000
    static let maxNameLength = 80

    /// Rejects unresolved Raycast dynamic placeholders such as `{cursor}`, `{argument name="..."}`, `{clipboard}`, `{date}`.
    static func containsDynamicPlaceholder(_ text: String) -> Bool {
        text.range(of: #"\{[a-zA-Z][a-zA-Z0-9 _="':-]{0,60}\}"#, options: .regularExpression) != nil
    }

    static func isPrivateOrLoopbackHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.isEmpty { return true }
        if host == "localhost" || host == "::1" || host == "0.0.0.0" { return true }
        if host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".localhost") { return true }
        // IPv4 literal check
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 && parts.allSatisfy({ $0 >= 0 && $0 <= 255 }) {
            let (a, b) = (parts[0], parts[1])
            if a == 127 || a == 10 || a == 0 { return true }
            if a == 192 && b == 168 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 169 && b == 254 { return true }
        }
        return false
    }

    static func containsSecret(_ text: String) -> Bool {
        if KumoroGate.looksLikeSecret(text) { return true }
        let extra = [
            #"\bsk-[A-Za-z0-9_-]{20,}"#,
            #"\bAIza[0-9A-Za-z_-]{20,}"#,
            #"\bxox[bpars]-[0-9A-Za-z-]{10,}"#,
            #"\bglpat-[0-9A-Za-z_-]{16,}"#,
            #"(?i)\bbearer\s+[A-Za-z0-9._-]{20,}"#
        ]
        return extra.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    static func validateQuicklinkURL(_ raw: String, approvedHosts: Set<String> = []) -> Result<URL, KumoroRaycastValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyValue("URL")) }
        if containsDynamicPlaceholder(trimmed) || trimmed.removingPercentEncoding.map(containsDynamicPlaceholder) == true {
            return .failure(.dynamicPlaceholder)
        }
        let lower = trimmed.lowercased()
        for bad in ["javascript:", "data:", "file:", "raycast:", "shortcuts:", "x-callback-url:", "vbscript:"] {
            if lower.hasPrefix(bad) { return .failure(.unsupportedScheme) }
        }
        guard let comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased() else {
            return .failure(.invalidURL)
        }
        guard scheme == "https" else { return .failure(.nonHTTPS) }
        if comps.user != nil || comps.password != nil { return .failure(.embeddedCredentials) }
        guard let host = comps.host?.lowercased(), !host.isEmpty else { return .failure(.invalidURL) }
        if isPrivateOrLoopbackHost(host) { return .failure(.privateNetworkHost) }
        if containsSecret(trimmed) { return .failure(.secretDetected) }
        let normalizedAllowed = Set(approvedHosts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        if !normalizedAllowed.isEmpty {
            let ok = normalizedAllowed.contains { allowed in host == allowed || host.hasSuffix("." + allowed) }
            if !ok { return .failure(.disallowedHost(host)) }
        }
        guard let url = comps.url else { return .failure(.invalidURL) }
        return .success(url)
    }

    static func validateSnippetText(_ raw: String) -> Result<String, KumoroRaycastValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyValue("Snippet text")) }
        guard trimmed.count <= maxSnippetLength else { return .failure(.tooLong(max: maxSnippetLength)) }
        guard !containsDynamicPlaceholder(trimmed) else { return .failure(.dynamicPlaceholder) }
        guard !containsSecret(trimmed) else { return .failure(.secretDetected) }
        return .success(trimmed)
    }

    static func validateLoopbackEndpoint(_ raw: String) -> Result<URL, KumoroRaycastValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyValue("MCP endpoint")) }
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              comps.user == nil, comps.password == nil,
              comps.query == nil, comps.fragment == nil,
              let host = comps.host?.lowercased() else {
            return .failure(.invalidLoopbackEndpoint)
        }
        let bareHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard bareHost == "127.0.0.1" || bareHost == "localhost" || bareHost == "::1" else {
            return .failure(.invalidLoopbackEndpoint)
        }
        if let port = comps.port, !(1...65535).contains(port) {
            return .failure(.invalidLoopbackEndpoint)
        }
        guard let url = comps.url else { return .failure(.invalidLoopbackEndpoint) }
        return .success(url)
    }
}

// MARK: - Keychain Credential Storage

protocol KumoroTokenStoring: Sendable {
    func save(_ token: String) throws
    func load() -> String?
    func delete()
}

struct KumoroRaycastKeychain: KumoroTokenStoring {
    static let service = "dev.kumoro.kumoro.raycast"
    static let account = "mcp-token"

    func save(_ token: String) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw ToolError.failed("Could not store token in macOS Keychain (status \(status)).")
        }
    }

    func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Catalog Mapping (Read-Only Discovery, No Speculative Execution)

struct KumoroMCPToolDescriptor: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let inputKeys: [String]
}

struct KumoroMCPResourceDescriptor: Codable, Equatable, Sendable {
    let uri: String
    let name: String
    let description: String
}

struct KumoroRaycastDiscovery: Equatable, Sendable {
    let serverName: String
    let serverVersion: String
    let tools: [KumoroMCPToolDescriptor]
    let resources: [KumoroMCPResourceDescriptor]
}

/// Maps approved pilot capabilities to discovered MCP tools/resources strictly by metadata.
/// Disables incompatible entries and never executes a tool to probe what it does.
struct KumoroRaycastCatalog: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let capability: KumoroRaycastCapability
        let toolName: String
        let queryKey: String
    }

    private(set) var entries: [KumoroRaycastCapability: Entry] = [:]

    static func build(from discovery: KumoroRaycastDiscovery) -> KumoroRaycastCatalog {
        var catalog = KumoroRaycastCatalog()
        // Conservative allow-list matching: must look explicitly read/search/resolve and NEVER mutate/delete/run.
        let forbiddenVerbs = ["delete", "remove", "create", "update", "write", "run", "exec", "shell", "uninstall", "clipboard", "password", "secret", "history"]
        for tool in discovery.tools {
            let n = tool.name.lowercased()
            let d = tool.description.lowercased()
            if forbiddenVerbs.contains(where: { n.contains($0) }) { continue }
            let queryKey = tool.inputKeys.first(where: { ["query", "search", "name", "term"].contains($0.lowercased()) }) ?? "query"
            if catalog.entries[.quicklinks] == nil,
               (n.contains("quicklink") || d.contains("quicklink")),
               (n.contains("list") || n.contains("search") || n.contains("get") || n.contains("find") || n.contains("resolve")) {
                catalog.entries[.quicklinks] = Entry(capability: .quicklinks, toolName: tool.name, queryKey: queryKey)
            } else if catalog.entries[.snippets] == nil,
                      (n.contains("snippet") || d.contains("snippet")),
                      (n.contains("list") || n.contains("search") || n.contains("get") || n.contains("find") || n.contains("read")) {
                catalog.entries[.snippets] = Entry(capability: .snippets, toolName: tool.name, queryKey: queryKey)
            }
        }
        return catalog
    }

    func supports(_ capability: KumoroRaycastCapability) -> Bool {
        entries[capability] != nil
    }
}

// MARK: - Free Local Workflow Library + Settings (Default ALL OFF)

struct KumoroLocalWorkflowLibrary: Codable, Equatable, Sendable {
    var quicklinks: [KumoroRaycastQuicklink] = []
    var snippets: [KumoroRaycastSnippet] = []

    static func load(defaults: UserDefaults = .standard) -> KumoroLocalWorkflowLibrary {
        guard let data = defaults.data(forKey: "kumoro.raycast.localLibrary"),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
            return KumoroLocalWorkflowLibrary()
        }
        return decoded
    }

    func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: "kumoro.raycast.localLibrary")
        }
    }
}

@MainActor @Observable
final class KumoroRaycastSettings {
    static let shared = KumoroRaycastSettings()

    private let defaults: UserDefaults
    private let tokenStore: KumoroTokenStoring
    private let serverTokenStoreFactory: @Sendable (String) -> KumoroTokenStoring
    private var activeTask: Task<Void, Never>?
    private var serverTasks: [String: Task<Void, Never>] = [:]

    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "kumoro.raycast.enabled")
            if !enabled { disconnect(keepEnabledFlag: true) }
        }
    }
    var quicklinksEnabled: Bool {
        didSet { defaults.set(quicklinksEnabled, forKey: "kumoro.raycast.quicklinks") }
    }
    var snippetsEnabled: Bool {
        didSet { defaults.set(snippetsEnabled, forKey: "kumoro.raycast.snippets") }
    }
    var endpoint: String {
        didSet { defaults.set(endpoint, forKey: "kumoro.raycast.endpoint") }
    }
    var approvedHostsText: String {
        didSet { defaults.set(approvedHostsText, forKey: "kumoro.raycast.approvedHosts") }
    }
    var library: KumoroLocalWorkflowLibrary {
        didSet { library.save(defaults: defaults) }
    }
    var mcpServers: [KumoroMCPServerProfile] {
        didSet { saveMCPServers() }
    }
    private(set) var catalog = KumoroRaycastCatalog()
    private(set) var status: KumoroRaycastStatus = .off
    private(set) var serverStatuses: [String: KumoroRaycastStatus] = [:]
    private(set) var serverReadOnlyTools: [String: [KumoroMCPToolDescriptor]] = [:]
    var hasStoredToken: Bool { tokenStore.load() != nil }

    var approvedHosts: Set<String> {
        Set(approvedHostsText
            .split { $0 == "," || $0 == "\n" || $0 == " " }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
    }

    init(
        defaults: UserDefaults = .standard,
        tokenStore: KumoroTokenStoring = KumoroRaycastKeychain(),
        serverTokenStoreFactory: @escaping @Sendable (String) -> KumoroTokenStoring = { KumoroScopedKeychain(account: $0) }
    ) {
        self.defaults = defaults
        self.tokenStore = tokenStore
        self.serverTokenStoreFactory = serverTokenStoreFactory
        self.enabled = defaults.bool(forKey: "kumoro.raycast.enabled")
        self.quicklinksEnabled = defaults.bool(forKey: "kumoro.raycast.quicklinks")
        self.snippetsEnabled = defaults.bool(forKey: "kumoro.raycast.snippets")
        self.endpoint = defaults.string(forKey: "kumoro.raycast.endpoint") ?? ""
        self.approvedHostsText = defaults.string(forKey: "kumoro.raycast.approvedHosts") ?? ""
        self.library = KumoroLocalWorkflowLibrary.load(defaults: defaults)
        if let data = defaults.data(forKey: "kumoro.mcp.servers"),
           let decoded = try? JSONDecoder().decode([KumoroMCPServerProfile].self, from: data) {
            self.mcpServers = decoded
        } else {
            self.mcpServers = []
        }
        self.status = self.enabled ? .disconnected : .off
    }

    private func saveMCPServers() {
        if let data = try? JSONEncoder().encode(mcpServers) {
            defaults.set(data, forKey: "kumoro.mcp.servers")
        }
    }

    func importLibraryJSON(_ data: Data) throws -> KumoroRaycastImport.ImportReport {
        var copy = library
        let report = try KumoroRaycastImport.parseAndMerge(data: data, into: &copy, approvedHosts: approvedHosts)
        library = copy
        return report
    }

    func exportLibraryJSON() throws -> Data {
        try KumoroRaycastImport.exportJSON(from: library)
    }

    func addMCPServer(name: String, endpoint rawEndpoint: String) throws -> KumoroMCPServerProfile {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanName.count <= KumoroRaycastValidation.maxNameLength else {
            throw KumoroRaycastValidationError.emptyValue("Server name")
        }
        let validURL = try KumoroRaycastValidation.validateLoopbackEndpoint(rawEndpoint).get()
        let profile = KumoroMCPServerProfile(id: UUID().uuidString, name: cleanName, endpoint: validURL.absoluteString, enabled: false)
        mcpServers.append(profile)
        serverStatuses[profile.id] = .off
        return profile
    }

    func saveServerToken(_ raw: String, for serverID: String) throws {
        guard let profile = mcpServers.first(where: { $0.id == serverID }) else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KumoroRaycastValidationError.emptyValue("Token") }
        try serverTokenStoreFactory(profile.keychainAccount).save(trimmed)
    }

    func hasServerToken(for serverID: String) -> Bool {
        guard let profile = mcpServers.first(where: { $0.id == serverID }) else { return false }
        return serverTokenStoreFactory(profile.keychainAccount).load() != nil
    }

    func testMCPServer(id serverID: String, using provider: KumoroRaycastProviding = KumoroRaycastClient()) async {
        guard let profile = mcpServers.first(where: { $0.id == serverID }) else { return }
        serverTasks[serverID]?.cancel()
        guard let validURL = try? KumoroRaycastValidation.validateLoopbackEndpoint(profile.endpoint).get() else {
            serverStatuses[serverID] = .unavailable("Endpoint must be a loopback address.")
            return
        }
        let token = serverTokenStoreFactory(profile.keychainAccount).load() ?? ""
        serverStatuses[serverID] = .connecting
        let task = Task { @MainActor in
            do {
                let discovery = try await provider.connectAndDiscover(endpoint: validURL, token: token)
                guard !Task.isCancelled else { return }
                let readOnly = KumoroMCPHub.readOnlyTools(from: discovery.tools)
                self.serverReadOnlyTools[serverID] = readOnly
                self.serverStatuses[serverID] = .connected(tools: readOnly.count, resources: discovery.resources.count)
            } catch {
                guard !Task.isCancelled else { return }
                let sanitized = KumoroRaycastClient.sanitize(error.localizedDescription, secret: token)
                self.serverReadOnlyTools[serverID] = nil
                self.serverStatuses[serverID] = .unavailable(sanitized)
            }
        }
        serverTasks[serverID] = task
        await task.value
    }

    func disconnectMCPServer(id serverID: String) {
        serverTasks[serverID]?.cancel()
        serverTasks[serverID] = nil
        if let profile = mcpServers.first(where: { $0.id == serverID }) {
            serverTokenStoreFactory(profile.keychainAccount).delete()
        }
        serverReadOnlyTools[serverID] = nil
        serverStatuses[serverID] = .disconnected
    }

    func removeMCPServer(id serverID: String) {
        disconnectMCPServer(id: serverID)
        mcpServers.removeAll { $0.id == serverID }
        serverStatuses[serverID] = nil
    }

    func saveToken(_ raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KumoroRaycastValidationError.emptyValue("Token") }
        try tokenStore.save(trimmed)
    }

    func loadToken() -> String? { tokenStore.load() }

    func addLocalQuicklink(name: String, url: String, aliases: [String] = []) throws {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanName.count <= KumoroRaycastValidation.maxNameLength else {
            throw KumoroRaycastValidationError.emptyValue("Name")
        }
        let validURL = try KumoroRaycastValidation.validateQuicklinkURL(url, approvedHosts: approvedHosts).get()
        library.quicklinks.append(KumoroRaycastQuicklink(
            id: UUID().uuidString,
            name: cleanName,
            aliases: aliases,
            urlString: validURL.absoluteString,
            source: .localLibrary
        ))
    }

    func addLocalSnippet(name: String, text: String, aliases: [String] = []) throws {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanName.count <= KumoroRaycastValidation.maxNameLength else {
            throw KumoroRaycastValidationError.emptyValue("Name")
        }
        let validText = try KumoroRaycastValidation.validateSnippetText(text).get()
        library.snippets.append(KumoroRaycastSnippet(
            id: UUID().uuidString,
            name: cleanName,
            aliases: aliases,
            text: validText,
            source: .localLibrary
        ))
    }

    func removeLocalQuicklink(id: String) {
        library.quicklinks.removeAll { $0.id == id }
    }

    func removeLocalSnippet(id: String) {
        library.snippets.removeAll { $0.id == id }
    }

    func testConnection(using provider: KumoroRaycastProviding = KumoroRaycastClient()) async {
        activeTask?.cancel()
        guard enabled else { status = .off; return }
        let endpointURL: URL
        switch KumoroRaycastValidation.validateLoopbackEndpoint(endpoint) {
        case .success(let u): endpointURL = u
        case .failure(let err):
            status = .unavailable(err.localizedDescription)
            return
        }
        guard let token = tokenStore.load() else {
            status = .permissionRequired("Add a dedicated Raycast MCP token first.")
            return
        }
        status = .connecting
        let task = Task { @MainActor in
            do {
                let discovery = try await provider.connectAndDiscover(endpoint: endpointURL, token: token)
                guard !Task.isCancelled else { return }
                self.catalog = KumoroRaycastCatalog.build(from: discovery)
                self.status = .connected(tools: discovery.tools.count, resources: discovery.resources.count)
            } catch {
                guard !Task.isCancelled else { return }
                let sanitized = KumoroRaycastClient.sanitize(error.localizedDescription, secret: token)
                self.catalog = KumoroRaycastCatalog()
                self.status = .unavailable(sanitized)
            }
        }
        activeTask = task
        await task.value
    }

    func disconnect(keepEnabledFlag: Bool = false) {
        activeTask?.cancel()
        activeTask = nil
        for (_, task) in serverTasks { task.cancel() }
        serverTasks.removeAll()
        tokenStore.delete()
        catalog = KumoroRaycastCatalog()
        serverReadOnlyTools.removeAll()
        if !keepEnabledFlag { enabled = false }
        status = enabled ? .disconnected : .off
    }
}
