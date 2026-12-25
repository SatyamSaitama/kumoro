import Foundation

enum ToolError: LocalizedError {
    case outsideFolder(String), notFound(String), tooLarge(String), badArgument(String), blockedHost(String), failed(String)
    var errorDescription: String? {
        switch self {
        case .outsideFolder(let p): "“\(p)” is outside the allowed folder."
        case .notFound(let p): "No file at “\(p)”."
        case .tooLarge(let p): "“\(p)” is too large to read (limit 200 KB)."
        case .badArgument(let m): m
        case .blockedHost(let h): "Blocked: \(h) is a local or private network address."
        case .failed(let m): m
        }
    }
}

/// Runs a shell command (saved Mac functions). Nothing it starts outlives it.
enum ToolBroker {
    static func runShell(_ command: String, in folder: URL, timeout: TimeInterval = 60) async throws -> String {
        try await runProgram("/bin/zsh", arguments: ["-lc", command], environment: nil, in: folder, timeout: timeout)
    }

    static func runProgram(_ path: String, arguments: [String], environment: [String: String]?,
                           in folder: URL, timeout: TimeInterval) async throws -> String {
        let p = Process()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { cont in
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = arguments
                if let environment { p.environment = environment }
                p.currentDirectoryURL = folder
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                p.standardInput = FileHandle.nullDevice
                let output = OutputBuffer()
                // Keep a single reader. A short process can exit while a readability handler is still draining.
                let drained = DispatchGroup()
                drained.enter()
                p.terminationHandler = { proc in
                    ProcessGroup.stop(proc.processIdentifier, leaderRunning: false)   // nothing it started outlives it (orphaned node/npm servers ate GBs)
                    drained.wait()
                    let text = output.text()
                    let status = proc.terminationReason == .uncaughtSignal ? "killed (time limit)" : "exit \(proc.terminationStatus)"
                    cont.resume(returning: "[\(status)]\n" + String(text.suffix(10_000)))
                }
                do { try p.run() } catch {
                    drained.leave()
                    cont.resume(throwing: ToolError.failed("Couldn’t start the command. \(error.localizedDescription)"))
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { drained.leave() }
                    while let chunk = try? pipe.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
                        output.append(chunk)
                    }
                }
                ProcessGroup.isolate(p)
                if Task.isCancelled && p.isRunning { ProcessGroup.stop(p.processIdentifier, leaderRunning: true) }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { ProcessGroup.stop(p.processIdentifier, leaderRunning: true) } }
            }
        } onCancel: {
            if p.isRunning { ProcessGroup.stop(p.processIdentifier, leaderRunning: true) }
        }
    }
}


/// Thread-safe, size-capped buffer for command output.
final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func append(_ d: Data) { lock.lock(); if data.count < 200_000 { data.append(d) }; lock.unlock() }
    func text() -> String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

/// Agent commands run as `zsh -lc …`; killing only zsh leaves whatever it started (npm → node, dev servers,
/// watchers) running with nobody tracking it. Each command gets its own process group so all of it stops together.
enum ProcessGroup {
    /// Call right after `run()`: zsh is still loading its profile, so it hasn't started anything yet.
    static func isolate(_ p: Process) { _ = setpgid(p.processIdentifier, p.processIdentifier) }

    /// SIGTERM the whole group, then SIGKILL stragglers after 2 s. If the group is gone and the leader is still
    /// running (it never got its own group), signal the leader alone; an exited leader's pid may already be reused.
    static func stop(_ pid: Int32, leaderRunning: Bool) {
        guard pid > 0 else { return }
        if kill(-pid, SIGTERM) != 0, leaderRunning { _ = kill(pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { _ = kill(-pid, SIGKILL) }
    }
}
