import Foundation
import Testing
@testable import Kumoro

/// Answers requests from a script and records them. Nothing here reaches the network.
final class FakeAPI: @unchecked Sendable {
    struct Answer {
        var status = 200
        var headers: [String: String] = [:]
        var lines: [String] = []
        /// Never ends by itself: only a cancelled request stops it.
        var hangs = false
    }
    private let lock = NSLock()
    private var answers: [Answer]
    private var _requests: [URLRequest] = []
    private var _stopped = 0
    var requests: [URLRequest] { lock.withLock { _requests } }
    var stopped: Int { lock.withLock { _stopped } }

    init(_ answers: [Answer]) { self.answers = answers }

    var transport: KumoroAPITransport {
        { [self] request in
            let answer: Answer = lock.withLock {
                _requests.append(request)
                return answers.isEmpty ? Answer(status: 500) : answers.removeFirst()
            }
            let lines = AsyncThrowingStream<String, Error> { out in
                out.onTermination = { reason in
                    if case .cancelled = reason { self.lock.withLock { self._stopped += 1 } }
                }
                for line in answer.lines { out.yield(line) }
                if !answer.hangs { out.finish() }
            }
            return KumoroAPIResponse(status: answer.status, headers: answer.headers, lines: lines)
        }
    }

    func body(_ i: Int) throws -> [String: Any] {
        let data = try #require(requests.indices.contains(i) ? requests[i].httpBody : nil)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A normal Messages API stream, as in Anthropic's docs: a thinking block, then the text in two parts.
    static func claude(_ first: String, _ second: String = "", stop: String = "end_turn", ends: Bool = true) -> Answer {
        func json(_ o: [String: Any]) -> String {
            "data: " + String(decoding: (try? JSONSerialization.data(withJSONObject: o)) ?? Data(), as: UTF8.self)
        }
        let details: Any = stop == "refusal" ? ["category": NSNull(), "explanation": "Not allowed."] as [String: Any] : NSNull()
        var lines = [
            "event: message_start",
            json(["type": "message_start", "message": ["model": "claude-sonnet-5-6", "content": [Any](),
                  "usage": ["input_tokens": 20, "cache_read_input_tokens": 900, "cache_creation_input_tokens": 80, "output_tokens": 1]]]),
            json(["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": ""]]),
            json(["type": "ping"]),
            json(["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": ""]]),
            json(["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig-1"]]),
            json(["type": "content_block_stop", "index": 0]),
            json(["type": "content_block_start", "index": 1, "content_block": ["type": "text", "text": ""]]),
            json(["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": first]]),
            json(["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": second]]),
            json(["type": "content_block_stop", "index": 1]),
            json(["type": "something_new"]),
            json(["type": "message_delta", "delta": ["stop_reason": stop, "stop_details": details] as [String: Any],
                  "usage": ["output_tokens": 15]]),
        ]
        if ends { lines.append(json(["type": "message_stop"])) }
        return Answer(lines: lines)
    }

    static func error(_ status: Int, type: String, message: String = "No.", code: String? = nil, headers: [String: String] = [:]) -> Answer {
        var error: [String: Any] = ["type": type, "message": message]
        if let code { error["details"] = ["error_code": code] }
        let data = (try? JSONSerialization.data(withJSONObject: ["type": "error", "error": error])) ?? Data()
        return Answer(status: status, headers: headers, lines: [String(decoding: data, as: UTF8.self)])
    }
}

/// Remembers a token in memory; counts how often it's read.
final class FakeTokenStore: KumoroTokenStoring, @unchecked Sendable {
    var token: String?
    var reads = 0
    init(_ token: String? = nil) { self.token = token }
    func save(_ token: String) throws { self.token = token }
    func load() -> String? { reads += 1; return token }
    func delete() { token = nil }
}

private final class Snapshots: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ s: String) { lock.withLock { all.append(s) } }
    var list: [String] { lock.withLock { all } }
}

@Suite struct KumoroAPIPlannerTests {
    static let secret = "sk-ant-api03-TESTtestTEST1234567890"

    private func turn(_ text: String, picture: Data? = nil) -> KumoroTurn {
        KumoroTurn(goal: text, revision: 1, screenText: "e1 [button] Save", picture: picture, pictureSize: nil, recent: [], results: [], steer: nil)
    }

    private func planner(_ api: FakeAPI, choice: KumoroAPIChoice = .init(), timeout: TimeInterval = 5, caching: Bool = true,
                         key: String? = KumoroAPIPlannerTests.secret) -> KumoroAPIPlanner {
        KumoroAPIPlanner(choice: choice, timeout: timeout, system: "SYSTEM", caching: caching, key: { _ in key }, transport: api.transport)
    }

    private func problem(_ api: FakeAPI, choice: KumoroAPIChoice = .init()) async -> KumoroAPIProblem? {
        do { _ = try await planner(api, choice: choice).next(turn("x")) { _ in }; return nil } catch { return error as? KumoroAPIProblem }
    }

    // MARK: addresses and keys

    @Test func onlyPlainHttpsServersElsewhereAreAccepted() {
        #expect(KumoroAPIEndpoint(" https://API.openai.com/v1/ ")?.base == "https://api.openai.com/v1")
        #expect(KumoroAPIEndpoint("https://example.com:8443/api")?.host == "example.com:8443")
        for bad in ["http://api.openai.com/v1", "https://127.0.0.1:1234/v1", "https://localhost/v1", "https://me:pw@example.com",
                    "https://example.com/v1?key=1", "ftp://example.com", "api.openai.com", ""] {
            #expect(KumoroAPIEndpoint(bad) == nil, "\(bad)")
        }
    }

    @Test func aKeyForAnotherCompanyIsStoppedBeforeItIsSaved() throws {
        var openAI = KumoroAPIChoice()
        openAI.provider = .openAI
        #expect(try KumoroAPIKeyCheck.clean("  \(Self.secret)\n", for: .init()) == Self.secret)
        #expect(throws: KumoroAPIKeyCheck.Problem.otherCompany("OpenAI")) { try KumoroAPIKeyCheck.clean(Self.secret, for: openAI) }
        #expect(throws: KumoroAPIKeyCheck.Problem.otherCompany("Anthropic")) { try KumoroAPIKeyCheck.clean("sk-proj-abcdef123", for: .init()) }
        #expect(throws: KumoroAPIKeyCheck.Problem.adminKey) { try KumoroAPIKeyCheck.clean("sk-ant-admin01-abcdef", for: .init()) }
        #expect(throws: KumoroAPIKeyCheck.Problem.empty) { try KumoroAPIKeyCheck.clean(" \n", for: .init()) }
        #expect(throws: KumoroAPIKeyCheck.Problem.notAKey) { try KumoroAPIKeyCheck.clean("sk-ant-abc\r\nX-Other: 1", for: .init()) }
    }

    @Test func theKeychainIsAskedOnceAndNeverJustToShowThatAKeyExists() throws {
        let store = FakeTokenStore("saved-key-123")
        let keys = KumoroAPIKeys(store: { _ in store }, isStored: { _ in store.token != nil })
        #expect(keys.has("a.com") && store.reads == 0)
        #expect(keys.key(for: "a.com") == "saved-key-123" && keys.key(for: "a.com") == "saved-key-123")
        #expect(store.reads == 1)
        keys.delete("a.com")
        #expect(!keys.has("a.com") && keys.key(for: "a.com") == nil && keys.key(for: "a.com") == nil)
        #expect(store.reads == 2)   // a missing or refused key isn't asked for again…
        keys.retry("a.com")
        _ = keys.key(for: "a.com")
        #expect(store.reads == 3)   // …until the user presses Test key
        try keys.save("new-key-456", for: "a.com")
        #expect(keys.key(for: "a.com") == "new-key-456" && store.reads == 3)
    }

    @Test func settingsKeepTheChoiceAndNoSecret() throws {
        let name = "kumoro-api-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(KumoroAPIChoice.saved(defaults) == KumoroAPIChoice())
        var choice = KumoroAPIChoice()
        choice.claudeModel = "claude-opus-5-6"
        choice.save(defaults)
        #expect(KumoroAPIChoice.saved(defaults) == choice)
        choice.claudeModel = "a-model-that-is-gone"
        choice.save(defaults)
        #expect(KumoroAPIChoice.saved(defaults).claudeModel == KumoroAPIChoice().claudeModel)
        #expect(choice.endpoint == .anthropic && choice.who == "Anthropic")
    }

    // MARK: the request

    @Test func theRequestGoesOnlyToAnthropicWithTheKeyOnlyInItsHeader() async throws {
        let api = FakeAPI([FakeAPI.claude("done")])
        _ = try await planner(api).next(turn("Save it", picture: Data([1, 2, 3]))) { _ in }
        let request = try #require(api.requests.first)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages" && request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + Self.secret)
        #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        let raw = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(!raw.contains(Self.secret) && !raw.contains("temperature") && !raw.contains("\"thinking\""))
        let body = try api.body(0)
        #expect(body["model"] as? String == "claude-sonnet-5-6" && body["stream"] as? Bool == true)
        #expect((body["output_config"] as? [String: Any])?["effort"] as? String == "low")
        let system = try #require((body["system"] as? [[String: Any]])?.first)
        #expect(system["text"] as? String == "SYSTEM" && system["cache_control"] != nil && body["cache_control"] != nil)
        let content = try #require((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["text", "image"])
        #expect((content[1]["source"] as? [String: Any])?["data"] as? String == Data([1, 2, 3]).base64EncodedString())
    }

    @Test func aOneOffRequestDoesNotPayToCacheItsConversation() async throws {
        let api = FakeAPI([FakeAPI.claude("ALLOW")])
        _ = try await planner(api, caching: false).next(turn("x")) { _ in }
        #expect(try api.body(0)["cache_control"] == nil)
    }

    @Test func theDebugLogNamesPicturesInsteadOfHoldingThem() {
        for provider in KumoroAPIProvider.allCases {
            let sent = KumoroAPIRequest.message(turn("x", picture: Data([9, 9, 9])), provider: provider, pictures: true)
            let logged = KumoroAPIRequest.logged(sent)["content"] as? [[String: Any]]
            #expect(logged?.count == 2 && logged?.last?.count == 1 && logged?.last?["type"] as? String == "picture")
        }
    }

    // MARK: the answer

    @Test func textStreamsInAsItArrivesAndUsageCountsTheCache() async throws {
        let api = FakeAPI([FakeAPI.claude("c e1\n", "done Saved.")]), seen = Snapshots()
        let p = planner(api)
        let reply = try await p.next(turn("Save it")) { seen.add($0) }
        #expect(reply == "c e1\ndone Saved." && seen.list == ["c e1\n", "c e1\ndone Saved."])
        #expect(p.resolvedModel == "claude-sonnet-5-6" && p.acceptsPictures)
        #expect(p.tokenUsage.input == 1000 && p.tokenUsage.cached == 900 && p.tokenUsage.output == 15)
    }

    @Test func laterTurnsSendTheConversationBackUnchangedUntilANewGoal() async throws {
        let api = FakeAPI([FakeAPI.claude("one"), FakeAPI.claude("two"), FakeAPI.claude("three")])
        let p = planner(api)
        await p.begin(goal: "a")
        _ = try await p.next(turn("first")) { _ in }
        _ = try await p.next(turn("second")) { _ in }
        let first = try #require(try api.body(0)["messages"] as? [[String: Any]])
        let second = try #require(try api.body(1)["messages"] as? [[String: Any]])
        #expect(second.map { $0["role"] as? String } == ["user", "assistant", "user"])
        #expect((second[0] as NSDictionary).isEqual(to: first[0]))
        let answer = try #require(second[1]["content"] as? [[String: Any]])
        #expect(answer.map { $0["type"] as? String } == ["thinking", "text"])
        #expect(answer[0]["signature"] as? String == "sig-1" && answer[0]["thinking"] as? String == "" && answer[1]["text"] as? String == "one")
        await p.begin(goal: "b")
        _ = try await p.next(turn("third")) { _ in }
        #expect((try api.body(2)["messages"] as? [[String: Any]])?.count == 1)
    }

    @Test func anIncompleteDeclinedOrCutOffAnswerIsNeverUsed() async throws {
        #expect(await problem(FakeAPI([FakeAPI.claude("c e1", stop: "max_tokens")])) == .cutOff)
        #expect(await problem(FakeAPI([FakeAPI.claude("c e1", stop: "refusal")])) == .declined("Not allowed."))
        #expect(await problem(FakeAPI([FakeAPI.claude("c e1", ends: false)])) == .incomplete("Anthropic"))
        #expect(await problem(FakeAPI([.init(lines: [#"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#])])) == .down("Anthropic"))
        // The failed turn isn't part of the next request.
        let api = FakeAPI([FakeAPI.claude("c e1", stop: "max_tokens"), FakeAPI.claude("ok")])
        let p = planner(api)
        await #expect(throws: KumoroAPIProblem.cutOff) { try await p.next(turn("a")) { _ in } }
        _ = try await p.next(turn("b")) { _ in }
        #expect((try api.body(1)["messages"] as? [[String: Any]])?.count == 1)
    }

    // MARK: errors

    @Test func serverErrorsBecomePlainMessages() async {
        let cases: [(FakeAPI.Answer, KumoroAPIProblem)] = [
            (FakeAPI.error(401, type: "authentication_error"), .badKey("Anthropic")),
            (FakeAPI.error(402, type: "billing_error"), .noCredit("Anthropic")),
            (FakeAPI.error(400, type: "invalid_request_error", message: "Your credit balance is too low to access the Anthropic API."), .noCredit("Anthropic")),
            (FakeAPI.error(429, type: "rate_limit_error", code: "enforced_spend_limit_reached"), .spendLimit("Anthropic")),
            (FakeAPI.error(429, type: "rate_limit_error", headers: ["retry-after": "60"]), .busy("Anthropic")),
            (FakeAPI.error(403, type: "permission_error"), .notAllowed("Anthropic")),
            (FakeAPI.error(404, type: "not_found_error"), .noModel("Anthropic", model: "claude-sonnet-5-6")),
            (FakeAPI.error(413, type: "request_too_large"), .tooLarge),
            (FakeAPI.error(529, type: "overloaded_error", headers: ["x-should-retry": "false"]), .down("Anthropic")),
            (FakeAPI.Answer(status: 307, headers: ["location": "https://elsewhere.example"]), .redirected("Anthropic")),
            (FakeAPI.error(400, type: "invalid_request_error", message: "messages: too odd"), .rejected("Anthropic", "messages: too odd")),
        ]
        for (answer, expected) in cases {
            let api = FakeAPI([answer])
            #expect(await problem(api) == expected)
            #expect(api.requests.count == 1)
            #expect(expected.localizedDescription.count > 10)
        }
    }

    @Test func anEchoedKeyNeverReachesAMessage() async {
        let echo = "Bad key \(Self.secret) or sk-ab***wxyz here"
        for (status, type) in [(400, "invalid_request_error"), (401, "authentication_error"), (418, "teapot")] {
            let text = await problem(FakeAPI([FakeAPI.error(status, type: type, message: echo)]))?.localizedDescription ?? ""
            #expect(!text.isEmpty && !text.contains("TESTtest") && !text.contains("wxyz"))
        }
        #expect(KumoroAPIProblem.scrub("use claude-sonnet-5-6 or gpt-4o-mini", key: "k-1") == "use claude-sonnet-5-6 or gpt-4o-mini")
    }

    @Test func aPassingProblemIsTriedAgainAndAFinalOneIsNot() async throws {
        let api = FakeAPI([FakeAPI.error(529, type: "overloaded_error", headers: ["retry-after": "0"]), FakeAPI.claude("ok")])
        #expect(try await planner(api).next(turn("x")) { _ in } == "ok")
        #expect(api.requests.count == 2)
        func wait(_ status: Int, _ headers: [String: String] = [:], attempt: Int = 0, _ p: KumoroAPIProblem = .down("A")) -> Double? {
            KumoroAPIRetry.wait(status: status, headers: headers, attempt: attempt, problem: p)
        }
        #expect(wait(500) == 0.5 && wait(500, attempt: 1) == 1 && wait(500, attempt: 2) == nil)
        #expect(wait(429, ["retry-after": "3"], .busy("A")) == 3 && wait(429, ["retry-after": "30"], .busy("A")) == nil)
        #expect(wait(429, [:], .noCredit("A")) == nil && wait(500, ["x-should-retry": "false"]) == nil && wait(400) == nil)
    }

    @Test func withoutAKeyNothingIsSent() async {
        let api = FakeAPI([])
        let p = planner(api, key: nil)
        await #expect(throws: KumoroAPIProblem.noKey("Anthropic")) { try await p.next(turn("x")) { _ in } }
        #expect(api.requests.isEmpty)
    }

    // MARK: stopping

    @Test func cancelStopsTheRequestAtOnce() async throws {
        var answer = FakeAPI.claude("c e1", ends: false)
        answer.hangs = true
        let api = FakeAPI([answer, FakeAPI.claude("fresh")]), seen = Snapshots()
        let p = planner(api, timeout: 30)
        let work = Task { try await p.next(turn("x")) { seen.add($0) } }
        for _ in 0..<200 where seen.list.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let start = Date()
        p.cancel()
        await #expect(throws: KumoroAPIProblem.cancelled) { try await work.value }
        #expect(Date().timeIntervalSince(start) < 2 && api.stopped == 1)
        // The next goal starts clean.
        _ = try await p.next(turn("y")) { _ in }
        #expect((try api.body(1)["messages"] as? [[String: Any]])?.count == 1)
    }

    @Test func aSilentServerTimesOut() async {
        let api = FakeAPI([.init(hangs: true)])
        let p = planner(api, timeout: 0.1)
        await #expect(throws: KumoroAPIProblem.slow("Anthropic")) { try await p.next(turn("x")) { _ in } }
        #expect(api.stopped == 1)
    }

    // MARK: OpenAI-compatible services

    private var openAI: KumoroAPIChoice {
        var c = KumoroAPIChoice()
        c.provider = .openAI
        c.openAIModel = "gpt-4o"
        return c
    }

    @Test func aCompatibleServiceGetsItsOwnFormat() async throws {
        let api = FakeAPI([.init(lines: [
            #"data: {"model":"gpt-4o-2024","choices":[{"delta":{"role":"assistant","content":""}}]}"#,
            #"data: {"choices":[{"delta":{"content":"do"}}]}"#, #"data: {"choices":[{"delta":{"content":"ne"},"finish_reason":"stop"}]}"#,
            #"data: {"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":3,"prompt_tokens_details":{"cached_tokens":4}}}"#, "data: [DONE]"])])
        let seen = Snapshots(), p = planner(api, choice: openAI, key: "sk-proj-testkey-123")
        #expect(try await p.next(turn("x", picture: Data([7]))) { seen.add($0) } == "done")
        #expect(seen.list == ["do", "done"] && p.resolvedModel == "gpt-4o-2024")
        #expect(p.tokenUsage.input == 12 && p.tokenUsage.output == 3 && p.tokenUsage.cached == 4)
        #expect(api.requests.first?.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(api.requests.first?.value(forHTTPHeaderField: "anthropic-version") == nil)
        let messages = try #require(try api.body(0)["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user"])
        #expect((messages[1]["content"] as? [[String: Any]])?.last?["type"] as? String == "image_url")
    }

    @Test func aSettingTheServiceRefusesIsLeftOutAndOutOfCreditIsClear() async throws {
        let api = FakeAPI([.init(status: 400, lines: [#"{"error":{"message":"Unsupported parameter: 'max_completion_tokens'","type":"invalid_request_error"}}"#]),
                           .init(lines: [#"data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}"#, "data: [DONE]"])])
        #expect(try await planner(api, choice: openAI).next(turn("x")) { _ in } == "ok")
        #expect(try api.body(0)["max_completion_tokens"] != nil && api.body(1)["max_completion_tokens"] == nil)
        let broke = FakeAPI([.init(status: 429, lines: [#"{"error":{"message":"No credit","type":"insufficient_quota","code":"credit_balance_exhausted"}}"#])])
        #expect(await problem(broke, choice: openAI) == .noCredit("OpenAI"))
        #expect(broke.requests.count == 1)
        var none = openAI
        none.openAIModel = " "
        #expect(await problem(FakeAPI([]), choice: none) == .noModelChosen)
    }

    // MARK: Test key

    @MainActor @Test func onlyTheTestButtonSendsATest() async throws {
        let store = FakeTokenStore(), api = FakeAPI([.init(lines: ["{}"]), FakeAPI.error(401, type: "authentication_error")])
        let account = KumoroAPIAccount(keys: KumoroAPIKeys(store: { _ in store }, isStored: { _ in store.token != nil }), transport: api.transport)
        let choice = KumoroAPIChoice()
        #expect(account.hasKey(choice) == nil)
        account.refresh(choice)
        #expect(account.hasKey(choice) == false)
        #expect(!account.save("sk-proj-wrong-company", for: choice) && account.problem != nil && store.token == nil)
        #expect(account.save(Self.secret, for: choice) && account.hasKey(choice) == true && account.problem == nil)
        #expect(api.requests.isEmpty)   // looking and saving never spend credit
        account.test(choice)
        for _ in 0..<200 where account.check == .running { try await Task.sleep(for: .milliseconds(10)) }
        #expect(account.check == .worked("It works. Claude API · Sonnet 5.6 answered."))
        #expect(api.requests.count == 1)
        #expect(try api.body(0)["max_tokens"] as? Int == 16)
        account.test(choice)
        for _ in 0..<200 where account.check == .running { try await Task.sleep(for: .milliseconds(10)) }
        #expect(account.check == .failed(KumoroAPIProblem.badKey("Anthropic").localizedDescription) && api.requests.count == 2)
        account.remove(choice)
        #expect(account.hasKey(choice) == false && store.token == nil && account.check == .none)
    }

    // MARK: in the session

    @MainActor @Test func theSessionUsesTheKeyEngineForEveryRoleWithTheChosenModel() throws {
        let s = KumoroSession(engine: .api)
        var choice = KumoroAPIChoice()
        choice.claudeModel = "claude-haiku-5-5"
        s.apiChoice = choice
        for role in [KumoroPlannerRole.control, .drawing, .lesson, .review] {
            let p = try #require(s.buildPlanner(role) as? KumoroAPIPlanner)
            #expect(p.model == "claude-haiku-5-5" && p.system == role.instructions)
        }
        #expect(s.modelLabel == "Claude API · Haiku 5.5" && !s.usingLocal)
        s.useAPI(claude: "claude-opus-5-6")
        #expect(s.engine == .api && s.apiChoice.claudeModel == "claude-opus-5-6")
        #expect(KumoroModelPreset.current(engine: .api, speed: .fastest, codexEffort: .low, apiModel: s.apiChoice.model) == .deep)
        #expect(KumoroModelPreset.apply(.fast, to: s) && s.apiChoice.claudeModel == "claude-haiku-5-5" && s.engine == .api)
        choice.provider = .openAI
        s.apiChoice = choice
        #expect(!KumoroModelPreset.apply(.deep, to: s) && s.engine == .api)
    }
}

@Suite struct KumoroConnectTests {
    @Test func everyEngineBelongsToOneChoiceAndAppleIsTheExtra() {
        #expect(KumoroConnectWay.allCases == [.apiKey, .signedIn, .openSource])
        #expect(KumoroConnectWay.of(.api) == .apiKey && KumoroConnectWay.of(.local) == .openSource)
        #expect(KumoroConnectWay.of(.claude) == .signedIn && KumoroConnectWay.of(.codex) == .signedIn)
        #expect(KumoroConnectWay.of(.apple) == nil)
    }

    @Test func statusSaysOnlyWhatWasFound() {
        var f = KumoroConnectFacts(looking: true)
        #expect(f.status(.apiKey) == "Checking…" && f.status(.signedIn) == "Not installed" && f.status(.openSource) == "Looking…")
        #expect(KumoroConnectWay.allCases.allSatisfy { !f.found($0) })
        f.keySaved = false
        f.looking = false
        #expect(f.status(.apiKey) == "No key yet" && !f.found(.apiKey) && f.status(.openSource) == "None found")
        f = KumoroConnectFacts(keySaved: true, claudeInstalled: true, localModels: 1)
        #expect(f.status(.apiKey) == "Key saved" && f.status(.signedIn) == "Claude Code installed" && f.status(.openSource) == "1 model found")
        f.codexInstalled = true
        f.localModels = 3
        #expect(f.status(.signedIn) == "Both installed" && f.status(.openSource) == "3 models found")
        #expect(KumoroConnectWay.allCases.allSatisfy(f.found))
    }
}
