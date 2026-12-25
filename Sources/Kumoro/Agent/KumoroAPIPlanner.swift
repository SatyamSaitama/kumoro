import Foundation

// MARK: - What can go wrong, in plain words

/// Everything that can go wrong with the user's own key. The words are Kumoro's own: a server's error text can repeat
/// part of the key, so it is shown only for a rejected request, and only after `scrub`.
enum KumoroAPIProblem: LocalizedError, Equatable {
    case noKey(String), badKey(String), noCredit(String), spendLimit(String), busy(String), notAllowed(String)
    case noModel(String, model: String), noModelChosen, noPictures(model: String), badAddress
    case tooLarge, down(String), offline(String), slow(String), redirected(String), incomplete(String)
    case declined(String?), cutOff, rejected(String, String), cancelled

    var errorDescription: String? {
        let settings = "Settings → Intelligence"
        switch self {
        case .noKey(let who): return "There’s no API key for \(who) yet. Add one in \(settings)."
        case .badKey(let who): return "\(who) didn’t accept the API key. It may be mistyped, turned off or expired. Paste a new one in \(settings)."
        case .noCredit(let who): return "Your \(who) API account is out of credit. Add credit on its billing page, then try again. Kumoro didn’t switch to another model."
        case .spendLimit(let who): return "Your \(who) API account reached its spending limit. Raise the limit on its billing page, or wait until it resets."
        case .busy(let who): return "\(who) is getting requests from this key too quickly. Wait a moment, then try again."
        case .notAllowed(let who): return "\(who) won’t let this key do that. Check what the key is allowed to use in your \(who) account."
        case .noModel(let who, let model): return "\(who) doesn’t offer “\(model)” to this key. Choose another model in \(settings)."
        case .noModelChosen: return "Choose a model for your API key in \(settings)."
        case .noPictures(let model): return "“\(model)” can’t read pictures. Turn off “Include screenshots” in Settings → Privacy, or choose another model."
        case .badAddress: return "The API server’s address isn’t valid. It has to start with https:// and can’t be this Mac."
        case .tooLarge: return "That request was too big for the model."
        case .down(let who): return "\(who) is having trouble right now. Try again in a moment."
        case .offline(let who): return "Couldn’t reach \(who). Check your internet connection."
        case .slow(let who): return "\(who) took too long to answer, so Kumoro stopped this step."
        case .redirected(let who): return "\(who) tried to pass the request to another address, so Kumoro stopped. Your key wasn’t sent there."
        case .incomplete(let who): return "The connection to \(who) ended before the answer was complete, so Kumoro didn’t use it."
        case .declined(let why): return "The model declined this request." + (why.map { " " + $0 } ?? "")
        case .cutOff: return "The answer was cut off for being too long, so Kumoro didn’t use it."
        case .rejected(let who, let text): return "\(who) turned the request down" + (text.isEmpty ? "." : ": \(text)")
        case .cancelled: return "Cancelled."
        }
    }

    /// Sorts an error reply. It goes by status, type and code, as both companies' docs ask. The one sentence it looks
    /// for is Anthropic's published out-of-credit message, which their docs don't give a status or code for.
    static func from(status: Int, body: String, who: String, model: String, key: String, hadPictures: Bool = false) -> KumoroAPIProblem {
        let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        let error = object?["error"] as? [String: Any] ?? [:]
        let type = error["type"] as? String ?? ""
        let code = (error["details"] as? [String: Any])?["error_code"] as? String ?? error["code"] as? String ?? ""
        let text = String(scrub(message(in: body), key: key).prefix(240))
        if status == 402 || type == "billing_error" || type == "insufficient_quota" || code == "insufficient_quota"
            || code == "credit_balance_exhausted" || text.contains("credit balance is too low") { return .noCredit(who) }
        if code == "enforced_spend_limit_reached" || code.hasSuffix("_spend_limit_exceeded") || code.hasSuffix("_usage_limit_exceeded") {
            return .spendLimit(who)
        }
        if (300..<400).contains(status) { return .redirected(who) }
        if status == 401 || type == "authentication_error" { return .badKey(who) }
        if status == 403 || type == "permission_error" { return .notAllowed(who) }
        if status == 404 || type == "not_found_error" || code == "model_not_found" { return .noModel(who, model: model) }
        if status == 413 || type == "request_too_large" { return .tooLarge }
        if status == 429 || type == "rate_limit_error" { return .busy(who) }
        if status >= 500 || ["overloaded_error", "api_error", "timeout_error", "server_error"].contains(type) { return .down(who) }
        if hadPictures, ModelGateway.rejectsImages(text) { return .noPictures(model: model) }
        return .rejected(who, text)
    }

    /// A request that never got an answer. A cancelled one stays a cancellation.
    static func from(_ error: Error, who: String) -> Error {
        if error is KumoroAPIProblem || error is CancellationError { return error }
        switch (error as? URLError)?.code {
        case .cancelled?: return CancellationError()
        case .timedOut?: return KumoroAPIProblem.slow(who)
        case .notConnectedToInternet?, .cannotFindHost?, .cannotConnectToHost?, .dnsLookupFailed?: return KumoroAPIProblem.offline(who)
        default: return KumoroAPIProblem.incomplete(who)
        }
    }

    static func message(in body: String) -> String {
        let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        return (object?["error"] as? [String: Any])?["message"] as? String ?? ""
    }

    /// Takes the key, and anything shaped like one ("sk-ab***yz"), out of text that came from a server.
    static func scrub(_ text: String, key: String) -> String {
        let plain = key.isEmpty ? text : text.replacingOccurrences(of: key, with: "[key]")
        return plain.replacingOccurrences(of: #"\b(?:sk|rk|pk|gsk|xai)[-_][A-Za-z0-9_\-*.…]{4,}|[A-Za-z0-9_\-]{32,}"#, with: "[key]",
                                          options: .regularExpression)
    }
}

// MARK: - Sending

/// A reply that has started: its status and headers, then the body line by line. Dropping `lines` stops the request.
struct KumoroAPIResponse: Sendable {
    var status: Int
    var headers: [String: String] = [:]   // lowercase names
    var lines: AsyncThrowingStream<String, Error>
}

/// Sends one request. Tests pass their own, so nothing in them reaches the network.
typealias KumoroAPITransport = @Sendable (URLRequest) async throws -> KumoroAPIResponse

/// The real connection: https only, no cookies, no cache, nothing saved to disk, and redirects are never followed,
/// so the key can't be carried to another address.
enum KumoroAPILive {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    static let transport: KumoroAPITransport = { request in
        guard request.url?.scheme == "https" else { throw KumoroAPIProblem.badAddress }
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (name, value) in http?.allHeaderFields ?? [:] {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        let lines = AsyncThrowingStream<String, Error> { out in
            let pump = Task {
                do {
                    // Only a real line feed ends a line. `bytes.lines` also splits at characters that are allowed inside
                    // the text (U+2028), and the two broken halves were dropped without a word.
                    var line = Data()
                    for try await byte in bytes {
                        guard byte == 0x0A else { line.append(byte); continue }
                        if line.last == 0x0D { line.removeLast() }
                        out.yield(String(decoding: line, as: UTF8.self))
                        line.removeAll(keepingCapacity: true)
                    }
                    if !line.isEmpty { out.yield(String(decoding: line, as: UTF8.self)) }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in
                pump.cancel()
                bytes.task.cancel()
            }
        }
        return KumoroAPIResponse(status: http?.statusCode ?? 0, headers: headers, lines: lines)
    }
}

/// When a failed request is worth sending again. Only before any of the answer has arrived.
enum KumoroAPIRetry {
    static let most = 2

    /// Seconds to wait, or nil to give up. Follows the server's own headers, and never keeps the user waiting long.
    static func wait(status: Int, headers: [String: String], attempt: Int, problem: KumoroAPIProblem) -> Double? {
        guard attempt < most, status == 429 || status >= 500, headers["x-should-retry"] != "false" else { return nil }
        switch problem {
        case .busy, .down: break
        default: return nil   // out of credit or over a limit: sending it again can't help
        }
        let wait = headers["retry-after"].flatMap(Double.init) ?? 0.5 * pow(2, Double(attempt))
        return (0...5).contains(wait) ? wait : nil
    }
}

// MARK: - Requests

enum KumoroAPIRequest {
    /// Checked against platform.claude.com/docs/en/api/versioning on 22 Dec 2026.
    static let claudeVersion = "2026-10-21"

    static func http(_ endpoint: KumoroAPIEndpoint, provider: KumoroAPIProvider, key: String, body: [String: Any]) throws -> URLRequest {
        guard let url = endpoint.url(provider == .anthropic ? "/messages" : "/chat/completions") else { throw KumoroAPIProblem.badAddress }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if provider == .anthropic { request.setValue(claudeVersion, forHTTPHeaderField: "anthropic-version") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// One turn as a user message: the words first, then the pictures, as Claude Code gets them.
    static func message(_ turn: KumoroTurn, provider: KumoroAPIProvider, pictures: Bool) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": KumoroPrompt.text(turn)]]
        for picture in pictures ? [turn.picture, turn.motion].compactMap({ $0 }) : [] {
            let data = picture.base64EncodedString()
            content.append(provider == .anthropic
                ? ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data]]
                : ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + data]])
        }
        return ["role": "user", "content": content]
    }

    /// `caching` also marks the end of the conversation, so each later turn re-reads the earlier ones at the cached price.
    /// One-off requests skip that: they'd pay to save something nobody reads again.
    static func body(_ choice: KumoroAPIChoice, system: String, messages: [[String: Any]], maxTokens: Int,
                     caching: Bool, stream: Bool = true) -> [String: Any] {
        switch choice.provider {
        case .anthropic:
            // No temperature (this API version refuses it) and no `thinking` (current models decide for themselves).
            // Low effort matches what Kumoro asks of Claude Code.
            var body: [String: Any] = ["model": choice.model, "max_tokens": maxTokens, "stream": stream,
                                       "output_config": ["effort": "low"], "messages": messages]
            if !system.isEmpty { body["system"] = [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]] as [String: Any]] }
            if caching { body["cache_control"] = ["type": "ephemeral"] }
            return body
        case .openAI:
            let start: [[String: Any]] = system.isEmpty ? [] : [["role": "system", "content": system]]
            var body: [String: Any] = ["model": choice.model, "max_tokens": maxTokens, "stream": stream,
                                       "reasoning_effort": "low", "messages": start + messages]
            // Token counts in the stream are asked for only where they're known to be supported.
            if stream, choice.endpoint?.host == "api.openai.com" { body["stream_options"] = ["include_usage": true] }
            CloudModels.adapt(&body, provider: ProviderConfig(name: choice.who, kind: .openAICompatible, baseURL: choice.openAIBase),
                              model: choice.model, jsonMode: false)
            return body
        }
    }

    /// A message for the opt-in debug log: the words as sent, pictures only by name. Headers are never logged.
    static func logged(_ message: [String: Any]) -> [String: Any] {
        guard let content = message["content"] as? [[String: Any]] else { return message }
        return ["role": message["role"] ?? "", "content": content.map { $0["type"] as? String == "text" ? $0 : ["type": "picture"] }]
    }

    /// Sends a request and hands back the reply once the server has accepted it; anything else becomes a plain problem.
    static func open(_ choice: KumoroAPIChoice, key: String, body: [String: Any], hadPictures: Bool = false, retries: Bool = true,
                     transport: KumoroAPITransport) async throws -> KumoroAPIResponse {
        guard let endpoint = choice.endpoint else { throw KumoroAPIProblem.badAddress }
        var body = body, attempt = 0, dropped = 0
        while true {
            try Task.checkCancellation()
            let request = try http(endpoint, provider: choice.provider, key: key, body: body)
            do {
                let response = try await transport(request)
                if response.status == 200 { return response }
                var text = ""
                for try await line in response.lines {
                    text += line + "\n"
                    if text.count > 8000 { break }
                }
                try Task.checkCancellation()
                // Some models refuse a setting that others need: leave out the one the server names, as Kumoro does.
                if choice.provider == .openAI, response.status == 400, dropped < 4,
                   CloudModels.dropRejected(&body, error: KumoroAPIProblem.message(in: text)) {
                    dropped += 1
                    continue
                }
                let problem = KumoroAPIProblem.from(status: response.status, body: text, who: choice.who, model: choice.model,
                                                     key: key, hadPictures: hadPictures)
                guard retries, let wait = KumoroAPIRetry.wait(status: response.status, headers: response.headers, attempt: attempt, problem: problem) else {
                    throw problem
                }
                attempt += 1
                try await Task.sleep(for: .seconds(wait))
            } catch { throw KumoroAPIProblem.from(error, who: choice.who) }
        }
    }
}

// MARK: - Reading the stream

/// A complete answer. `message` goes back unchanged in the next request.
struct KumoroAPIReply {
    var text: String
    var message: [String: Any]
    var model: String?
    var usage: KumoroTokenUsage
}

/// Rebuilds an answer from server-sent events. Nothing incomplete, declined or cut off is ever returned as a reply.
protocol KumoroAPIStream {
    var text: String { get }
    var finished: Bool { get }
    /// Takes one line; true when there is more visible text.
    mutating func take(_ line: String) throws -> Bool
    func reply() throws -> KumoroAPIReply
}

extension KumoroAPIStream {
    static func payload(_ line: String) -> String? {
        line.hasPrefix("data:") ? line.dropFirst(5).trimmingCharacters(in: .whitespaces) : nil
    }
    static func object(_ payload: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
    }
}

/// Anthropic's Messages API events. Thinking blocks are kept exactly as they came: the next request has to send them back.
struct KumoroClaudeStream: KumoroAPIStream {
    let who: String
    let model: String
    let key: String
    private(set) var text = ""
    private(set) var finished = false
    private var blocks: [Int: [String: Any]] = [:]
    private var counts: [String: Any] = [:]
    private var ranModel: String?
    private var stop: String?
    private var why: String?

    init(who: String, model: String, key: String) {
        self.who = who
        self.model = model
        self.key = key
    }

    mutating func take(_ line: String) throws -> Bool {
        guard let payload = Self.payload(line), !payload.isEmpty else { return false }
        guard let event = Self.object(payload) else { throw KumoroAPIProblem.incomplete(who) }   // never lose part of an answer quietly
        switch event["type"] as? String {
        case "message_start":
            let message = event["message"] as? [String: Any] ?? [:]
            ranModel = message["model"] as? String
            counts = message["usage"] as? [String: Any] ?? [:]
        case "content_block_start":
            guard let i = event["index"] as? Int, let block = event["content_block"] as? [String: Any] else { return false }
            blocks[i] = block
            return add(block["type"] as? String == "text" ? block["text"] as? String : nil)
        case "content_block_delta":
            guard let i = event["index"] as? Int, let delta = event["delta"] as? [String: Any], blocks[i] != nil else { return false }
            switch delta["type"] as? String {
            case "text_delta":
                let more = delta["text"] as? String ?? ""
                append(more, to: "text", of: i)
                return add(more)
            case "thinking_delta": append(delta["thinking"] as? String ?? "", to: "thinking", of: i)
            case "signature_delta": append(delta["signature"] as? String ?? "", to: "signature", of: i)
            default: break   // new kinds may appear; they aren't part of the visible answer
            }
        case "message_delta":
            let delta = event["delta"] as? [String: Any] ?? [:]
            stop = delta["stop_reason"] as? String ?? stop
            why = (delta["stop_details"] as? [String: Any])?["explanation"] as? String ?? why
            counts.merge(event["usage"] as? [String: Any] ?? [:]) { _, new in new }
        case "message_stop": finished = true
        case "error": throw KumoroAPIProblem.from(status: 200, body: payload, who: who, model: model, key: key)
        default: break       // "ping", and events added later
        }
        return false
    }

    private mutating func append(_ more: String, to field: String, of index: Int) {
        let before = blocks[index]?[field] as? String ?? ""
        blocks[index]?[field] = before + more
    }

    private mutating func add(_ more: String?) -> Bool {
        guard let more, !more.isEmpty else { return false }
        text += more
        return true
    }

    func reply() throws -> KumoroAPIReply {
        switch stop {
        case "refusal"?: throw KumoroAPIProblem.declined(why)
        case "max_tokens"?, "model_context_window_exceeded"?: throw KumoroAPIProblem.cutOff
        case "end_turn"?, "stop_sequence"?: break
        default: throw KumoroAPIProblem.incomplete(who)
        }
        guard finished, !text.isEmpty else { throw KumoroAPIProblem.incomplete(who) }
        let content = blocks.sorted { $0.key < $1.key }.map(\.value)
            .filter { $0["type"] as? String != "text" || $0["text"] as? String != "" }   // empty text can't be sent back
        return KumoroAPIReply(text: text, message: ["role": "assistant", "content": content], model: ranModel,
                               usage: KumoroTokenUsage(counts))
    }
}

/// OpenAI's chat completions events, which compatible servers copy.
struct KumoroChatStream: KumoroAPIStream {
    let who: String
    let model: String
    let key: String
    private(set) var text = ""
    private(set) var finished = false
    private var ranModel: String?
    private var stop: String?
    private var counts: [String: Any] = [:]

    init(who: String, model: String, key: String) {
        self.who = who
        self.model = model
        self.key = key
    }

    mutating func take(_ line: String) throws -> Bool {
        guard let payload = Self.payload(line) else { return false }
        if payload == "[DONE]" { finished = true; return false }
        guard !payload.isEmpty else { return false }
        guard let event = Self.object(payload) else { throw KumoroAPIProblem.incomplete(who) }
        if event["error"] is [String: Any] { throw KumoroAPIProblem.from(status: 200, body: payload, who: who, model: model, key: key) }
        ranModel = event["model"] as? String ?? ranModel
        counts = event["usage"] as? [String: Any] ?? counts
        guard let choice = (event["choices"] as? [[String: Any]])?.first else { return false }
        stop = choice["finish_reason"] as? String ?? stop
        guard let more = (choice["delta"] as? [String: Any])?["content"] as? String, !more.isEmpty else { return false }
        text += more
        return true
    }

    func reply() throws -> KumoroAPIReply {
        switch stop {
        case "length"?: throw KumoroAPIProblem.cutOff
        case "content_filter"?: throw KumoroAPIProblem.declined(nil)
        case "stop"?: break
        default: throw KumoroAPIProblem.incomplete(who)
        }
        guard !text.isEmpty else { throw KumoroAPIProblem.incomplete(who) }
        return KumoroAPIReply(text: text, message: ["role": "assistant", "content": text], model: ranModel, usage: KumoroTokenUsage(counts))
    }
}

// MARK: - The planner

/// Plans with the user's own API key. Like the Claude Code worker, it remembers the conversation from `begin` until the
/// next goal, so later turns can be short and the earlier ones are read from the provider's cache. The history only
/// ever grows at the end. The key is fetched for each request and never kept here.
final class KumoroAPIPlanner: KumoroPlanning, @unchecked Sendable {
    let model: String
    let system: String
    let timeout: TimeInterval
    private let choice: KumoroAPIChoice
    private let caching: Bool
    private let key: @Sendable (String) -> String?
    private let transport: KumoroAPITransport
    private let lock = NSLock()
    private var history: [[String: Any]] = []
    /// Goes up with every `begin` and `cancel`, so a late answer can't join a newer conversation.
    private var epoch = 0
    private var running: Task<String, Error>?
    private var _resolved: String?
    private var usage = KumoroTokenUsage()

    var resolvedModel: String? { lock.withLock { _resolved } }
    var tokenUsage: KumoroTokenUsage { lock.withLock { usage } }
    var acceptsPictures: Bool { choice.provider == .anthropic || CloudModels.vision(model) != false }

    /// `caching`: the conversation goes on for several turns (controlling the Mac), so it pays to cache it.
    init(choice: KumoroAPIChoice, timeout: TimeInterval = 60, system: String = KumoroPrompt.system, caching: Bool = true,
         key: @escaping @Sendable (String) -> String? = { KumoroAPIKeys.shared.key(for: $0) },
         transport: @escaping KumoroAPITransport = KumoroAPILive.transport) {
        self.choice = choice
        self.model = choice.model
        self.timeout = timeout
        self.system = system
        self.caching = caching
        self.key = key
        self.transport = transport
    }

    func begin(goal: String) async { reset() }
    func cancel() { reset() }

    private func reset() {
        let old: Task<String, Error>? = lock.withLock {
            epoch += 1
            history = []
            let r = running
            running = nil
            return r
        }
        old?.cancel()
    }

    func next(_ turn: KumoroTurn, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        let limit = timeout, who = choice.who
        let work: Task<String, Error> = lock.withLock {
            let started = epoch
            let t = Task {
                try await withThrowingTaskGroup(of: String.self) { group in
                    group.addTask { try await self.exchange(turn, epoch: started, partial: partial) }
                    group.addTask {
                        try await Task.sleep(for: .seconds(limit))
                        throw KumoroAPIProblem.slow(who)
                    }
                    defer { group.cancelAll() }
                    guard let first = try await group.next() else { throw KumoroAPIProblem.cancelled }
                    return first
                }
            }
            running = t
            return t
        }
        defer { lock.withLock { if running == work { running = nil } } }
        do {
            return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        } catch is CancellationError {
            throw KumoroAPIProblem.cancelled
        }
    }

    private func exchange(_ turn: KumoroTurn, epoch started: Int, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        guard let endpoint = choice.endpoint else { throw KumoroAPIProblem.badAddress }
        guard !model.isEmpty else { throw KumoroAPIProblem.noModelChosen }
        guard let secret = key(endpoint.host) else { throw KumoroAPIProblem.noKey(choice.who) }
        let message = KumoroAPIRequest.message(turn, provider: choice.provider, pictures: acceptsPictures)
        let earlier = lock.withLock { history }
        // Thinking counts toward the limit, so there's room for it. Drawings and lessons are long.
        let body = KumoroAPIRequest.body(choice, system: system, messages: earlier + [message],
                                          maxTokens: turn.rawPrompt == nil ? 16_000 : 32_000, caching: caching)
        KumoroWire.add("to_model", ["host": endpoint.host, "model": model, "earlier_messages": earlier.count,
                                     "line": KumoroAPIRequest.logged(message)])
        let response = try await KumoroAPIRequest.open(choice, key: secret, body: body,
                                                        hadPictures: acceptsPictures && turn.picture != nil, transport: transport)
        var stream: any KumoroAPIStream = choice.provider == .anthropic
            ? KumoroClaudeStream(who: choice.who, model: model, key: secret)
            : KumoroChatStream(who: choice.who, model: model, key: secret)
        do {
            for try await line in response.lines {
                try Task.checkCancellation()
                if KumoroWire.shared.enabled, line.hasPrefix("data:") {
                    KumoroWire.add("from_model", ["line": KumoroAPIProblem.scrub(line, key: secret)])
                }
                if try stream.take(line) { partial(stream.text) }
                if stream.finished { break }
            }
        } catch { throw KumoroAPIProblem.from(error, who: choice.who) }
        try Task.checkCancellation()
        let reply = try stream.reply()
        let current = lock.withLock {
            guard epoch == started else { return false }
            history = earlier + [message, reply.message]
            _resolved = reply.model ?? model
            usage = reply.usage
            return true
        }
        guard current else { throw KumoroAPIProblem.cancelled }
        return reply.text
    }
}

// MARK: - Test key

enum KumoroAPIKeyTest {
    /// One very short request, sent only when the user presses Test key. Any accepted reply counts, even one cut off at
    /// the tiny limit: it proves the key, the credit and the model.
    static func run(_ choice: KumoroAPIChoice, key: String?, transport: KumoroAPITransport = KumoroAPILive.transport) async -> KumoroAPIProblem? {
        guard choice.endpoint != nil else { return .badAddress }
        guard !choice.model.isEmpty else { return .noModelChosen }
        guard let key else { return .noKey(choice.who) }
        let body = KumoroAPIRequest.body(choice, system: "", messages: [["role": "user", "content": "Reply with OK."]],
                                          maxTokens: 16, caching: false, stream: false)
        do {
            _ = try await KumoroAPIRequest.open(choice, key: key, body: body, retries: false, transport: transport)
            return nil
        } catch let problem as KumoroAPIProblem { return problem } catch { return .cancelled }
    }
}
