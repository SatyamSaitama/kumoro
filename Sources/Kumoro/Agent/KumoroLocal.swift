import Foundation

/// The provider selected for live planning.
enum KumoroEngine: String, Codable, CaseIterable, Identifiable {
    case claude, codex, local, apple, api
    var id: String { rawValue }
}

/// An open-source model served on this Mac by any OpenAI-compatible server (Kumoro's MLX runtime, LM Studio,
/// Ollama, llama.cpp). Loopback only, so screenshots never leave the Mac.
struct KumoroLocalModel: Codable, Hashable, Identifiable {
    var id: String
    var baseURL: String       // "http://127.0.0.1:1235/v1"
    var server: String        // "Qwen runtime", "LM Studio", "Ollama"
    var vision: Bool
}

enum KumoroLocalServers {
    static let known: [(name: String, url: String)] = [
        ("Qwen runtime", "http://127.0.0.1:1235/v1"),
        ("LM Studio", "http://127.0.0.1:1234/v1"),
        ("Ollama", "http://127.0.0.1:11434/v1"),
        ("llama.cpp", "http://127.0.0.1:8080/v1"),
    ]

    static func isLoopback(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    /// Models every running local server offers (servers that aren't running are skipped quickly), plus every
    /// model downloaded in LM Studio even when its server is off (Kumoro starts it and loads the model on use).
    static func discover(extra: [String] = []) async -> [KumoroLocalModel] {
        let servers = known + extra.filter(isLoopback).map { (name: "Custom", url: $0) }
        var all = await withTaskGroup(of: [KumoroLocalModel].self) { g in
            for s in servers { g.addTask { await models(at: s.url, server: s.name) } }
            var all: [KumoroLocalModel] = []
            for await m in g { all += m }
            return all
        }
        for m in await KumoroLMStudio.downloaded() where !all.contains(where: { $0.baseURL == m.baseURL && $0.id == m.id }) {
            all.append(m)
        }
        let order = servers.map(\.url)
        return all.sorted { (order.firstIndex(of: $0.baseURL) ?? 99, $0.id) < (order.firstIndex(of: $1.baseURL) ?? 99, $1.id) }
    }

    static func models(at base: String, server: String) async -> [KumoroLocalModel] {
        guard isLoopback(base), let url = URL(string: base + "/models") else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 1.5)
        req.httpMethod = "GET"
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = o["data"] as? [[String: Any]] else { return [] }
        return list.compactMap { m in
            guard let id = m["id"] as? String, !id.contains("embed") else { return nil }
            let mods = (m["input_modalities"] as? [String]) ?? []
            let lower = id.lowercased()
            let vision = mods.contains("image") || ["vl", "vision", "gemma-3", "gemma-4", "llava", "screen", "ui-tars", "qwen3.5", "pixtral"]
                .contains { lower.contains($0) }
            return KumoroLocalModel(id: id, baseURL: base, server: server, vision: vision)
        }
    }
}

/// LM Studio's own command line: lists downloaded models, starts the server, loads the chosen model.
enum KumoroLMStudio {
    static let base = "http://127.0.0.1:1234/v1"
    static var cli: String? {
        let p = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lmstudio/bin/lms").path
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    static func run(_ args: [String], timeout: TimeInterval = 20) async -> (ok: Bool, out: String) {
        guard let cli else { return (false, "LM Studio isn't installed.") }
        return await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: cli)
                p.arguments = args
                p.standardOutput = out
                p.standardError = out
                do { try p.run() } catch { c.resume(returning: (false, error.localizedDescription)); return }
                let deadline = Date().addingTimeInterval(timeout)
                while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
                if p.isRunning { p.terminate(); c.resume(returning: (false, "LM Studio took too long (\(args.first ?? "")).")); return }
                let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                c.resume(returning: (p.terminationStatus == 0, text))
            }
        }
    }

    /// Downloaded chat models (embedding models left out).
    static func downloaded() async -> [KumoroLocalModel] {
        let r = await run(["ls", "--json"], timeout: 8)
        guard r.ok, let list = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [[String: Any]] else { return [] }
        return list.compactMap { m in
            guard (m["type"] as? String) == "llm", let key = m["modelKey"] as? String else { return nil }
            return KumoroLocalModel(id: key, baseURL: base, server: "LM Studio", vision: (m["vision"] as? Bool) ?? false)
        }
    }

    /// Starts the server if needed and makes `id` the one loaded model (others unloaded, to keep memory free).
    static func ensureLoaded(_ id: String) async throws {
        if await KumoroLocalServers.models(at: base, server: "LM Studio").isEmpty {
            let s = await run(["server", "start"], timeout: 30)
            guard s.ok else { throw KumoroPlannerError.failed("Couldn't start LM Studio's server: \(s.out.suffix(200))") }
        }
        let ps = await run(["ps", "--json"], timeout: 8)
        let loaded = (try? JSONSerialization.jsonObject(with: Data(ps.out.utf8)) as? [[String: Any]])?
            .compactMap { ($0["identifier"] as? String) ?? ($0["modelKey"] as? String) } ?? []
        if loaded == [id] { return }
        if !loaded.isEmpty { _ = await run(["unload", "--all"], timeout: 30) }
        let l = await run(["load", id, "--yes", "--context-length", "16384", "--identifier", id], timeout: 240)
        guard l.ok else { throw KumoroPlannerError.failed("LM Studio couldn't load \(id): \(l.out.suffix(200))") }
    }
}

/// Plans with a local open-source model through `/chat/completions`. Small models have short memories, so each
/// control turn carries just the system prompt, concise results and the current screen.
final class OpenAICompatiblePlanner: KumoroPlanning, @unchecked Sendable {
    let model: KumoroLocalModel
    let timeout: TimeInterval
    private let lock = NSLock()
    private var usage = KumoroTokenUsage()
    var tokenUsage: KumoroTokenUsage { lock.withLock { usage } }
    private var ready = false

    let system: String
    init(model: KumoroLocalModel, timeout: TimeInterval = 90, system: String = KumoroPrompt.system) {
        self.system = system
        self.model = model
        self.timeout = timeout
    }

    var resolvedModel: String? { model.id }
    var acceptsPictures: Bool { model.vision }

    func begin(goal: String) async {}
    func cancel() {}

    func next(_ turn: KumoroTurn, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        guard KumoroLocalServers.isLoopback(model.baseURL), let url = URL(string: model.baseURL + "/chat/completions") else {
            throw KumoroPlannerError.failed("Local models must run on this Mac (127.0.0.1).")
        }
        if model.server == "LM Studio", !lock.withLock({ ready }) {
            try await KumoroLMStudio.ensureLoaded(model.id)
            lock.withLock { ready = true }
        }
        let text = KumoroPrompt.text(turn)
        var content: [[String: Any]] = [["type": "text", "text": text]]
        if model.vision, let pic = turn.picture {
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + pic.base64EncodedString()]])
        }
        if model.vision, let motion = turn.motion {
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + motion.base64EncodedString()]])
        }
        let messages: [[String: Any]] = [["role": "system", "content": system], ["role": "user", "content": content]]
        var body: [String: Any] = ["model": model.id, "messages": messages, "temperature": 0.2, "max_tokens": turn.rawPrompt == nil ? 2000 : 4096, "stream": true]
        if model.server == "LM Studio" { body["stream_options"] = ["include_usage": true] }
        if model.id.lowercased().contains("gpt-oss") {
            body["reasoning_effort"] = "low"   // a reasoning model: keep its thinking short
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await URLSession.shared.bytes(for: req) } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw KumoroPlannerError.failed("\(model.server) isn't answering at \(model.baseURL). Start it, or pick another model. (\(error.localizedDescription))")
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw KumoroPlannerError.failed("\(model.server) couldn't run \(model.id) (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        var counts = KumoroTokenUsage()
        var raw = "", buffered = "", finished = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.hasPrefix("data:") {
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { finished = true; break }
                guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
                if let data = event["usage"] as? [String: Any] { counts = .init(data) }
                guard let choice = (event["choices"] as? [[String: Any]])?.first else { continue }
                if let delta = choice["delta"] as? [String: Any], let text = delta["content"] as? String, !text.isEmpty {
                    raw += text
                    if !raw.contains("<think>") || raw.contains("</think>") { partial(Self.stripThinking(raw)) }
                }
                if let end = choice["finish_reason"] as? String {
                    guard end == "stop" else { throw KumoroPlannerError.failed(end == "length"
                        ? "The local model ran out of room before finishing its answer. Try a shorter request or another model."
                        : "Local response stopped early (\(end)).") }
                    finished = true
                }
            } else if !line.hasPrefix(":") { buffered += line }
        }
        // Some local servers return the complete JSON even when streaming was requested.
        if raw.isEmpty, let choice = Self.choice(buffered),
           let message = choice["message"] as? [String: Any], let text = message["content"] as? String {
            if let object = try? JSONSerialization.jsonObject(with: Data(buffered.utf8)) as? [String: Any],
               let data = object["usage"] as? [String: Any] { counts = .init(data) }
            raw = text
            finished = (choice["finish_reason"] as? String ?? "stop") == "stop"
        }
        guard finished, !raw.isEmpty else { throw KumoroPlannerError.failed("The local model returned an incomplete response.") }
        try Task.checkCancellation()
        let reply = Self.stripThinking(raw)
        partial(reply)
        lock.withLock { usage = counts }
        return reply
    }

    static func choice(_ payload: String) -> [String: Any]? {
        let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
        return (json?["choices"] as? [[String: Any]])?.first
    }

    /// Reasoning models (Qwen3, gpt-oss) may think out loud first; only the answer after it counts.
    static func stripThinking(_ s: String) -> String {
        var t = s
        if let end = t.range(of: "</think>", options: .backwards) { t = String(t[end.upperBound...]) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
