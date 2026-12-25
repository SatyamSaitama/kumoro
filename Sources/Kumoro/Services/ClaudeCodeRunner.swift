import Foundation

/// Claude Code as a model: runs your installed `claude` CLI headless (`claude -p`) with its own tools, MCP servers,
/// settings and session history switched off, so it behaves as a plain model on your Claude login. Replies stream.
/// Requests go to Anthropic, so the app treats it as an external provider.
enum ClaudeCodeRunner {
    /// Where the CLI usually lives; the first one that exists wins.
    static var cli: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Exact model ids, newest first. (The CLI's aliases lag behind — "opus" ran Opus 4.8 — so the picker shows
    /// what really runs.) One the installed CLI is too old for is dropped after its first refusal.
    static let models = ["claude-opus-5-5", "claude-opus-5", "claude-fable-5-1", "claude-sonnet-5", "claude-haiku-4-5"]

    /// The installed CLI's version ("2.1.215"). When it changes, models an older version refused get another chance.
    static func checkVersion() {
        guard let cli else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["--version"]
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        p.waitUntilExit()
        let v = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ").first.map(String.init) ?? ""
        guard !v.isEmpty else { return }
        if let seen = UserDefaults.standard.string(forKey: "claudeCode.version"), seen != v {
            CloudModels.forgetUnsupported(prefix: "claude-")
        }
        UserDefaults.standard.set(v, forKey: "claudeCode.version")
    }

    /// The app's chat messages → (system prompt, one stream-json user message). Earlier turns become a short
    /// transcript in front of the last message; images in the last message go along as image blocks.
    static func request(_ messages: [[String: Any]]) -> (system: String, input: String) {
        func text(_ c: Any?) -> String {
            if let s = c as? String { return s }
            return (c as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        }
        let system = messages.filter { $0["role"] as? String == "system" }.map { text($0["content"]) }.joined(separator: "\n\n")
        let convo = messages.filter { $0["role"] as? String != "system" }
        guard let last = convo.last else { return (system, "") }
        let earlier = convo.dropLast().map { m -> String in
            let who = (m["role"] as? String) == "assistant" ? "Assistant" : (m["role"] as? String) == "tool" ? "Tool result" : "User"
            return "\(who): \(text(m["content"]))"
        }
        var blocks: [[String: Any]] = []
        let lead = earlier.isEmpty ? "" : "Conversation so far:\n" + earlier.joined(separator: "\n") + "\n\nNow:\n"
        blocks.append(["type": "text", "text": lead + text(last["content"])])
        for part in last["content"] as? [[String: Any]] ?? [] where part["type"] as? String == "image_url" {
            guard let url = (part["image_url"] as? [String: Any])?["url"] as? String, url.hasPrefix("data:"),
                  let comma = url.firstIndex(of: ",") else { continue }
            let media = String(url[url.index(url.startIndex, offsetBy: 5)..<comma]).replacingOccurrences(of: ";base64", with: "")
            blocks.append(["type": "image", "source": ["type": "base64", "media_type": media, "data": String(url[url.index(after: comma)...])]])
        }
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": blocks]]
        let data = (try? JSONSerialization.data(withJSONObject: line)) ?? Data()
        return (system, String(decoding: data, as: UTF8.self))
    }

    /// Streams the reply's text. Throws the CLI's own error (not signed in, usage limit, unknown model…).
    static func stream(model: String, messages: [[String: Any]]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            guard let cli else {
                continuation.finish(throwing: GatewayError.unreachable("Claude Code", "the claude command isn't installed"))
                return
            }
            let (system, input) = request(messages)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
                           "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--disable-slash-commands",
                           "--no-session-persistence", "--system-prompt", system.isEmpty ? "You are a helpful assistant." : system,
                           "--model", model]
            // A neutral folder, so no project's CLAUDE.md or settings leak into the prompt.
            p.currentDirectoryURL = FileManager.default.temporaryDirectory
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            p.standardInput = stdin; p.standardOutput = stdout; p.standardError = stderr
            let task = Task.detached {
                do {
                    try p.run()
                    try? stdin.fileHandleForWriting.survivingClosedReader().write(contentsOf: Data((input + "\n").utf8))
                    try? stdin.fileHandleForWriting.close()
                    var streamed = false
                    var failure: String?
                    for try await line in stdout.fileHandleForReading.bytes.lines {
                        if Task.isCancelled { p.terminate(); break }
                        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                        switch o["type"] as? String {
                        case "stream_event":
                            if let d = (o["event"] as? [String: Any])?["delta"] as? [String: Any], d["type"] as? String == "text_delta",
                               let t = d["text"] as? String, !t.isEmpty {
                                streamed = true
                                continuation.yield(t)
                            }
                        case "result":
                            if o["is_error"] as? Bool == true { failure = (o["result"] as? String) ?? (o["subtype"] as? String) ?? "Claude Code failed" }
                            else if !streamed, let r = o["result"] as? String, !r.isEmpty { continuation.yield(r) }
                        default: break
                        }
                    }
                    p.waitUntilExit()
                    if let failure { throw GatewayError.runtime("Claude Code: \(failure)") }
                    if p.terminationStatus != 0, !streamed {
                        let err = String(decoding: (try? stderr.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
                        throw GatewayError.runtime("Claude Code exited with \(p.terminationStatus): \(err.prefix(300))")
                    }
                    continuation.finish()
                } catch {
                    if p.isRunning { p.terminate() }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel(); if p.isRunning { p.terminate() } }
        }
    }
}
