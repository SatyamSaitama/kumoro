import Foundation
import os

struct ChatTurn {
    var role: String  // "system" | "user" | "assistant"
    var content: String
    var images: [Data] = []  // PNG
}

struct ModelInfo: Identifiable, Hashable {
    var id: String
    /// nil when the runtime doesn't report capabilities.
    var supportsVision: Bool?
    var paramsBillions: Double? { ModelInfo.parseParams(id) }

    static func parseParams(_ id: String) -> Double? {
        let s = id.lowercased()
        guard let re = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)b(?![a-z])"#) else { return nil }
        let matches = re.matches(in: s, range: NSRange(s.startIndex..., in: s))
        guard let m = matches.last, let r = Range(m.range(at: 1), in: s) else { return nil }
        return Double(s[r])
    }
}

enum StreamChunk {
    case content(String)
    case reasoning(String)
}

enum GatewayError: LocalizedError {
    case badURL(String)
    case unreachable(String, String)
    case http(Int, String)
    case runtime(String)

    var errorDescription: String? {
        switch self {
        case .badURL(let u): "The endpoint URL “\(u)” is not valid."
        case .unreachable(let name, let why): Self.unreachableText(name, why)
        case .http(let code, let body) where ModelGateway.isContextOverflow(body):
            "The request was longer than the model's context window (HTTP \(code): \(body)). Load the model with a bigger context or one parallel slot."
        case .http(let code, let body): "The model server returned HTTP \(code)\(body.isEmpty ? "" : ": \(body)")"
        case .runtime(let msg): msg
        }
    }

    /// Plain language, never a raw URL error: what happened and the one thing to do.
    static func unreachableText(_ name: String, _ why: String) -> String {
        switch why {
        case Why.notRunning: "\(name) isn’t running, so I can’t answer yet. Start it and I’ll pick up where we left off."
        case Why.timedOut: "\(name) is taking too long to answer. It may still be loading the model — try again in a moment."
        case Why.lost: "The connection to \(name) dropped in the middle. Try again."
        case Why.offline: "I can’t reach \(name) — check your internet connection."
        default: "I couldn’t reach \(name): \(why)"
        }
    }

    enum Why {
        static let notRunning = "not running", timedOut = "timed out", lost = "connection lost", offline = "offline"
    }

    /// Called (on the main actor) when a local model server refuses connections — it isn't running.
    nonisolated(unsafe) static var onServerDown: (@MainActor (ProviderConfig) -> Void)?

    /// The error for a request to `p` that never got an answer, with the reason sorted into plain language.
    static func unreachable(_ p: ProviderConfig, _ error: Error?) -> GatewayError {
        let code = (error as? URLError)?.code
        let why: String = switch code {
        case nil where error == nil: Why.notRunning
        case .cannotConnectToHost?, .cannotFindHost?: p.isLocal ? Why.notRunning : Why.offline
        case .timedOut?: Why.timedOut
        case .networkConnectionLost?: p.isLocal ? Why.notRunning : Why.lost
        case .notConnectedToInternet?, .dnsLookupFailed?: Why.offline
        default: error?.localizedDescription ?? Why.notRunning
        }
        if p.isLocal, why == Why.notRunning, let hook = onServerDown { Task { @MainActor in hook(p) } }
        return .unreachable(p.name, why)
    }

    static func isServerDown(_ error: Error) -> Bool {
        if case .unreachable(_, let why)? = error as? GatewayError { return why == Why.notRunning }
        return false
    }

    /// Errors where trying a different model might help.
    var isAvailabilityProblem: Bool {
        switch self {
        case .unreachable: true
        case .http(let code, _): code == 404 || code >= 500
        default: false
        }
    }
}

/// Adapters for local inference servers. Remote endpoints use the same adapters but are gated by settings.
enum ModelGateway {
    private static func headlessStream(_ p: ProviderConfig, model: String, messages: [[String: Any]],
                                       jsonMode: Bool = false) -> AsyncThrowingStream<String, Error> {
        p.kind == .codex ? CodexRunner.stream(model: model, messages: messages, jsonMode: jsonMode)
            : ClaudeCodeRunner.stream(model: model, messages: messages)
    }
    /// Where a hosted model's request goes instead when it fails (no internet, bad key, out of credits, outage), or while
    /// it's cooling down after a recent failure (`failure` nil = about to send). nil = no fallback: the error stands.
    /// Only ever returns a local model, so a fallback can't send anything anywhere new. Set by AppState.
    nonisolated(unsafe) static var cloudFallback: (@MainActor (ProviderConfig, String, String?) -> (ProviderConfig, String)?)?

    static func complete(_ p: ProviderConfig, model: String, messages: [[String: Any]], tools: [[String: Any]]? = nil,
                         jsonMode: Bool = false, reasoningEffort: String? = nil, maxTokens: Int? = nil,
                         temperature: Double? = nil, repeatPenalty: Double? = nil) async throws -> Completion {
        func run(_ p: ProviderConfig, _ m: String) async throws -> Completion {
            if p.kind.isHeadless {
                // Headless CLIs answer as plain models; coding jobs have their own integration.
                guard tools?.isEmpty ?? true else {
                    throw GatewayError.runtime("\(p.name) runs here as a chat model and can't use the app's agent tools — pick another model for agents.")
                }
                var text = ""
                for try await t in headlessStream(p, model: m, messages: messages, jsonMode: jsonMode) { text += t }
                return Completion(content: text, reasoning: "", toolCalls: [], assistantMessage: ["role": "assistant", "content": text])
            }
            return try await completeDirect(p, model: m, messages: messages, tools: tools, jsonMode: jsonMode, reasoningEffort: reasoningEffort,
                                     maxTokens: maxTokens, temperature: temperature, repeatPenalty: repeatPenalty)
        }
        guard !p.isLocal else { return try await run(p, model) }
        if let fb = await cloudFallback?(p, model, nil) { return try await run(fb.0, fb.1) }
        do { return try await run(p, model) }
        catch is CancellationError { throw CancellationError() }
        catch {
            guard let fb = await cloudFallback?(p, model, error.localizedDescription) else { throw error }
            return try await run(fb.0, fb.1)
        }
    }

    static func streamMessages(_ p: ProviderConfig, model: String, messages: [[String: Any]], jsonMode: Bool = false,
                               reasoningEffort: String? = nil, temperature: Double? = nil, maxTokens: Int? = nil) -> AsyncThrowingStream<String, Error> {
        withCloudFallback(p, model) { prov, m in
            prov.kind.isHeadless ? headlessStream(prov, model: m, messages: messages, jsonMode: jsonMode)
                : streamMessagesDirect(prov, model: m, messages: messages, jsonMode: jsonMode, reasoningEffort: reasoningEffort, temperature: temperature, maxTokens: maxTokens)
        }
    }

    static func stream(_ p: ProviderConfig, model: String, turns: [ChatTurn]) -> AsyncThrowingStream<StreamChunk, Error> {
        withCloudFallback(p, model) { prov, m in
            guard prov.kind.isHeadless else { return streamDirect(prov, model: m, turns: turns) }
            let messages = turns.map { message(prov.kind, role: $0.role, content: $0.content, images: $0.images) }
            let text = headlessStream(prov, model: m, messages: messages)
            return AsyncThrowingStream { c in
                let t = Task { do { for try await s in text { c.yield(.content(s)) }; c.finish() } catch { c.finish(throwing: error) } }
                c.onTermination = { _ in t.cancel() }
            }
        }
    }

    /// A hosted stream that fails before its first word is replayed on the local fallback. Once text has arrived it
    /// isn't switched midway (the answer would be two models stitched together); the error stands.
    private static func withCloudFallback<T>(_ p: ProviderConfig, _ model: String,
                                             _ make: @escaping (ProviderConfig, String) -> AsyncThrowingStream<T, Error>) -> AsyncThrowingStream<T, Error> {
        guard !p.isLocal else { return make(p, model) }
        return AsyncThrowingStream { continuation in
            let task = Task {
                var (prov, m) = (p, model)
                if let fb = await cloudFallback?(p, model, nil) { (prov, m) = fb }
                var started = false
                do {
                    for try await x in make(prov, m) { started = true; continuation.yield(x) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    guard !started, !prov.isLocal, let fb = await cloudFallback?(prov, m, error.localizedDescription) else {
                        continuation.finish(throwing: error); return
                    }
                    do {
                        for try await x in make(fb.0, fb.1) { continuation.yield(x) }
                        continuation.finish()
                    } catch { continuation.finish(throwing: error) }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Every id the provider reports, unfiltered (diagnostics).
    static func rawModelIDs(_ p: ProviderConfig) async throws -> [String] {
        if p.kind.isHeadless { return try await listModels(p).map(\.id) }
        let json = try await getJSON(p, path: "/models")
        return (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    static func listModels(_ p: ProviderConfig, autoStart: Bool = true) async throws -> [ModelInfo] {
        do {
            return try await listModelsOnce(p)
        } catch GatewayError.unreachable where autoStart {
            guard await ModelServerLauncher.shared.ensure(p) else { throw GatewayError.unreachable(p, nil) }
            return try await listModelsOnce(p)
        }
    }

    private static func listModelsOnce(_ p: ProviderConfig) async throws -> [ModelInfo] {
        switch p.kind {
        case .codex:
            guard CodexRunner.cli != nil else { throw GatewayError.unreachable(p.name, "the codex command isn't installed; install Codex and run codex login") }
            return await CodexRunner.listModels()
        case .claudeCode:
            guard ClaudeCodeRunner.cli != nil else { throw GatewayError.unreachable(p.name, "the claude command isn't installed") }
            ClaudeCodeRunner.checkVersion()
            return ClaudeCodeRunner.models.filter { !CloudModels.unsupported.contains($0) }.map { ModelInfo(id: $0, supportsVision: true) }
        case .ollama:
            let json = try await getJSON(p, path: "/api/tags")
            let names = (json["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            var out: [ModelInfo] = []
            for n in names where !n.lowercased().contains("embed") {
                let caps = try? await postJSON(p, path: "/api/show", body: ["model": n])
                let list = caps?["capabilities"] as? [String]
                out.append(ModelInfo(id: n, supportsVision: list.map { $0.contains("vision") }))
            }
            return out
        case .openAICompatible:
            let json = try await getJSON(p, path: "/models")
            let ids = (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            if !p.isLocal {   // hosted: no type info, and the catalog includes image/audio/embedding models
                return ids.filter(CloudModels.isChat).sorted().map { ModelInfo(id: $0, supportsVision: CloudModels.vision($0)) }
            }
            // LM Studio exposes model types (llm / vlm / embeddings) on its native endpoint.
            var types: [String: String] = [:]
            if let root = URL(string: p.baseURL)?.deletingLastPathComponent(),
               let native = try? await getJSON(p, url: root.appendingPathComponent("api/v0/models")) {
                for m in native["data"] as? [[String: Any]] ?? [] {
                    if let id = m["id"] as? String, let t = m["type"] as? String { types[id] = t }
                }
            }
            return ids.filter { types[$0] != "embeddings" && !$0.lowercased().contains("embed") }
                .map { ModelInfo(id: $0, supportsVision: types[$0].map { $0 == "vlm" }) }
        }
    }

    /// Local LM Studio models go through the memory budget first; other providers pass straight through.
    static func admitLocal(_ p: ProviderConfig, _ model: String) async -> String {
        guard p.usesLMStudioManagement else { return model }
        return await ModelBudget.shared.admit(model, interactive: !ModelLanes.background)
    }

    private static func streamDirect(_ p: ProviderConfig, model requested: String, turns: [ChatTurn]) -> AsyncThrowingStream<StreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let budgeted = await admitLocal(p, requested)
                defer { Task { await ModelBudget.shared.done(budgeted) } }
                let model = await ModelLanes.shared.acquire(budgeted)
                defer { Task { await ModelLanes.shared.release(model) } }
                do {
                    var req = try request(p, path: p.kind == .ollama ? "/api/chat" : "/chat/completions")
                    req.httpMethod = "POST"
                    req.timeoutInterval = p.isLocal ? 600 : 60
                    req.httpBody = try JSONSerialization.data(withJSONObject: body(p.kind, model: model, turns: turns))
                    // One retry of the same model on a server error before any output (e.g. LM Studio
                    // returning 500 while the model is still loading). The route never changes here.
                    var attempt = 0
                    var bytes: URLSession.AsyncBytes
                    while true {
                        attempt += 1
                        let b: URLSession.AsyncBytes, response: URLResponse
                        do { (b, response) = try await URLSession.shared.bytes(for: req) }
                        catch let e as URLError where e.code == .cannotConnectToHost && attempt < 2 {
                            guard await ModelServerLauncher.shared.ensure(p) else { throw e }
                            continue
                        }
                        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                            var text = ""
                            for try await line in b.lines { text += line; if text.count > 400 { break } }
                            if attempt < 2 && (http.statusCode >= 500 || text.lowercased().contains("failed to load model") || text.lowercased().contains("model unloaded")) {
                                try await Task.sleep(for: .seconds(4))
                                continue
                            }
                            throw GatewayError.http(http.statusCode, errorMessage(from: text))
                        }
                        bytes = b
                        break
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        switch p.kind {
                        case .ollama:
                            guard let obj = parse(line) else { continue }
                            if let err = obj["error"] as? String { throw GatewayError.runtime(err) }
                            let msg = obj["message"] as? [String: Any]
                            if let t = msg?["thinking"] as? String, !t.isEmpty { continuation.yield(.reasoning(t)) }
                            if let c = msg?["content"] as? String, !c.isEmpty { continuation.yield(.content(c)) }
                            if obj["done"] as? Bool == true { continuation.finish(); return }
                        case .openAICompatible, .claudeCode, .codex:
                            guard line.hasPrefix("data:") else { continue }
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            if payload == "[DONE]" { continuation.finish(); return }
                            guard let obj = parse(payload) else { continue }
                            if let err = obj["error"] as? [String: Any] {
                                throw GatewayError.runtime(err["message"] as? String ?? "Model error")
                            }
                            let delta = ((obj["choices"] as? [[String: Any]])?.first?["delta"]) as? [String: Any]
                            for key in ["reasoning_content", "reasoning"] {
                                if let r = delta?[key] as? String, !r.isEmpty { continuation.yield(.reasoning(r)) }
                            }
                            if let c = delta?["content"] as? String, !c.isEmpty { continuation.yield(.content(c)) }
                        }
                    }
                    continuation.finish()
                } catch let e as URLError where e.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch let e as URLError {
                    continuation.finish(throwing: GatewayError.unreachable(p, e))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: tool-calling (non-streaming) turns

    struct ToolCall { var id: String; var name: String; var arguments: [String: Any] }
    struct Completion {
        var content: String
        var reasoning: String = ""
        var toolCalls: [ToolCall]
        /// The assistant message to append to history before sending tool results back.
        var assistantMessage: [String: Any]
    }

    /// Builds one chat message in the provider's wire format.
    static func message(_ kind: ProviderKind, role: String, content: String, images: [Data] = []) -> [String: Any] {
        if images.isEmpty { return ["role": role, "content": content] }
        switch kind {
        case .ollama:
            return ["role": role, "content": content, "images": images.map { $0.base64EncodedString() }]
        case .openAICompatible, .claudeCode, .codex:
            var parts: [[String: Any]] = [["type": "text", "text": content]]
            for img in images {
                parts.append(["type": "image_url", "image_url": ["url": "data:image/png;base64,\(img.base64EncodedString())"]])
            }
            return ["role": role, "content": parts]
        }
    }

    /// Qwen 3.x always thinks first in LM Studio (the API switches are ignored). When no thinking is wanted, an empty
    /// think block pre-filled as the assistant's turn makes it answer straight away — 0.5–1.5 s instead of 150 hidden tokens.
    static func skipThinking(_ messages: [[String: Any]], model: String, effort: String?, tools: [[String: Any]]?) -> [[String: Any]] {
        let m = model.lowercased()
        guard effort == "none", tools?.isEmpty ?? true, m.contains("qwen3"), messages.last?["role"] as? String == "user" else { return messages }
        return messages + [["role": "assistant", "content": "<think>\n\n</think>\n\n"]]
    }

    /// The `reasoning_effort` to send for what we asked. Local reasoning models think silently unless told otherwise;
    /// only "high" keeps that on, otherwise every agent step pays for hundreds of hidden tokens. Models with no "none"
    /// (gpt-oss, Qwen — which take only low/medium/xhigh) get their lowest setting, "low", instead of a value they reject.
    static func effortValue(_ requested: String, model: String) -> String? {
        let m = model.lowercased()
        if m.contains("gpt-oss") { return requested == "none" ? "low" : requested }
        if requested == "high" { return nil }
        if noNoneEffort(m) { return "low" }
        return "none"
    }

    static func noNoneEffort(_ model: String) -> Bool {
        let m = model.lowercased()
        return m.contains("qwen") || rejectedNone.withLock { $0.contains(m) }
    }

    /// Models whose server turned down "none" at runtime; they get "low" from then on.
    static let rejectedNone = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// A 400 about reasoning_effort: switch to "low" (or drop it) and try again. True when the body changed.
    static func fixRejectedEffort(_ body: inout [String: Any], error: String, model: String) -> Bool {
        let e = error.lowercased()
        guard e.contains("reasoning"), let v = body["reasoning_effort"] as? String else { return false }
        if v == "none" {
            rejectedNone.withLock { _ = $0.insert(model.lowercased()) }
            body["reasoning_effort"] = "low"
        } else {
            body["reasoning_effort"] = nil
        }
        return true
    }

    /// "The provided messages contain images, but X does not support image inputs."
    static func rejectsImages(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("image") && (m.contains("not support") || m.contains("doesn't support") || m.contains("vision") || m.contains("multimodal"))
    }

    /// Removes images from every message (keeping the text), so a text-only model still gets the request —
    /// the screen's text elements are in the prompt anyway. True if anything was removed.
    static func stripImages(_ body: inout [String: Any]) -> Bool {
        guard var msgs = body["messages"] as? [[String: Any]] else { return false }
        var changed = false
        for i in msgs.indices {
            if msgs[i]["images"] != nil { msgs[i]["images"] = nil; changed = true }
            if let parts = msgs[i]["content"] as? [[String: Any]] {
                let text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
                let hadImage = parts.contains { $0["type"] as? String != "text" }
                if hadImage { changed = true }
                msgs[i]["content"] = text + (hadImage ? "\n\n(The screenshot couldn't be sent to this model; use the screen text above.)" : "")
            }
        }
        body["messages"] = msgs
        return changed
    }

    /// The server said the prompt doesn't fit the model's context window.
    static func isContextOverflow(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("context length") || m.contains("context_length") || m.contains("context window")
            || m.contains("tokens to keep") || m.contains("maximum context") || m.contains("too many tokens")
            || m.contains("exceeds the context") || m.contains("context size")
    }

    static func toolResult(_ kind: ProviderKind, call: ToolCall, content: String) -> [String: Any] {
        kind == .ollama ? ["role": "tool", "content": content, "tool_name": call.name]
                        : ["role": "tool", "tool_call_id": call.id, "content": content]
    }

    private static func completeDirect(_ p: ProviderConfig, model requested: String, messages: [[String: Any]], tools: [[String: Any]]?,
                                       jsonMode: Bool, reasoningEffort: String?, maxTokens: Int?,
                                       temperature: Double?, repeatPenalty: Double?) async throws -> Completion {
        let budgeted = await admitLocal(p, requested)
        defer { Task { await ModelBudget.shared.done(budgeted) } }
        let model = await ModelLanes.shared.acquire(budgeted)
        defer { Task { await ModelLanes.shared.release(model) } }
        var req = try request(p, path: p.kind == .ollama ? "/api/chat" : "/chat/completions")
        req.httpMethod = "POST"
        req.timeoutInterval = p.isLocal ? 600 : 60
        var body: [String: Any] = ["model": model, "messages": Self.skipThinking(messages, model: model, effort: reasoningEffort, tools: tools), "stream": false]
        if let tools, !tools.isEmpty { body["tools"] = tools }
        if let repeatPenalty {   // chat banter: discourage echoing what's already in the conversation
            body["frequency_penalty"] = repeatPenalty
            body["presence_penalty"] = repeatPenalty / 2
            body["repeat_penalty"] = 1 + repeatPenalty / 4
        }
        if jsonMode && p.kind == .ollama { body["format"] = "json" }
        Self.applyOutputLimit(maxTokens, kind: p.kind, body: &body)
        Self.applyTemperature(temperature, kind: p.kind, body: &body)
        if let e = reasoningEffort, p.kind == .openAICompatible, let v = Self.effortValue(e, model: model) { body["reasoning_effort"] = v }
        if reasoningEffort == "none" && p.kind == .ollama { body["think"] = false }
        if !p.isLocal && p.kind == .openAICompatible { CloudModels.adapt(&body, provider: p, model: model, jsonMode: jsonMode) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        var attempt = 0
        var dropped = 0
        while true {
            attempt += 1
            let data: Data, response: URLResponse
            do { (data, response) = try await URLSession.shared.data(for: req) }
            catch let e as URLError where e.code == .cancelled { throw CancellationError() }
            catch let e as URLError where e.code == .cannotConnectToHost && attempt < 2 {
                if await ModelServerLauncher.shared.ensure(p) { continue }
                throw GatewayError.unreachable(p, e)
            }
            catch let e as URLError { throw GatewayError.unreachable(p, e) }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let message = errorMessage(from: String(decoding: data.prefix(600), as: UTF8.self))
                // 5xx, or LM Studio failing to load a model while another one is being swapped out: wait and retry once.
                if attempt < 2 && (http.statusCode >= 500 || message.lowercased().contains("failed to load model") || message.lowercased().contains("model unloaded")) {
                    try await Task.sleep(for: .seconds(5)); continue
                }
                if http.statusCode == 400, attempt < 3, Self.fixRejectedEffort(&body, error: message, model: model) {
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    continue
                }
                if http.statusCode == 400, attempt < 3, Self.rejectsImages(message), Self.stripImages(&body) {
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    continue
                }
                // A hosted model that doesn't take one of our parameters: drop it and try again.
                if !p.isLocal, http.statusCode == 400, dropped < 4, CloudModels.dropRejected(&body, error: message) {
                    dropped += 1
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    continue
                }
                throw GatewayError.http(http.statusCode, message)
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw GatewayError.runtime("The model server returned an unreadable response.")
            }
            let msg: [String: Any]
            switch p.kind {
            case .ollama: msg = obj["message"] as? [String: Any] ?? [:]
            case .openAICompatible, .claudeCode, .codex: msg = ((obj["choices"] as? [[String: Any]])?.first?["message"]) as? [String: Any] ?? [:]
            }
            var calls: [ToolCall] = []
            for (i, raw) in (msg["tool_calls"] as? [[String: Any]] ?? []).enumerated() {
                let fn = raw["function"] as? [String: Any] ?? [:]
                let name = fn["name"] as? String ?? ""
                var args: [String: Any] = [:]
                if let a = fn["arguments"] as? [String: Any] { args = a }
                else if let s = fn["arguments"] as? String, let d = s.data(using: .utf8) {
                    args = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
                }
                calls.append(ToolCall(id: raw["id"] as? String ?? "call_\(i)", name: name, arguments: args))
            }
            let rawContent = msg["content"] as? String ?? ""
            let content = ReasoningFilter.visible(rawContent).text
            var reasoning = (msg["reasoning_content"] as? String) ?? (msg["reasoning"] as? String) ?? (msg["thinking"] as? String) ?? ""
            if reasoning.isEmpty, let open = rawContent.range(of: "<think>"), let close = rawContent.range(of: "</think>"), open.upperBound < close.lowerBound {
                reasoning = String(rawContent[open.upperBound..<close.lowerBound])
            }
            var assistant: [String: Any] = ["role": "assistant", "content": msg["content"] as? String ?? ""]
            if let tc = msg["tool_calls"] { assistant["tool_calls"] = tc }
            return Completion(content: content, reasoning: reasoning.trimmingCharacters(in: .whitespacesAndNewlines),
                              toolCalls: calls, assistantMessage: assistant)
        }
    }

    static func toolSchema(name: String, description: String, properties: [String: [String: Any]], required: [String]) -> [String: Any] {
        ["type": "function",
         "function": ["name": name, "description": description,
                      "parameters": ["type": "object", "properties": properties, "required": required]]]
    }

    static func applyTemperature(_ value: Double?, kind: ProviderKind, body: inout [String: Any]) {
        guard let value else { return }
        if kind == .ollama {
            var options = body["options"] as? [String: Any] ?? [:]
            options["temperature"] = value
            body["options"] = options
        } else { body["temperature"] = value }
    }

    static func applyOutputLimit(_ value: Int?, kind: ProviderKind, body: inout [String: Any]) {
        guard let value else { return }
        if kind == .ollama {
            var options = body["options"] as? [String: Any] ?? [:]
            options["num_predict"] = value
            body["options"] = options
        } else { body["max_tokens"] = value }
    }

    /// Streams content deltas for raw wire-format messages (used by talk mode to speak before the reply finishes).
    private static func streamMessagesDirect(_ p: ProviderConfig, model: String, messages: [[String: Any]], jsonMode: Bool,
                                             reasoningEffort: String?, temperature: Double?, maxTokens: Int?) -> AsyncThrowingStream<String, Error> {
        let requested = model
        return AsyncThrowingStream { continuation in
            let task = Task {
                let budgeted = await admitLocal(p, requested)
                defer { Task { await ModelBudget.shared.done(budgeted) } }
                let model = await ModelLanes.shared.acquire(budgeted)
                defer { Task { await ModelLanes.shared.release(model) } }
                do {
                    var req = try request(p, path: p.kind == .ollama ? "/api/chat" : "/chat/completions")
                    req.httpMethod = "POST"
                    req.timeoutInterval = p.isLocal ? 300 : 60
                    var body: [String: Any] = ["model": model, "messages": Self.skipThinking(messages, model: model, effort: reasoningEffort, tools: nil), "stream": true]
                    Self.applyTemperature(temperature, kind: p.kind, body: &body)
                    Self.applyOutputLimit(maxTokens, kind: p.kind, body: &body)
                    if jsonMode && p.kind == .ollama { body["format"] = "json" }
                    if reasoningEffort == "none" {
                        if p.kind == .ollama { body["think"] = false }
                        else if let v = Self.effortValue("none", model: model) { body["reasoning_effort"] = v }
                    }
                    if !p.isLocal && p.kind == .openAICompatible { CloudModels.adapt(&body, provider: p, model: model, jsonMode: jsonMode) }
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    var bytes: URLSession.AsyncBytes
                    var attempt = 0
                    var dropped = 0
                    while true {
                        attempt += 1
                        let response: URLResponse
                        do { (bytes, response) = try await URLSession.shared.bytes(for: req) }
                        catch let e as URLError where e.code == .cannotConnectToHost && attempt < 2 {
                            guard await ModelServerLauncher.shared.ensure(p) else { throw e }
                            continue
                        }
                        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                            var text = ""
                            for try await line in bytes.lines { text += line; if text.count > 400 { break } }
                            let msg = errorMessage(from: text)
                            if attempt < 2 && (http.statusCode >= 500 || msg.lowercased().contains("failed to load model") || msg.lowercased().contains("model unloaded")) {
                                try await Task.sleep(for: .seconds(5)); continue
                            }
                            if http.statusCode == 400, attempt < 3, Self.fixRejectedEffort(&body, error: msg, model: model) {
                                req.httpBody = try JSONSerialization.data(withJSONObject: body)
                                continue
                            }
                            if http.statusCode == 400, attempt < 3, Self.rejectsImages(msg), Self.stripImages(&body) {
                                req.httpBody = try JSONSerialization.data(withJSONObject: body)
                                continue
                            }
                            if !p.isLocal, http.statusCode == 400, dropped < 4, CloudModels.dropRejected(&body, error: msg) {
                                dropped += 1
                                req.httpBody = try JSONSerialization.data(withJSONObject: body)
                                continue
                            }
                            throw GatewayError.http(http.statusCode, msg)
                        }
                        break
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        if p.kind == .ollama {
                            guard let obj = parse(line) else { continue }
                            if let c = (obj["message"] as? [String: Any])?["content"] as? String, !c.isEmpty { continuation.yield(c) }
                            if obj["done"] as? Bool == true { break }
                        } else {
                            guard line.hasPrefix("data:") else { continue }
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            if payload == "[DONE]" { break }
                            guard let obj = parse(payload) else { continue }
                            let delta = ((obj["choices"] as? [[String: Any]])?.first?["delta"]) as? [String: Any]
                            if let c = delta?["content"] as? String, !c.isEmpty { continuation.yield(c) }
                        }
                    }
                    continuation.finish()
                } catch let e as URLError where e.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch let e as URLError {
                    continuation.finish(throwing: GatewayError.unreachable(p, e))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Best-effort value of a string field in a JSON object that may still be streaming in.
    static func partialJSONString(_ raw: String, key: String) -> String? {
        guard let k = raw.range(of: "\"\(key)\"") else { return nil }
        var i = raw[k.upperBound...].drop { $0 == " " || $0 == ":" || $0 == "\n" }
        guard i.first == "\"" else { return nil }
        i = i.dropFirst()
        var out = ""
        var escaped = false
        for ch in i {
            if escaped {
                switch ch { case "n": out += " "; case "t": out += " "; default: out.append(ch) }
                escaped = false
            } else if ch == "\\" { escaped = true }
            else if ch == "\"" { return out }
            else { out.append(ch) }
        }
        return out
    }

    // MARK: helpers

    private static func body(_ kind: ProviderKind, model: String, turns: [ChatTurn]) -> [String: Any] {
        switch kind {
        case .ollama:
            let msgs: [[String: Any]] = turns.map { t in
                var m: [String: Any] = ["role": t.role, "content": t.content]
                if !t.images.isEmpty { m["images"] = t.images.map { $0.base64EncodedString() } }
                return m
            }
            return ["model": model, "messages": msgs, "stream": true]
        case .openAICompatible, .claudeCode, .codex:
            let msgs: [[String: Any]] = turns.map { t in
                if t.images.isEmpty { return ["role": t.role, "content": t.content] }
                var parts: [[String: Any]] = [["type": "text", "text": t.content]]
                for img in t.images {
                    parts.append(["type": "image_url",
                                  "image_url": ["url": "data:image/png;base64,\(img.base64EncodedString())"]])
                }
                return ["role": t.role, "content": parts]
            }
            return ["model": model, "messages": msgs, "stream": true]
        }
    }

    private static func request(_ p: ProviderConfig, path: String) throws -> URLRequest {
        let base = p.baseURL.hasSuffix("/") ? String(p.baseURL.dropLast()) : p.baseURL
        guard let url = URL(string: base + path) else { throw GatewayError.badURL(p.baseURL) }
        return request(p, url: url)
    }

    private static func request(_ p: ProviderConfig, url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if p.usesAPIKey, let key = ProviderKeys.get(p.id) {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private static func getJSON(_ p: ProviderConfig, path: String) async throws -> [String: Any] {
        try await send(p, try request(p, path: path))
    }

    private static func getJSON(_ p: ProviderConfig, url: URL) async throws -> [String: Any] {
        try await send(p, request(p, url: url))
    }

    private static func postJSON(_ p: ProviderConfig, path: String, body: [String: Any]) async throws -> [String: Any] {
        var req = try request(p, path: path)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(p, req)
    }

    private static func send(_ p: ProviderConfig, _ req: URLRequest) async throws -> [String: Any] {
        var req = req
        req.timeoutInterval = 5
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw GatewayError.http(http.statusCode, errorMessage(from: String(decoding: data.prefix(400), as: UTF8.self)))
            }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        } catch let e as URLError {
            throw GatewayError.unreachable(p, e)
        }
    }

    private static func parse(_ s: String) -> [String: Any]? {
        guard let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }

    private static func errorMessage(from body: String) -> String {
        if let obj = parse(body) {
            if let e = obj["error"] as? String { return e }
            if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return m }
        }
        // Strip HTML error pages down to their text.
        let plain = body.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let words = plain.components(separatedBy: " ")
        // "<title>Error</title> … <pre>Internal Server Error</pre>" → keep the last meaningful phrase.
        if body.contains("<pre>"), let pre = body.range(of: "<pre>"), let end = body.range(of: "</pre>", range: pre.upperBound..<body.endIndex) {
            return String(body[pre.upperBound..<end.lowerBound])
        }
        return String(words.joined(separator: " ").prefix(200))
    }
}

/// Removes <think>…</think> reasoning that some local models emit inline.
enum ReasoningFilter {
    static func visible(_ raw: String) -> (text: String, stillThinking: Bool) {
        var s = raw
        if let close = s.range(of: "</think>"), s.range(of: "<think>").map({ $0.lowerBound > close.lowerBound }) ?? true {
            s = String(s[close.upperBound...])  // template opened the block for the model
        }
        while let open = s.range(of: "<think>") {
            if let close = s.range(of: "</think>", range: open.upperBound..<s.endIndex) {
                s.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                return (String(s[..<open.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines), true)
            }
        }
        return (s.trimmingCharacters(in: .whitespacesAndNewlines), false)
    }
}

/// Starts a local model server (LM Studio or Ollama) when it isn't running, so quitting LM Studio
/// doesn't break the app. Only servers your chosen models use are started, and never in a loop.
actor ModelServerLauncher {
    static let shared = ModelServerLauncher()
    private var inFlight: [String: Task<Bool, Never>] = [:]
    private var lastAttempt: [String: Date] = [:]
    /// Base URLs of providers that selected models use (kept current by AppState).
    private var allowed: Set<String> = []

    func setAllowed(_ urls: Set<String>) { allowed = urls }

    /// `force`: you pressed Start, so skip the 30 s cool-down between automatic attempts.
    func ensure(_ p: ProviderConfig, force: Bool = false) async -> Bool {
        guard p.isLocal, allowed.contains(p.baseURL) else { return false }
        if let t = inFlight[p.baseURL] { return await t.value }
        if !force, let last = lastAttempt[p.baseURL], Date().timeIntervalSince(last) < 30 { return false }
        lastAttempt[p.baseURL] = Date()
        let t = Task { await Self.launch(p) }
        inFlight[p.baseURL] = t
        let ok = await t.value
        inFlight[p.baseURL] = nil
        return ok
    }

    private static func launch(_ p: ProviderConfig) async -> Bool {
        let fm = FileManager.default
        switch p.kind {
        case .codex:
            return CodexRunner.cli != nil
        case .claudeCode:
            return ClaudeCodeRunner.cli != nil
        case .openAICompatible:
            guard p.usesLMStudioManagement else { return false }
            let lms = NSHomeDirectory() + "/.lmstudio/bin/lms"
            guard fm.isExecutableFile(atPath: lms) else { return false }
            await run(lms, ["server", "start"], timeout: 90)
        case .ollama:
            if fm.fileExists(atPath: "/Applications/Ollama.app") {
                await run("/usr/bin/open", ["-g", "-a", "Ollama"], timeout: 10)
            } else if let bin = ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama"].first(where: { fm.isExecutableFile(atPath: $0) }) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: bin)
                proc.arguments = ["serve"]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
            } else { return false }
        }
        // Wait until it answers with its models (a freshly started server briefly lists none).
        var answered = false
        for i in 0..<60 {
            if let list = try? await ModelGateway.listModels(p, autoStart: false) {
                answered = true
                if !list.isEmpty || i > 20 { return true }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return answered
    }

    private static func run(_ path: String, _ args: [String], timeout: TimeInterval) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: path)
            proc.arguments = args
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            proc.terminationHandler = { _ in c.resume() }
            do { try proc.run() } catch { c.resume(); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if proc.isRunning { proc.terminate() } }
        }
    }
}


/// Keeps LM Studio models loaded with sane limits. Its on-demand loading can give a 12B model a 262K context
/// with 4 slots, which filled 24 GB of RAM, pushed the Mac into swap and made prompts ~20× slower.
enum ModelPinner {
    static var lms: String { NSHomeDirectory() + "/.lmstudio/bin/lms" }

    /// Context window and parallel slots to load a model with. LM Studio splits the context between slots, so 32K with
    /// 2 slots gives each request only 16K — too small for the talk prompt (screenshot, rules, checklist), which then
    /// fails with "tokens to keep … greater than the context length". One slot gets the whole window; a second slot is
    /// added only when there's memory to double the context too.
    static func slots(main: Bool, profile: MemoryProfile, singleModel: Bool, physicalGB: Double = MemoryProfile.physicalGB) -> (context: Int, parallel: Int) {
        guard main else { return (16_384, 1) }   // the quick model: short prompts
        if profile.isLean || singleModel { return (32_768, 1) }
        return physicalGB >= 48 ? (65_536, 2) : (32_768, 1)
    }

    /// Loads `model` with the given context/slots unless it's already loaded that way.
    static func pin(_ model: String, context: Int, parallel: Int) async {
        guard FileManager.default.isExecutableFile(atPath: lms) else { return }
        let loaded = await psJSON().first { ($0["modelKey"] as? String) == model || ($0["identifier"] as? String) == model }
        if let l = loaded, (l["contextLength"] as? Int) == context, (l["parallel"] as? Int ?? parallel) == parallel { return }
        if loaded != nil { _ = await run(["unload", model], timeout: 60) }
        _ = await run(["load", model, "-c", "\(context)", "--parallel", "\(parallel)", "--gpu", "max", "--ttl", "7200", "-y"], timeout: 240)
    }

    /// Makes `lane` the resident large model: unloads the previous one (and the light model if the new lane
    /// needs the room), then loads the new one — and brings the light model back when there's room for it.
    static func swap(to lane: ModelLanes.Lane, from previous: String?, light: (model: String, context: Int, parallel: Int)?) async {
        guard FileManager.default.isExecutableFile(atPath: lms) else { return }
        let loaded = Set(await psJSON().compactMap { ($0["modelKey"] as? String) ?? ($0["identifier"] as? String) })
        if let previous, previous != lane.model, loaded.contains(previous) { _ = await run(["unload", previous], timeout: 60) }
        if let light, !lane.keepsLight, loaded.contains(light.model) { _ = await run(["unload", light.model], timeout: 60) }
        await pin(lane.model, context: lane.context, parallel: lane.parallel)
        if let light, lane.keepsLight { await pin(light.model, context: light.context, parallel: light.parallel) }
    }

    static func loadedModels() async -> [String] {
        await psJSON().compactMap { ($0["modelKey"] as? String) ?? ($0["identifier"] as? String) }
    }

    static func unload(_ model: String) async { _ = await run(["unload", model], timeout: 60) }

    /// Installed models and their size on disk (roughly what they take in memory at our context sizes).
    static func installedSizes() async -> [String: Int64] {
        let out = await run(["ls", "--json"], timeout: 20)
        guard let d = out.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [:] }
        var sizes: [String: Int64] = [:]
        for m in arr { if let k = m["modelKey"] as? String, let b = (m["sizeBytes"] as? NSNumber)?.int64Value { sizes[k] = b } }
        return sizes
    }

    static func psJSON() async -> [[String: Any]] {
        let out = await run(["ps", "--json"], timeout: 20)
        guard let d = out.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
        return arr
    }

    @discardableResult
    private static func run(_ args: [String], timeout: TimeInterval) async -> String {
        await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: lms)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { _ in c.resume(returning: String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) }
            do { try p.run() } catch { c.resume(returning: ""); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
    }
}

/// Hard limit on how much memory local models may take together, whatever the profile or an agent's preference says.
/// A model that won't fit next to the loaded ones is only loaded for live requests (after unloading idle models);
/// background work (workers) is served by a model that's already loaded instead.
actor ModelBudget {
    static let shared = ModelBudget()

    /// Share of physical memory all loaded models may use together; the rest stays for macOS and your apps.
    static let share = 0.55
    /// KV cache and runtime overhead on top of the weights.
    static let overhead = 1.15

    private var sizes: [String: Int64] = [:]
    private var sizesAt = Date.distantPast
    private var busy: [String: Int] = [:]
    /// Models seen loaded recently, so back-to-back requests skip asking LM Studio (~0.13 s each).
    private var seenLoaded: [String: Date] = [:]

    var budget: Int64 { Int64(Double(ProcessInfo.processInfo.physicalMemory) * Self.share) }

    /// The model to actually call for `model`. Pair every call with `done(_:)`.
    func admit(_ model: String, interactive: Bool) async -> String {
        guard FileManager.default.isExecutableFile(atPath: ModelPinner.lms) else { return model }
        if sizes.isEmpty || Date().timeIntervalSince(sizesAt) > 600 {
            let s = await ModelPinner.installedSizes()
            if !s.isEmpty { sizes = s; sizesAt = Date() }
        }
        let chosen: String
        if let t = seenLoaded[model], Date().timeIntervalSince(t) < 15 {
            chosen = model
        } else {
            chosen = await choose(model, interactive: interactive)
            seenLoaded = [chosen: Date()]
        }
        busy[chosen, default: 0] += 1
        if chosen != model {
            await MainActor.run { AppState.shared.record("models.budget", "wanted=\(model) using=\(chosen) interactive=\(interactive)") }
        }
        return chosen
    }

    func done(_ model: String) {
        busy[model] = max(0, (busy[model] ?? 1) - 1)
    }

    /// Waits until nothing is running on `model` (an answer in progress finishes first), up to `timeout` seconds.
    func waitIdle(_ model: String, timeout: TimeInterval) async {
        let end = Date().addingTimeInterval(timeout)
        while (busy[model] ?? 0) > 0, Date() < end { try? await Task.sleep(for: .milliseconds(500)) }
        seenLoaded[model] = nil
    }

    private func choose(_ model: String, interactive: Bool) async -> String {
        let ps = await ModelPinner.psJSON()
        var loaded: [(key: String, bytes: Int64)] = ps.compactMap { m in
            guard let k = (m["modelKey"] as? String) ?? (m["identifier"] as? String) else { return nil }
            return (k, (m["sizeBytes"] as? NSNumber)?.int64Value ?? sizes[k] ?? 0)
        }
        if interactive {
            // One model at a time: what you're talking to is always the model you chose (never a stand-in that may not
            // see images or know the job). Anything else loaded and idle is unloaded first to make room.
            for m in loaded where m.key != model && (busy[m.key] ?? 0) == 0 && !m.key.contains("embed") {
                await ModelPinner.unload(m.key)
                await MainActor.run { AppState.shared.record("models.unloaded", "\(m.key) (one model at a time: \(model))") }
            }
            return model
        }
        if loaded.contains(where: { $0.key == model }) { return model }
        guard let raw = sizes[model] else { return model }   // unknown model (not LM Studio's): can't judge
        let need = Int64(Double(raw) * Self.overhead)
        func used() -> Int64 { loaded.reduce(0) { $0 + Int64(Double($1.bytes) * Self.overhead) } }
        let critical = await MainActor.run { MemoryGuard.shared.level == .critical }
        if !critical && used() + need <= budget { return model }
        // The biggest loaded model is the best stand-in.
        let standIn = loaded.max { $0.bytes < $1.bytes }?.key
        if need > budget || critical || !interactive {
            if let standIn { return standIn }
            // Nothing loaded and the model is too big on its own: the largest installed model that fits.
            return sizes.filter { Int64(Double($0.value) * Self.overhead) <= budget && !$0.key.contains("embed") }
                .max { $0.value < $1.value }?.key ?? model
        }
        // Live request: make room by unloading idle models, largest first.
        for m in loaded.sorted(by: { $0.bytes > $1.bytes }) where used() + need > budget && (busy[m.key] ?? 0) == 0 {
            await ModelPinner.unload(m.key)
            loaded.removeAll { $0.key == m.key }
            await MainActor.run { AppState.shared.record("models.unloaded", "\(m.key) (making room for \(model))") }
        }
        return used() + need <= budget ? model : (standIn ?? model)
    }
}
