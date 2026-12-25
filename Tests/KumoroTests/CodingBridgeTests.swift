import Foundation
import Testing
@testable import Kumoro

@Suite(.serialized) @MainActor struct CodingBridgeTests {
    private func post(_ url: URL, token: String?, _ body: [String: Any]) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    @Test func aJobGetsItsOwnAddressAndNeedsTheSecret() async throws {
        let bridge = CodingBridge.shared
        #expect(await bridge.ensureStarted())
        let job = CodingBridge.Job(id: UUID(), folder: URL(fileURLWithPath: "/tmp"))
        let cfg = try #require(bridge.mcpConfig(for: job))
        let server = try #require(((try JSONSerialization.jsonObject(with: Data(cfg.utf8)) as? [String: Any])?["mcpServers"] as? [String: Any])?["kumoro"] as? [String: Any])
        let url = try #require(URL(string: server["url"] as? String ?? ""))
        #expect(url.host == "127.0.0.1" && url.path == "/mcp/\(job.id.uuidString)")
        let token = try #require((server["headers"] as? [String: String])?["Authorization"]).replacingOccurrences(of: "Bearer ", with: "")

        // No secret, or the wrong one: refused.
        #expect(try await post(url, token: nil, ["jsonrpc": "2.0", "id": 1, "method": "ping"]).0 == 401)
        #expect(try await post(url, token: "nope", ["jsonrpc": "2.0", "id": 1, "method": "ping"]).0 == 401)
        // Another job's address, or one that never existed: not found.
        let other = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        #expect(try await post(other, token: token, ["jsonrpc": "2.0", "id": 1, "method": "ping"]).0 == 404)

        // The MCP handshake and the tool list.
        let (s1, init1) = try await post(url, token: token, ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]])
        #expect(s1 == 200 && ((init1["result"] as? [String: Any])?["protocolVersion"] as? String) == "2025-11-25")
        #expect(((init1["result"] as? [String: Any])?["instructions"] as? String)?.contains("look") == true)
        let (_, list) = try await post(url, token: token, ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let names = (((list["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        #expect(Set(names) == ["look", "point", "highlight", "say", "ask", "approve"])
        #expect((try await post(url, token: token, ["jsonrpc": "2.0", "method": "notifications/initialized"])).0 == 202)

        // A call that needs a picture first says so, rather than guessing.
        let (_, pt) = try await post(url, token: token, ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "point", "arguments": ["x": 5, "y": 5]]])
        let res = try #require(pt["result"] as? [String: Any])
        #expect(res["isError"] as? Bool == true)
        #expect((((res["content"] as? [[String: Any]])?.first?["text"]) as? String)?.contains("look first") == true)
        // Unknown tools are a JSON-RPC error.
        let (_, bad) = try await post(url, token: token, ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "rm_rf", "arguments": [:]]])
        #expect(bad["error"] != nil)

        // Once the job is over, its address stops working.
        bridge.finish(job.id)
        #expect(try await post(url, token: token, ["jsonrpc": "2.0", "id": 5, "method": "ping"]).0 == 404)
    }

    @Test func claudeIsHandedTheToolsAndTheSecret() {
        let args = CodingAgents.arguments(.claudeCode, mode: .edits, prompt: "hi", folder: URL(fileURLWithPath: "/p"), extraDir: nil, images: [],
                                          lastMessageFile: URL(fileURLWithPath: "/tmp/x"), mcp: (config: "{\"mcpServers\":{}}", allowed: CodingBridge.allowedTools))
        #expect(args.contains("--mcp-config") && args.contains("{\"mcpServers\":{}}"))
        let allowed = args[(args.firstIndex(of: "--allowedTools") ?? 0) + 1]
        #expect(allowed.contains("mcp__kumoro__look") && !allowed.contains("Bash"))
        // Commands freely, with the tools connected: the shell isn't allowed outright; every question goes to the notch instead.
        let cmds = CodingAgents.arguments(.claudeCode, mode: .commands, prompt: "hi", folder: URL(fileURLWithPath: "/p"), extraDir: nil, images: [],
                                          lastMessageFile: URL(fileURLWithPath: "/tmp/x"), mcp: (config: "{}", allowed: CodingBridge.allowedTools))
        #expect(!cmds[(cmds.firstIndex(of: "--allowedTools") ?? 0) + 1].contains("Bash"))
        #expect(cmds.contains("--permission-prompt-tool") && cmds.contains("mcp__kumoro__approve"))
        // Without the tools (bridge down), commands mode still allows the shell so the job can work.
        let bare = CodingAgents.arguments(.claudeCode, mode: .commands, prompt: "hi", folder: URL(fileURLWithPath: "/p"), extraDir: nil, images: [],
                                          lastMessageFile: URL(fileURLWithPath: "/tmp/x"))
        #expect(bare.contains("Bash") && !bare.contains("--permission-prompt-tool"))
        // Read-only questions never prompt.
        let ro = CodingAgents.arguments(.claudeCode, mode: .readOnly, prompt: "hi", folder: URL(fileURLWithPath: "/p"), extraDir: nil, images: [],
                                        lastMessageFile: URL(fileURLWithPath: "/tmp/x"), mcp: (config: "{}", allowed: CodingBridge.allowedTools))
        #expect(!ro.contains("--permission-prompt-tool"))
        // Codex isn't given Claude's tool server.
        let codex = CodingAgents.arguments(.codex, mode: .edits, prompt: "hi", folder: URL(fileURLWithPath: "/p"), extraDir: nil, images: [],
                                           lastMessageFile: URL(fileURLWithPath: "/tmp/x"), mcp: (config: "{}", allowed: []))
        #expect(!codex.contains("--mcp-config"))
    }

    // MARK: approvals through the real bridge

    private func call(_ url: URL, _ token: String, _ name: String, _ args: [String: Any]) async throws -> String {
        let (_, body) = try await post(url, token: token, ["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": name, "arguments": args]])
        return (((body["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    }
    private func setup(folder: String, free: Bool = false) async throws -> (URL, String, UUID) {
        AppState.shared.persistenceDisabled = true                       // no sounds, notifications or saving from a test
        let bridge = CodingBridge.shared
        #expect(await bridge.ensureStarted())
        let job = CodingBridge.Job(id: UUID(), folder: URL(fileURLWithPath: folder), freeCommands: free)
        let cfg = try #require(bridge.mcpConfig(for: job))
        let server = try #require(((try JSONSerialization.jsonObject(with: Data(cfg.utf8)) as? [String: Any])?["mcpServers"] as? [String: Any])?["kumoro"] as? [String: Any])
        let token = try #require((server["headers"] as? [String: String])?["Authorization"]).replacingOccurrences(of: "Bearer ", with: "")
        return (try #require(URL(string: server["url"] as? String ?? "")), token, job.id)
    }
    /// Waits for the question to reach the notch, answers it like the user would, and returns what was asked.
    private func answerNextQuestion(with answer: String) async throws -> NotchQuestion {
        let app = AppState.shared
        for _ in 0..<100 { if app.pendingQuestion != nil { break }; try await Task.sleep(for: .milliseconds(20)) }
        let q = try #require(app.pendingQuestion)
        app.answerQuestion(q.id, answer)
        return q
    }
    private func verdict(_ text: String) throws -> (String, [String: Any]) {
        let o = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return (o["behavior"] as? String ?? "", o)
    }

    @Test func harmlessThingsGoThroughWithoutAQuestion() async throws {
        let (url, token, id) = try await setup(folder: "/tmp/proj-a"); defer { CodingBridge.shared.finish(id) }
        let v = try verdict(try await call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "git status"]]))
        #expect(v.0 == "allow")
        #expect(AppState.shared.pendingQuestion == nil)
    }

    @Test func aCommandAsksAndYourAnswerDecides() async throws {
        let (url, token, id) = try await setup(folder: "/tmp/proj-b"); defer { CodingBridge.shared.finish(id); AppState.shared.settings.codingAllow["/tmp/proj-b"] = nil }
        async let denied = call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "npm install left-pad"]])
        let q = try await answerNextQuestion(with: "deny")
        #expect(q.title == "Run a command?" && q.detail == "npm install left-pad" && q.warning == nil && q.isApproval)
        #expect(q.options.map(\.id) == ["allow", "always", "deny"])
        let d = try verdict(try await denied)
        #expect(d.0 == "deny" && (d.1["message"] as? String)?.contains("said no") == true)
        // "Always here": allowed, remembered, and the same command then goes straight through.
        async let always = call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "npm install left-pad"]])
        _ = try await answerNextQuestion(with: "always")
        #expect(try verdict(try await always).0 == "allow")
        #expect(AppState.shared.settings.codingAllow["/tmp/proj-b"] == ["Bash:npm install"])
        #expect(try verdict(try await call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "npm install react"]])).0 == "allow")
        #expect(AppState.shared.pendingQuestion == nil)
    }

    @Test func seriousThingsAskEvenWhenCommandsAreFree() async throws {
        let (url, token, id) = try await setup(folder: "/tmp/proj-c", free: true); defer { CodingBridge.shared.finish(id) }
        #expect(try verdict(try await call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "npm test"]])).0 == "allow")   // free: no question
        #expect(AppState.shared.pendingQuestion == nil)
        async let push = call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "git push origin main"]])
        let q = try await answerNextQuestion(with: "deny")
        #expect(q.warning?.contains("pushes") == true && q.options.map(\.id) == ["allow", "deny"])   // no "always" for a push
        #expect(try verdict(try await push).0 == "deny")
    }

    @Test func aQuestionFromTheAgentGetsYourWords() async throws {
        let (url, token, id) = try await setup(folder: "/tmp/proj-d"); defer { CodingBridge.shared.finish(id) }
        async let answer = call(url, token, "ask", ["question": "Tabs or spaces?", "options": ["Tabs", "Spaces"]])
        let q = try await answerNextQuestion(with: "Spaces")
        #expect(q.title == "Tabs or spaces?" && q.options.map(\.label) == ["Tabs", "Spaces"] && q.freeText)
        #expect(try await answer == "Spaces")
    }

    @Test func sayingYesAnswersAnApprovalButALongerRequestDoesNot() async throws {
        let (url, token, id) = try await setup(folder: "/tmp/proj-e"); defer { CodingBridge.shared.finish(id) }
        let app = AppState.shared
        async let r = call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "npm run build"]])
        for _ in 0..<100 { if app.pendingQuestion != nil { break }; try await Task.sleep(for: .milliseconds(20)) }
        #expect(!app.answerPendingQuestion(byText: "yes and also make the header blue please"))     // a new request: not an answer
        #expect(!app.answerPendingQuestion(byText: "what is this"))
        #expect(app.pendingQuestion != nil)
        #expect(app.answerPendingQuestion(byText: "yes"))
        #expect(try verdict(try await r).0 == "allow")
        #expect(app.pendingQuestion == nil)
    }

    @Test func stoppingAJobWithdrawsItsQuestion() async throws {
        let (url, token, id) = try await setup(folder: "/tmp/proj-f"); defer { CodingBridge.shared.finish(id) }
        let app = AppState.shared
        async let r = call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "make deploy"]])
        for _ in 0..<100 { if app.pendingQuestion != nil { break }; try await Task.sleep(for: .milliseconds(20)) }
        let jobQuestion = try #require(app.pendingQuestion)
        #expect(jobQuestion.jobID == id)
        app.dismissQuestions(forJob: id)
        #expect(try verdict(try await r).0 == "deny" && app.pendingQuestion == nil)
    }

    @Test func switchingToRunFreelyFromTheCardAllowsThisAndLaterCommands() async throws {
        let (url, token, id) = try await setup(folder: "/tmp/proj-g"); defer { CodingBridge.shared.finish(id) }
        let app = AppState.shared
        let before = app.settings.codingAgentAccess; defer { app.settings.codingAgentAccess = before }
        app.settings.codingAgentAccess = .edits
        async let r = call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "make build"]])
        for _ in 0..<100 { if app.pendingQuestion != nil { break }; try await Task.sleep(for: .milliseconds(20)) }
        let q = try #require(app.pendingQuestion)
        app.setCodingAccess(.editsAndCommands, answering: q)
        #expect(try verdict(try await r).0 == "allow" && app.pendingQuestion == nil)
        // The next command no longer asks, but a serious one still does.
        #expect(try verdict(try await call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "make test"]])).0 == "allow")
        async let serious = call(url, token, "approve", ["tool_name": "Bash", "input": ["command": "git push origin main"]])
        for _ in 0..<100 { if app.pendingQuestion != nil { break }; try await Task.sleep(for: .milliseconds(20)) }
        #expect(app.pendingQuestion?.warning != nil)
        app.dismissQuestions(forJob: id)
        _ = try await serious
    }
}
