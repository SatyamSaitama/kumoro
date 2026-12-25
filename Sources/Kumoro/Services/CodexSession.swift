import Foundation

/// Chat shares a process and starts a fresh ephemeral thread per request.
/// A live planner owns a separate session and keeps its thread for one goal.
actor CodexSession {
    static let shared = CodexSession()
    static let preference = "codex.reuseProcess"
    typealias JSON = [String: Any]
    typealias Output = AsyncThrowingStream<String, Error>.Continuation
    private var connection: Connection?
    private var thread: String?
    private(set) var resolvedModel: String?
    private var active: UUID?
    private var idle: Task<Void, Never>?

    func close() {
        idle?.cancel()
        connection?.stop()
        connection = nil
        thread = nil
        resolvedModel = nil
    }

    private func expire(_ id: UUID) {
        if active == id { close() }
    }

    private func closeIdle(_ client: Connection) {
        if active == nil && client === connection { close() }
    }

    static let limitReached = "Your ChatGPT usage limit is reached."

    /// Codex's own text is mostly links to buy more; keep the part that says when it works again.
    static func limitMessage(_ reason: String) -> String {
        guard let when = reason.firstMatch(of: #/try again (?:at|in) [^.]+/#) else { return limitReached }
        return limitReached + " " + when.output.prefix(1).uppercased() + when.output.dropFirst() + "."
    }

    /// false means that no model turn started. Never resubmit a failed turn.
    func run(_ request: CodexRunner.Request, model: String, executable: String,
             output: Output) async throws -> Bool {
        try await run(request, model: model, executable: executable, keepThread: false) { output.yield($0) }
    }

    func run(_ request: CodexRunner.Request, model: String, executable: String,
             keepThread: Bool, effort: String? = nil, onDelta: (String) -> Void) async throws -> Bool {
        try await perform(request, instructions: request.instructions, model: model, executable: executable,
                          keepThread: keepThread, effort: effort, onDelta: onDelta)
    }

    /// Open and validate the thread without a model turn or any user data.
    func prepare(instructions: String, model: String, executable: String) async throws -> Bool {
        try await perform(nil, instructions: instructions, model: model, executable: executable,
                          keepThread: true, effort: nil) { _ in }
    }

    private func perform(_ request: CodexRunner.Request?, instructions: String, model: String, executable: String,
                         keepThread: Bool, effort: String?, onDelta: (String) -> Void) async throws -> Bool {
        guard active == nil else { return false }
        idle?.cancel()
        idle = nil
        let id = UUID()
        active = id
        defer { active = nil }
        let deadline = Task {
            try await Task.sleep(for: .seconds(120))
            expire(id)
        }
        defer { deadline.cancel() }
        var sent = false
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                if connection?.process.isRunning != true || connection?.executable != executable {
                    close()
                    let new = try Connection(executable)
                    connection = new
                    try await new.start(owner: self)
                }
                guard let client = connection else { throw CancellationError() }
                try Task.checkCancellation()
                if thread == nil {
                    let opened = try await client.open(instructions, model: model)
                    try Task.checkCancellation()
                    guard client === connection else { throw CancellationError() }
                    thread = opened.id
                    resolvedModel = opened.model
                }
                guard let thread else { throw CancellationError() }
                if let request {
                    sent = true
                    try await client.turn(request, thread: thread, effort: effort, onDelta: onDelta)
                    try Task.checkCancellation()
                    guard client === connection else { throw CancellationError() }
                }
                if !keepThread {
                    _ = try await client.call("thread/unsubscribe", ["threadId": thread])
                    self.thread = nil
                }
                if client === connection {
                    idle = Task {
                        do { try await Task.sleep(for: .seconds(90)) } catch { return }
                        closeIdle(client)
                    }
                }
                return true
            } onCancel: {
                Task { await self.expire(id) }
            }
        } catch {
            let interrupted = connection == nil
            close()
            try Task.checkCancellation()
            if sent || interrupted { throw error }
            return false
        }
    }

    private final class Connection {
        let executable: String
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-session-" + UUID().uuidString)
        let process = Process()
        let input = Pipe(), output = Pipe()
        var probe: Process?
        var sequence = 0
        var buffer = Data()
        let invalid = GatewayError.runtime("Codex session closed or returned an unexpected response.")

        init(_ path: String) throws {
            executable = path
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }

        func stop() {
            if let probe, probe.isRunning { probe.terminate() }
            if process.isRunning { process.terminate() }
            try? input.fileHandleForWriting.close()
            try? FileManager.default.removeItem(at: folder)
        }

        private func configure(_ child: Process, _ args: [String], _ pipe: Pipe) {
            child.executableURL = URL(fileURLWithPath: executable)
            child.currentDirectoryURL = folder
            child.environment = CodexRunner.environment()
            child.arguments = args
            child.standardOutput = pipe
            child.standardError = FileHandle.nullDevice
        }

        func start(owner: isolated CodexSession) async throws {
            var flags = CodexRunner.disabledFeatures.flatMap { ["-c", "features.\($0)=false"] }
            // A blanket empty table is merged with user configuration. Disable each
            // named integration explicitly, then inspect the effective tool list.
            let check = Process(), pipe = Pipe()
            probe = check
            configure(check, ["mcp", "list", "--json"] + flags, pipe)
            check.standardInput = FileHandle.nullDevice
            // waitUntilExit() on a cooperative thread can miss an exit that already happened and wait forever
            // (seen in 2 of 4 full test runs). Install the handler before launch so the exit is never missed.
            let exited = ProcessExit()
            check.terminationHandler = { _ in exited.finish() }
            try check.run()
            let list = try await Task.detached { try pipe.fileHandleForReading.readToEnd() ?? Data() }.value
            try Task.checkCancellation()
            guard owner.connection === self else { throw CancellationError() }
            await exited.wait()
            guard owner.connection === self else { throw CancellationError() }
            guard check.terminationStatus == 0, let entries = try JSONSerialization.jsonObject(with: list) as? [JSON] else { throw invalid }
            var disabled = Set<String>()
            for entry in entries {
                guard let name = entry["name"] as? String, name.wholeMatch(of: #/[a-zA-Z0-9_-]+/#) != nil else { throw invalid }
                disabled.insert(name)
                flags += ["-c", "mcp_servers.\(name).enabled=false"]
            }
            configure(process, ["app-server", "--listen", "stdio://", "-c", "web_search=\"disabled\"",
                                "-c", "model_provider=\"openai\"", "-c", "project_doc_max_bytes=0"] + flags, output)
            process.standardInput = input
            try process.run()
            _ = try await call("initialize", ["clientInfo": ["name": "kumoro", "version": "0.2.0"]])
            try send(["method": "initialized", "params": [:]])
            let status = try await call("mcpServerStatus/list", [:])
            guard let servers = status["data"] as? [JSON], status["nextCursor"] as? String == nil,
                  servers.allSatisfy({ disabled.contains($0["name"] as? String ?? "") && ($0["tools"] as? JSON)?.isEmpty == true })
            else { throw invalid }
        }

        func open(_ instructions: String, model: String) async throws -> (id: String, model: String?) {
            var args: JSON = ["sandbox": "read-only", "approvalPolicy": "never", "ephemeral": true,
                              "baseInstructions": instructions, "developerInstructions": "", "modelProvider": "openai",
                              "cwd": folder.path, "config": ["web_search": "disabled"]]
            if model != CodexRunner.defaultModel { args["model"] = model }
            let result = try await call("thread/start", args)
            guard let thread = (result["thread"] as? JSON)?["id"] as? String,
                  result["modelProvider"] as? String == "openai", result["approvalPolicy"] as? String == "never",
                  let sandbox = result["sandbox"] as? JSON, sandbox["type"] as? String == "readOnly",
                  sandbox["networkAccess"] as? Bool == false else { throw invalid }
            return (thread, result["model"] as? String)
        }

        func turn(_ request: CodexRunner.Request, thread: String, effort: String?, onDelta: (String) -> Void) async throws {
            var parts: [JSON] = [["type": "text", "text": request.prompt]]
            for image in request.images {
                let mime = image.extensionName == "jpg" ? "jpeg" : "png"
                parts.append(["type": "image", "url": "data:image/\(mime);base64," + image.data.base64EncodedString()])
            }
            var params: JSON = ["threadId": thread, "input": parts]
            if let effort { params["effort"] = effort }
            let turn = try await call("turn/start", params)
            guard let turnID = (turn["turn"] as? JSON)?["id"] as? String else { throw invalid }
            var received = false
            var commentary = Set<String>()
            while true {
                let event = try await read()
                guard let params = event["params"] as? JSON, params["threadId"] as? String == thread else { continue }
                let item = params["item"] as? JSON
                switch event["method"] as? String {
                case "item/started":
                    if item?["phase"] as? String == "commentary", let id = item?["id"] as? String { commentary.insert(id) }
                case "item/agentMessage/delta":
                    if params["turnId"] as? String == turnID, let delta = params["delta"] as? String,
                       !commentary.contains(params["itemId"] as? String ?? ""), !delta.isEmpty {
                        onDelta(delta)
                        received = true
                    }
                case "item/completed":
                    if !received, params["turnId"] as? String == turnID, item?["type"] as? String == "agentMessage",
                       item?["phase"] as? String != "commentary", let text = item?["text"] as? String, !text.isEmpty {
                        onDelta(text)
                        received = true
                    }
                case "turn/completed":
                    guard let finished = params["turn"] as? JSON, finished["id"] as? String == turnID else { continue }
                    if let error = finished["error"] as? JSON, let reason = error["message"] as? String {
                        if error["codexErrorInfo"] as? String == "usageLimitExceeded" {
                            throw GatewayError.runtime(CodexSession.limitMessage(reason))
                        }
                        throw GatewayError.runtime("Codex failed. " + String(reason.prefix(240)))
                    }
                    guard finished["status"] as? String == "completed", received else { throw invalid }
                    return
                default: continue
                }
            }
        }

        func send(_ body: JSON) throws {
            try Task.checkCancellation()
            guard process.isRunning else { throw invalid }
            var data = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
            data.append(10)
            try input.fileHandleForWriting.survivingClosedReader().write(contentsOf: data)
        }

        func call(_ method: String, _ params: JSON) async throws -> JSON {
            sequence += 1
            try send(["id": sequence, "method": method, "params": params])
            while true {
                let message = try await read()
                guard message["id"] as? Int == sequence else { continue }
                guard let result = message["result"] as? JSON else { throw invalid }
                return result
            }
        }

        func read() async throws -> JSON {
            try Task.checkCancellation()
            while buffer.firstIndex(of: 10) == nil {
                let handle = output.fileHandleForReading
                let bytes = await Task.detached { handle.availableData }.value
                guard !bytes.isEmpty, buffer.count < 32_000_000 else { throw invalid }
                buffer.append(bytes)
            }
            guard let end = buffer.firstIndex(of: 10) else { throw invalid }
            let line = buffer[..<end]
            buffer.removeSubrange(...end)
            // Never authorize a server-initiated tool, action or permission request.
            guard let message = try JSONSerialization.jsonObject(with: line) as? JSON,
                  message["id"] == nil || message["method"] == nil else { throw invalid }
            return message
        }
    }
}

/// One-shot process exit signal that is safe whether the exit happens before or after `wait()`.
final class ProcessExit: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var waiter: CheckedContinuation<Void, Never>?

    func finish() {
        lock.lock()
        done = true
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if done { lock.unlock(); c.resume(); return }
            waiter = c
            lock.unlock()
        }
    }
}

extension Process {
    /// Launches and blocks until exit without `waitUntilExit()`, whose run-loop wait can miss an exit.
    func runToExit() throws {
        let done = DispatchSemaphore(value: 0)
        terminationHandler = { _ in done.signal() }
        try run()
        done.wait()
    }
}
