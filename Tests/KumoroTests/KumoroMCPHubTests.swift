import Foundation
import Testing
@testable import Kumoro

private final class ScopedMemoryTokenStore: KumoroTokenStoring, @unchecked Sendable {
    var value: String?
    func save(_ token: String) throws { value = token }
    func load() -> String? { value }
    func delete() { value = nil }
}

private final class MultiServerFakeMCPProvider: KumoroRaycastProviding, @unchecked Sendable {
    var tools: [KumoroMCPToolDescriptor] = [
        .init(name: "list_issues", description: "List assigned issues", inputKeys: ["query"]),
        .init(name: "get_repository", description: "Fetch repo metadata", inputKeys: ["name"]),
        .init(name: "delete_issue", description: "Delete issue", inputKeys: ["id"]),
        .init(name: "create_pull_request", description: "Open PR", inputKeys: ["title"]),
        .init(name: "run_shell", description: "Execute shell", inputKeys: ["cmd"]),
        .init(name: "clipboard_history", description: "Read clipboard", inputKeys: ["query"]),
        .init(name: "merge_pr", description: "Merge PR", inputKeys: ["id"])
    ]
    var failWith: Error?

    func connectAndDiscover(endpoint: URL, token: String) async throws -> KumoroRaycastDiscovery {
        if let failWith { throw failWith }
        return KumoroRaycastDiscovery(serverName: "Local MCP", serverVersion: "1.0", tools: tools, resources: [])
    }

    func resolveQuicklinks(query: String, catalog: KumoroRaycastCatalog, endpoint: URL, token: String) async throws -> [KumoroRaycastQuicklink] { [] }
    func readSnippets(query: String, catalog: KumoroRaycastCatalog, endpoint: URL, token: String) async throws -> [KumoroRaycastSnippet] { [] }
}

@Suite struct KumoroMCPHubTests {
    @Test func importsRaycastFreeSnippetsJSONAndRejectsUnsafeEntries() throws {
        let json = """
        [
          {"name": "Client follow-up", "text": "Checking in on the proposal.", "keyword": ";cfu"},
          {"name": "Client follow-up", "text": "Checking in on the proposal.", "keyword": ";cfu"},
          {"name": "Dynamic date", "text": "Today is {date}"},
          {"name": "Secret snippet", "text": "API key sk-1234567890abcdefghijklmnop"},
          {"name": "Bad link", "link": "http://insecure.example.com"},
          {"name": "Good link", "link": "https://github.com/org/repo", "aliases": ["gh"]}
        ]
        """
        var lib = KumoroLocalWorkflowLibrary()
        let report = try KumoroRaycastImport.parseAndMerge(data: Data(json.utf8), into: &lib)
        #expect(report.importedQuicklinks == 1)
        #expect(report.importedSnippets == 1)
        #expect(report.skippedDuplicates == 1)
        #expect(report.rejected.count == 3)
        #expect(lib.snippets.first?.aliases == [";cfu"])
        #expect(lib.quicklinks.first?.name == "Good link")

        // Export -> re-import round-trip produces zero duplicates added.
        let exported = try KumoroRaycastImport.exportJSON(from: lib)
        var lib2 = KumoroLocalWorkflowLibrary()
        let reimport = try KumoroRaycastImport.parseAndMerge(data: exported, into: &lib2)
        #expect(reimport.importedQuicklinks == 1)
        #expect(reimport.importedSnippets == 1)
        #expect(reimport.rejected.isEmpty)
        let dupCheck = try KumoroRaycastImport.parseAndMerge(data: exported, into: &lib2)
        #expect(dupCheck.totalImported == 0 && dupCheck.skippedDuplicates == 2)
    }

    @Test func mcpHubFiltersStrictlyToReadOnlyTools() {
        let fake = MultiServerFakeMCPProvider()
        let allowed = KumoroMCPHub.readOnlyTools(from: fake.tools)
        #expect(allowed.map(\.name) == ["list_issues", "get_repository"])
    }

    @MainActor @Test func multiServerProfilesIsolateTokensEnforceLoopbackAndScrubErrors() async throws {
        let suiteName = "kumoro-mcphub-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var stores: [String: ScopedMemoryTokenStore] = [:]
        let settings = KumoroRaycastSettings(
            defaults: defaults,
            tokenStore: ScopedMemoryTokenStore(),
            serverTokenStoreFactory: { account in
                if let s = stores[account] { return s }
                let s = ScopedMemoryTokenStore()
                stores[account] = s
                return s
            }
        )

        #expect(throws: Error.self) {
            _ = try settings.addMCPServer(name: "Remote", endpoint: "https://example.com/mcp")
        }
        let s1 = try settings.addMCPServer(name: "GitHub Local", endpoint: "http://127.0.0.1:7301/mcp")
        let s2 = try settings.addMCPServer(name: "Linear Local", endpoint: "http://localhost:7302/mcp")
        try settings.saveServerToken("tok-gh-secret", for: s1.id)
        try settings.saveServerToken("tok-lin-secret", for: s2.id)
        #expect(settings.hasServerToken(for: s1.id) && settings.hasServerToken(for: s2.id))

        let fake = MultiServerFakeMCPProvider()
        await settings.testMCPServer(id: s1.id, using: fake)
        #expect(settings.serverReadOnlyTools[s1.id]?.map(\.name) == ["list_issues", "get_repository"])
        #expect(settings.serverStatuses[s1.id] == .connected(tools: 2, resources: 0))

        fake.failWith = NSError(domain: "test", code: 401, userInfo: [NSLocalizedDescriptionKey: "bad tok-lin-secret"])
        await settings.testMCPServer(id: s2.id, using: fake)
        if case .unavailable(let msg) = settings.serverStatuses[s2.id] {
            #expect(!msg.contains("tok-lin-secret") && msg.contains("[redacted]"))
        } else {
            Issue.record("Expected unavailable status for s2")
        }

        // Removing s1 wipes only s1's token, leaving s2 intact.
        settings.removeMCPServer(id: s1.id)
        #expect(stores[s1.keychainAccount]?.value == nil)
        #expect(stores[s2.keychainAccount]?.value == "tok-lin-secret")
    }

    @Test func launcherSearchSurfacesFreeQuicklinksAndSnippetsInstantly() {
        let links = [KumoroRaycastQuicklink(id: "q1", name: "Launch Dashboard", aliases: ["launch"], urlString: "https://linear.app/launch", source: .localLibrary)]
        let snippets = [KumoroRaycastSnippet(id: "s1", name: "Client Follow-Up", aliases: [";cfu"], text: "Checking in!", source: .localLibrary)]

        let linkHits = KumoroLauncherIndex.search(query: "launch", quicklinks: links, snippets: snippets)
        #expect(linkHits.contains { $0.category == .workflows && $0.title == "Launch Dashboard" })

        let snipHits = KumoroLauncherIndex.search(query: ";cfu", quicklinks: links, snippets: snippets)
        #expect(snipHits.contains { $0.category == .workflows && $0.title == "Copy “Client Follow-Up”" })

        // Off/empty lists return zero workflow items.
        let offHits = KumoroLauncherIndex.search(query: "launch")
        #expect(!offHits.contains { $0.category == .workflows })
    }
}
