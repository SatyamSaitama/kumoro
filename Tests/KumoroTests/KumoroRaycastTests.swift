import Foundation
import Testing
@testable import Kumoro

private final class InMemoryTokenStore: KumoroTokenStoring, @unchecked Sendable {
    var value: String?
    func save(_ token: String) throws { value = token }
    func load() -> String? { value }
    func delete() { value = nil }
}

private final class FakeRaycastProvider: KumoroRaycastProviding, @unchecked Sendable {
    var discovery = KumoroRaycastDiscovery(
        serverName: "Fake Raycast",
        serverVersion: "1.0",
        tools: [
            .init(name: "search_quicklinks", description: "Search saved Quicklinks", inputKeys: ["query"]),
            .init(name: "get_snippet", description: "Read saved Snippet by name", inputKeys: ["query"]),
            .init(name: "delete_quicklink", description: "Delete Quicklink", inputKeys: ["id"]),
            .init(name: "clipboard_history", description: "List clipboard history", inputKeys: ["query"]),
            .init(name: "run_script_command", description: "Run shell script", inputKeys: ["cmd"])
        ],
        resources: []
    )
    var quicklinks: [KumoroRaycastQuicklink] = []
    var snippets: [KumoroRaycastSnippet] = []
    var failWith: Error?
    private(set) var discoverCalls = 0
    private(set) var quicklinkCalls = 0
    private(set) var snippetCalls = 0

    func connectAndDiscover(endpoint: URL, token: String) async throws -> KumoroRaycastDiscovery {
        discoverCalls += 1
        if let failWith { throw failWith }
        return discovery
    }

    func resolveQuicklinks(query: String, catalog: KumoroRaycastCatalog, endpoint: URL, token: String) async throws -> [KumoroRaycastQuicklink] {
        quicklinkCalls += 1
        if let failWith { throw failWith }
        return quicklinks
    }

    func readSnippets(query: String, catalog: KumoroRaycastCatalog, endpoint: URL, token: String) async throws -> [KumoroRaycastSnippet] {
        snippetCalls += 1
        if let failWith { throw failWith }
        return snippets
    }
}

@Suite struct KumoroRaycastTests {
    @Test func validationEnforcesHTTPSNoCredentialsNoPrivateHostsNoPlaceholders() {
        #expect((try? KumoroRaycastValidation.validateQuicklinkURL("https://linear.app/team/launch").get()) != nil)
        #expect((try? KumoroRaycastValidation.validateQuicklinkURL("https://github.com/org/repo", approvedHosts: ["github.com"]).get()) != nil)

        let badURLs = [
            "",
            "http://example.com",
            "javascript:alert(1)",
            "raycast://extensions/foo/bar",
            "file:///etc/hosts",
            "https://user:pass@example.com/app",
            "https://127.0.0.1/admin",
            "https://localhost/dashboard",
            "https://192.168.1.5/router",
            "https://10.0.0.1/internal",
            "https://printer.local/",
            "https://example.com/search?q={argument}",
            "https://example.com/search?q=%7Bclipboard%7D"
        ]
        for raw in badURLs {
            if case .success(let u) = KumoroRaycastValidation.validateQuicklinkURL(raw) {
                Issue.record("Expected URL to be rejected: \(raw) -> \(u)")
            }
        }
        if case .success = KumoroRaycastValidation.validateQuicklinkURL("https://evil.example/x", approvedHosts: ["github.com"]) {
            Issue.record("Expected unapproved host to be rejected")
        }

        #expect((try? KumoroRaycastValidation.validateSnippetText("Thanks for reaching out — happy to chat Tuesday.").get()) != nil)
        if case .success = KumoroRaycastValidation.validateSnippetText("") { Issue.record("Empty snippet should fail") }
        if case .success = KumoroRaycastValidation.validateSnippetText("Hi {cursor}") { Issue.record("Dynamic snippet should fail") }
        if case .success = KumoroRaycastValidation.validateSnippetText(String(repeating: "a", count: 4001)) { Issue.record("Oversized snippet should fail") }

        #expect((try? KumoroRaycastValidation.validateLoopbackEndpoint("http://127.0.0.1:7265/mcp").get()) != nil)
        #expect((try? KumoroRaycastValidation.validateLoopbackEndpoint("http://localhost:8080/rpc").get()) != nil)
        #expect((try? KumoroRaycastValidation.validateLoopbackEndpoint("http://[::1]:7265/mcp").get()) != nil)
        for badEP in ["https://example.com/mcp", "http://user:pw@127.0.0.1:7265/mcp", "http://127.0.0.1:7265/mcp?a=1", "http://192.168.1.2:7265/mcp"] {
            if case .success = KumoroRaycastValidation.validateLoopbackEndpoint(badEP) {
                Issue.record("Expected non-loopback/invalid endpoint to be rejected: \(badEP)")
            }
        }
    }

    @Test func catalogMapsOnlyReadOnlyApprovedCapabilities() {
        let discovery = KumoroRaycastDiscovery(
            serverName: "Test", serverVersion: "1",
            tools: [
                .init(name: "delete_quicklink", description: "Delete quicklink", inputKeys: ["id"]),
                .init(name: "search_quicklinks", description: "Search quicklinks", inputKeys: ["query"]),
                .init(name: "clipboard_history", description: "Clipboard snippet history", inputKeys: ["query"]),
                .init(name: "get_snippet", description: "Get snippet", inputKeys: ["name"]),
                .init(name: "run_script", description: "Run snippet script", inputKeys: ["cmd"])
            ],
            resources: []
        )
        let catalog = KumoroRaycastCatalog.build(from: discovery)
        #expect(catalog.entries[.quicklinks]?.toolName == "search_quicklinks")
        #expect(catalog.entries[.snippets]?.toolName == "get_snippet")
        #expect(catalog.entries[.snippets]?.queryKey == "name")
    }

    @Test func routerBlocksCompoundRequestsAndUnsupportedCapabilities() {
        #expect(KumoroRaycastRouter.parseIntent("insert my follow-up template and send it") == .compoundBlocked("I won’t combine inserting or opening a workflow with sending or deleting automatically. Ask for one step at a time."))
        if case .unsupportedExplicit = KumoroRaycastRouter.parseIntent("raycast clipboard history") {} else {
            Issue.record("Expected explicit unsupported status for clipboard history")
        }
        if case .unsupportedExplicit = KumoroRaycastRouter.parseIntent("raycast passwords") {} else {
            Issue.record("Expected explicit unsupported status for passwords")
        }
        if case .unsupportedExplicit = KumoroRaycastRouter.parseIntent("check raycast calendar") {} else {
            Issue.record("Expected explicit unsupported status for calendar pilot exclusion")
        }
        #expect(KumoroRaycastClient.sanitize("auth error sk-secret-12345", secret: "sk-secret-12345") == "auth error [redacted]")
    }

    @Test func preferencesSearchFindsRaycastInIntegrations() {
        #expect(KumoroPrefsIndex.search("raycast").contains { $0.section == .integrations })
        #expect(KumoroPrefsIndex.search("quicklink").contains { $0.section == .integrations })
        #expect(KumoroPrefsIndex.search("snippet").contains { $0.section == .integrations })
    }

    @MainActor @Test func disconnectHandlesRevokedTokenWithoutLeakingSecret() async throws {
        let suiteName = "kumoro-raycast-err-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = InMemoryTokenStore()
        store.value = "super-private-token"
        let settings = KumoroRaycastSettings(defaults: defaults, tokenStore: store)
        settings.enabled = true
        settings.endpoint = "http://127.0.0.1:7265/mcp"

        let fake = FakeRaycastProvider()
        fake.failWith = NSError(domain: "test", code: 401, userInfo: [NSLocalizedDescriptionKey: "Rejected super-private-token"])
        await settings.testConnection(using: fake)
        if case .unavailable(let msg) = settings.status {
            #expect(!msg.contains("super-private-token"))
            #expect(msg.contains("[redacted]"))
        } else {
            Issue.record("Expected unavailable status, got \(settings.status)")
        }
    }
}

extension KumoroSessionTests {
    @MainActor @Test func raycastOffMeansAbsentZeroProviderCalls() async throws {
        let suiteName = "kumoro-raycast-off-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = InMemoryTokenStore()
        let settings = KumoroRaycastSettings(defaults: defaults, tokenStore: store)
        #expect(!settings.enabled && !settings.quicklinksEnabled && !settings.snippetsEnabled)
        #expect(settings.status == .off)

        let fake = FakeRaycastProvider()
        let planner = FakePlanner(["done Normal response."])
        let s = await makeSession(planner, actor: RecordingActor())
        s.raycastSettings = settings
        s.raycastProvider = fake
        s.submit("Open my launch dashboard")
        await waitUntil { s.goal == nil }
        #expect(fake.discoverCalls == 0 && fake.quicklinkCalls == 0 && fake.snippetCalls == 0)
        #expect(planner.turns.count == 1)
        await s.end(reason: nil)
    }

    @MainActor @Test func raycastLocalQuicklinkOpensValidatedURLAndObserveOnlyBlocks() async throws {
        let suiteName = "kumoro-raycast-ql-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = KumoroRaycastSettings(defaults: defaults, tokenStore: InMemoryTokenStore())
        settings.enabled = true
        settings.quicklinksEnabled = true
        try settings.addLocalQuicklink(name: "Launch dashboard", url: "https://linear.app/team/launch")

        var opened: [URL] = []
        let s = await makeSession(FakePlanner([]), actor: RecordingActor())
        s.raycastSettings = settings
        s.raycastOpenURL = { url in opened.append(url); return true }
        s.submit("Open my launch dashboard")
        await waitUntil { s.goal == nil }
        #expect(opened.map(\.absoluteString) == ["https://linear.app/team/launch"])
        #expect(s.reply == "Launch dashboard is open.")

        // Watch-only mode blocks mutations/opens.
        s.permission = .observeOnly
        opened.removeAll()
        s.submit("Open my launch dashboard")
        await waitUntil { s.goal == nil }
        #expect(opened.isEmpty)
        #expect(s.lastError != nil)
        await s.end(reason: nil)
    }

    @MainActor @Test func raycastSnippetDisambiguationApprovalAndDraftDriftGuard() async throws {
        let suiteName = "kumoro-raycast-sn-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = InMemoryTokenStore()
        store.value = "tok-secret-999"
        let settings = KumoroRaycastSettings(defaults: defaults, tokenStore: store)
        settings.enabled = true
        settings.snippetsEnabled = true
        settings.endpoint = "http://127.0.0.1:7265/mcp"

        let fake = FakeRaycastProvider()
        fake.snippets = [
            .init(id: "s1", name: "Client follow-up", text: "Hi, checking in on our proposal.", source: .raycastMCP),
            .init(id: "s2", name: "Interview follow-up", text: "Thanks for speaking with our team today.", source: .raycastMCP)
        ]
        await settings.testConnection(using: fake)
        #expect(settings.catalog.supports(.snippets))

        let actor = RecordingActor()
        let s = await makeSession(FakePlanner([]), actor: actor)
        s.raycastSettings = settings
        s.raycastProvider = fake
        var focus = 10
        s.inputState = { .init(pid: 99, app: "Mail", window: 5, focus: focus, focusRole: "AXTextArea", focusLabel: "Draft", blocked: false) }

        s.submit("Insert my follow-up template in this draft")
        await waitUntil { s.goal == nil }
        #expect(s.reply == "Client follow-up or Interview follow-up?")
        #expect(actor.ran.isEmpty)

        // User answers ambiguity; Kumoro asks approval, then verifies draft didn't change.
        s.submit("Client follow-up")
        await waitUntil { s.approval != nil || s.goal == nil }
        #expect(s.approval != nil)
        s.approve()
        await waitUntil { s.goal == nil }
        #expect(actor.ran == [.type(nil, text: "Hi, checking in on our proposal.", replace: false)])
        #expect(s.reply == "Inserted your Client follow-up.")

        // Draft drift while waiting for approval stops before typing.
        fake.snippets = [.init(id: "s3", name: "Meeting notes template", text: "Agenda:\n- Item 1", source: .raycastMCP)]
        actor.ran.removeAll()
        s.submit("Put my meeting notes template here")
        await waitUntil { s.approval != nil || s.goal == nil }
        #expect(s.approval != nil)
        focus = 11
        s.approve()
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty)
        #expect(s.lastError?.contains("destination changed") == true)

        // Disconnect wipes Keychain token and catalog.
        settings.disconnect()
        #expect(store.value == nil)
        #expect(!settings.catalog.supports(.snippets))
        #expect(!settings.enabled)
        await s.end(reason: nil)
    }
}
