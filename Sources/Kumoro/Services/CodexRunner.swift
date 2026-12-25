import Foundation

/// Codex's installed CLI as a chat model, using its existing login. Coding jobs still use CodingAgents.
/// Each request has a neutral, private working folder and runs read-only without project/user integrations.
enum CodexRunner {
    static var cli: String? { CodingAgents.path(for: .codex) }
    static let defaultModel = "codex-default"

    /// A fallback for older CLIs or an unavailable catalog. Never hard-code model names.
    static var cachedModels: [ModelInfo] {
        let env = ProcessInfo.processInfo.environment
        let home = env["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let data = try? Data(contentsOf: home.appendingPathComponent("models_cache.json"))
        return catalog(data)
    }

    /// Ask the installed CLI for its account-specific catalog. Other Codex clients may write a different
    /// catalog to the shared cache, so the picker should prefer model/list over reading that file directly.
    static func listModels(executable: String? = nil) async -> [ModelInfo] {
        guard let executable = executable ?? cli else { return cachedModels }
        let process = Process()
        let worker = Task.detached { () -> [ModelInfo]? in
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent("kumoro-codex-models-\(UUID().uuidString)")
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            defer {
                timeout.cancel()
                if process.isRunning { process.terminate() }   // no waitUntilExit(): it can miss an exit and wait forever
                try? fm.removeItem(at: folder)
            }
            do {
                try Task.checkCancellation()
                try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = ["app-server", "-c", "features.plugins=false", "-c", "features.apps=false", "-c", "features.hooks=false"]
                process.currentDirectoryURL = folder
                process.environment = environment()
                let stdin = Pipe(), stdout = Pipe()
                process.standardInput = stdin; process.standardOutput = stdout; process.standardError = FileHandle.nullDevice
                defer { try? stdin.fileHandleForWriting.close() }
                func send(_ object: [String: Any]) throws {
                    var data = try JSONSerialization.data(withJSONObject: object)
                    data.append(10)
                    try stdin.fileHandleForWriting.survivingClosedReader().write(contentsOf: data)
                }
                try process.run()
                if Task.isCancelled { process.terminate(); return nil }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
                try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "kumoro", "version": "1.0"]]])
                var id = 2
                var entries: [[String: Any]] = []
                var cursors = Set<String>()
                for try await line in stdout.fileHandleForReading.bytes.lines {
                    try Task.checkCancellation()
                    guard let response = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          let responseID = response["id"] as? Int else { continue }
                    if response["error"] != nil { return nil }
                    if responseID == 1 {
                        try send(["method": "initialized", "params": [:] as [String: String]])
                        try send(["id": id, "method": "model/list", "params": ["includeHidden": false, "limit": 100]])
                    } else if responseID == id, let result = response["result"] as? [String: Any],
                              let page = result["data"] as? [[String: Any]] {
                        entries += page
                        if let cursor = result["nextCursor"] as? String, cursors.insert(cursor).inserted {
                            id += 1
                            try send(["id": id, "method": "model/list", "params": ["includeHidden": false, "limit": 100, "cursor": cursor]])
                        } else {
                            let models = entries.compactMap { entry -> ModelInfo? in
                                guard let model = entry["model"] as? String ?? entry["id"] as? String,
                                      !model.isEmpty, entry["hidden"] as? Bool != true else { return nil }
                                // Older catalogs omit modalities; the protocol defines text + image in that case.
                                return ModelInfo(id: model, supportsVision: (entry["inputModalities"] as? [String])?.contains("image") ?? true)
                            }
                            return models.isEmpty ? nil : [ModelInfo(id: defaultModel, supportsVision: nil)] + models
                        }
                    }
                }
            } catch { return nil }
            return nil
        }
        return await withTaskCancellationHandler {
            await worker.value ?? cachedModels
        } onCancel: {
            worker.cancel()
            if process.isRunning { process.terminate() }
        }
    }

    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        env["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", home.appendingPathComponent(".local/bin").path,
                       env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        // This is a new Kumoro request, rather than a child of whichever Codex process launched the app.
        for key in ["CODEX_THREAD_ID", "CODEX_SESSION_ID", "CODEX_INTERNAL_ORIGINATOR_OVERRIDE"] { env.removeValue(forKey: key) }
        return env
    }

    static func catalog(_ data: Data?) -> [ModelInfo] {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["models"] as? [[String: Any]] else {
            return [ModelInfo(id: defaultModel, supportsVision: nil)]
        }
        var seen = Set<String>()
        let models = entries.compactMap { entry -> ModelInfo? in
            guard let id = entry["slug"] as? String, !id.isEmpty,
                  entry["visibility"] as? String != "hide", seen.insert(id).inserted else { return nil }
            let modalities = entry["input_modalities"] as? [String]
            return ModelInfo(id: id, supportsVision: modalities.map { $0.contains("image") })
        }
        return [ModelInfo(id: defaultModel, supportsVision: nil)] + models.filter { $0.id != defaultModel }
    }

    struct Request {
        var instructions: String
        var prompt: String
        var images: [(data: Data, extensionName: String)]
    }

    static func request(_ messages: [[String: Any]]) throws -> Request {
        func text(_ content: Any?) -> String {
            if let s = content as? String { return s }
            return (content as? [[String: Any]] ?? []).compactMap {
                $0["type"] as? String == "text" ? $0["text"] as? String : nil
            }.joined(separator: "\n")
        }
        let system = messages.filter { $0["role"] as? String == "system" }
            .map { text($0["content"]) }.joined(separator: "\n\n")
        let conversation = messages.filter { $0["role"] as? String != "system" }
        let transcript = conversation.map { message in
            let who = message["role"] as? String == "assistant" ? "Assistant"
                : message["role"] as? String == "tool" ? "Tool result" : "User"
            return "\(who): \(text(message["content"]))"
        }.joined(separator: "\n\n")
        var images: [(Data, String)] = []
        for part in conversation.last?["content"] as? [[String: Any]] ?? [] where part["type"] as? String == "image_url" {
            guard let url = (part["image_url"] as? [String: Any])?["url"] as? String,
                  let comma = url.firstIndex(of: ",") else {
                throw GatewayError.runtime("Codex headless needs an attached PNG or JPEG image.")
            }
            let header = String(url[..<comma])
            let ext: String
            switch header {
            case "data:image/png;base64": ext = "png"
            case "data:image/jpeg;base64": ext = "jpg"
            default: throw GatewayError.runtime("Codex headless needs an attached PNG or JPEG image.")
            }
            guard let data = Data(base64Encoded: String(url[url.index(after: comma)...])), !data.isEmpty else {
                throw GatewayError.runtime("Codex headless couldn't read the attached image.")
            }
            images.append((data, ext))
        }
        let rule = "You are a chat model inside Kumoro. Answer the latest user message using the supplied conversation and images. Do not run commands, edit files, inspect the computer, or use tools."
        return Request(instructions: rule + "\n\n" + system, prompt: transcript, images: images)
    }

    static let disabledFeatures = ["shell_tool", "unified_exec", "apps", "plugins", "hooks", "multi_agent",
                        "browser_use", "computer_use", "image_generation", "view_image", "skill_search", "memories"]

    static func arguments(model: String, instructions: URL, images: [URL]) -> [String] {
        // JSON string escaping also produces a valid TOML basic string for this file path.
        let quotedPath = String(decoding: try! JSONSerialization.data(withJSONObject: instructions.path,
                                                                    options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
        var args = ["exec", "--json", "--color", "never", "--ephemeral", "--skip-git-repo-check",
                    "--ignore-user-config", "--sandbox", "read-only", "-c", "approval_policy=\"never\"",
                    "-c", "model_provider=\"openai\"", "-c", "web_search=\"disabled\"",
                    "-c", "project_doc_max_bytes=0", "-c", "model_instructions_file=\(quotedPath)"]
        for feature in disabledFeatures {
            args += ["-c", "features.\(feature)=false"]
        }
        if model != defaultModel { args += ["--model", model] }
        // Codex consumes images natively, rather than putting base64 data into the text prompt.
        for image in images { args += ["--image", image.path] }
        // A single '-' reads the prompt from stdin, keeping chat content out of the process arguments.
        args.append("-")
        return args
    }

    enum Event: Equatable {
        case text(String), failure(String), completed
    }

    static func event(_ line: String) -> Event? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        if type == "turn.failed" || type == "error" {
            let message = (object["error"] as? [String: Any])?["message"] as? String
                ?? object["message"] as? String ?? "Codex failed"
            if let inner = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
               let detail = (inner["error"] as? [String: Any])?["message"] as? String ?? inner["message"] as? String {
                return .failure(detail)
            }
            return .failure(message)
        }
        if type == "turn.completed" { return .completed }
        if type == "item.completed", let item = object["item"] as? [String: Any],
           item["type"] as? String == "agent_message", let text = item["text"] as? String, !text.isEmpty {
            return .text(text)
        }
        return nil
    }

    /// executable is injectable for transport tests; production always uses the installed Codex CLI.
    static func stream(model: String, messages: [[String: Any]], jsonMode: Bool = false,
                       executable: String? = nil) -> AsyncThrowingStream<String, Error> {
        let reuse = executable == nil && UserDefaults.standard.bool(forKey: CodexSession.preference)
        return AsyncThrowingStream { continuation in
            guard let executable = executable ?? cli else {
                continuation.finish(throwing: GatewayError.unreachable("Codex headless", "the codex command isn't installed; install Codex and run codex login"))
                return
            }
            let process = Process()
            let exited = ProcessExit()
            let task = Task.detached {
                let fm = FileManager.default
                let folder = fm.temporaryDirectory.appendingPathComponent("kumoro-codex-\(UUID().uuidString)", isDirectory: true)
                do {
                    try Task.checkCancellation()
                    var request = try request(messages)
                    if jsonMode { request.instructions += "\nReturn only valid JSON, without Markdown fences or surrounding explanation." }
                    if reuse, try await CodexSession.shared.run(request, model: model, executable: executable, output: continuation) {
                        continuation.finish()
                        return
                    }
                    try Task.checkCancellation()
                    try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    func write(_ data: Data, _ name: String) throws -> URL {
                        let url = folder.appendingPathComponent(name)
                        try data.write(to: url)
                        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                        return url
                    }
                    let instructions = try write(Data(request.instructions.utf8), "instructions.txt")
                    let input = try write(Data(request.prompt.utf8), "prompt.txt")
                    let images = try request.images.enumerated().map { index, image in
                        try write(image.data, "image-\(index).\(image.extensionName)")
                    }
                    let errors = try write(Data(), "stderr.txt")
                    let stdin = try FileHandle(forReadingFrom: input)
                    let stderr = try FileHandle(forWritingTo: errors)
                    defer { try? stdin.close(); try? stderr.close() }
                    let stdout = Pipe()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments(model: model, instructions: instructions, images: images)
                    process.currentDirectoryURL = folder
                    process.environment = environment()
                    process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
                    try Task.checkCancellation()
                    process.terminationHandler = { _ in exited.finish() }   // installed before launch: an exit is never missed
                    try process.run()
                    if Task.isCancelled { process.terminate() }
                    var completed = false, answered = false
                    var failure: String?
                    for try await line in stdout.fileHandleForReading.bytes.lines {
                        try Task.checkCancellation()
                        switch event(line) {
                        case .text(let text): answered = true; continuation.yield(text)
                        case .failure(let message): failure = message
                        case .completed: completed = true
                        case nil: break
                        }
                    }
                    await exited.wait()
                    try Task.checkCancellation()
                    if let failure { throw GatewayError.runtime("Codex headless: \(failure)") }
                    if process.terminationStatus != 0 {
                        let handle = try FileHandle(forReadingFrom: errors)
                        defer { try? handle.close() }
                        let detail = String(decoding: try handle.read(upToCount: 2_000) ?? Data(), as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        throw GatewayError.runtime("Codex headless exited with \(process.terminationStatus): \(detail.isEmpty ? "run codex login and try again" : detail)")
                    }
                    guard completed && answered else { throw GatewayError.runtime("Codex headless ended without a reply.") }
                    try fm.removeItem(at: folder)
                    continuation.finish()
                } catch {
                    if process.isRunning { process.terminate(); await exited.wait() }
                    try? fm.removeItem(at: folder)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel(); if process.isRunning { process.terminate() } }
        }
    }
}
