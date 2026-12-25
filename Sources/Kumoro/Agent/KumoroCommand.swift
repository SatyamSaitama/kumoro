import Foundation

/// Fixed local queries. Neither the request nor model output becomes executable code or arguments.
enum KumoroCommand: String, CaseIterable, Sendable {
    case disk = "df -h /", battery = "pmset -g batt", version = "sw_vers", uptime = "uptime", arch = "uname -m"
    case folder = "pwd", files = "ls", branch = "git branch --show-current", status = "git status"
    case history = "git log -5", diff = "git diff --stat", staged = "git diff --cached --stat"

    var needsFolder: Bool {
        switch self {
        case .disk, .battery, .version, .uptime, .arch: false
        default: true
        }
    }

    static func match(_ input: String) -> Self? {
        guard input.count < 100 else { return nil }
        var s = KumoroShortcuts.normalized(input)
        if s.hasSuffix("?") { s.removeLast() }
        for prefix in ["run ", "show me ", "show ", "check "] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
            break
        }
        if let command = Self(rawValue: s) { return command }
        switch s {
        case "disk space", "free disk space", "available disk space", "how much disk space do i have", "how much free space do i have": return .disk
        case "battery", "battery level", "battery status", "battery percentage", "what's my battery level": return .battery
        case "macos version", "my macos version", "what version of macos am i running", "what's my macos version": return .version
        case "system uptime", "how long has my mac been running": return .uptime
        case "cpu architecture": return .arch
        case "project path", "current directory": return .folder
        case "list files", "list project files": return .files
        case "current branch", "git branch", "which branch am i on", "what branch am i on": return .branch
        case "git status -sb", "git status --short", "repo status": return .status
        case "recent commits", "last five commits", "last 5 commits", "git log --oneline -5": return .history
        case "diff summary", "unstaged changes": return .diff
        case "staged changes", "git diff --staged --stat": return .staged
        default: return nil
        }
    }

    private var program: (String, [String]) {
        switch self {
        case .disk: ("/bin/df", ["-h", "/"])
        case .battery: ("/usr/bin/pmset", ["-g", "batt"])
        case .version: ("/usr/bin/sw_vers", [])
        case .uptime: ("/usr/bin/uptime", [])
        case .arch: ("/usr/bin/uname", ["-m"])
        case .folder: ("/bin/pwd", [])
        case .files: ("/bin/ls", ["-1"])
        case .branch: ("/usr/bin/git", ["branch", "--show-current"])
        case .status: ("/usr/bin/git", ["status", "--short", "--branch", "--ignore-submodules=all"])
        case .history: ("/usr/bin/git", ["log", "--oneline", "--no-decorate", "--no-show-signature", "-5"])
        case .diff, .staged: ("/usr/bin/git", ["diff", "--stat", "--no-ext-diff", "--no-textconv", "--ignore-submodules=all"] + (self == .staged ? ["--cached"] : []))
        }
    }

    func run(in project: URL?) async throws -> String {
        guard !needsFolder || project != nil else { throw ToolError.failed("Choose a project folder to run \(rawValue).") }
        let directory = (needsFolder ? project : nil) ?? URL(fileURLWithPath: "/")
        var (path, args) = program
        var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "HOME": "/var/empty"]
        if path == "/usr/bin/git" {
            env["GIT_CONFIG_NOSYSTEM"] = "1"
            env["GIT_CONFIG_GLOBAL"] = "/dev/null"
            env["GIT_TERMINAL_PROMPT"] = "0"
            env["GIT_NO_LAZY_FETCH"] = "1"
            env["GIT_CEILING_DIRECTORIES"] = directory.resolvingSymlinksInPath().deletingLastPathComponent().path
            let flags = ["--no-optional-locks", "--no-pager", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                         "-c", "color.ui=false"]
            if self == .status || self == .diff {
                // A repository can configure external clean filters even for an unstaged diff or status.
                let check = try await ToolBroker.runProgram(path, arguments: flags + ["config", "--includes", "--name-only",
                    "--get-regexp", #"^filter\..*\.(clean|process)$"#], environment: env, in: directory, timeout: 3)
                guard check.hasPrefix("[exit 1]") else {
                    throw ToolError.failed("Couldn’t rule out external Git filters. Run this query in Terminal.")
                }
            }
            args = flags + args
        }
        let result = try await ToolBroker.runProgram(path, arguments: args, environment: env, in: directory, timeout: 5)
        try Task.checkCancellation()
        let lines = result.split(separator: "\n", maxSplits: 1)
        let output = lines.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard lines.first == "[exit 0]" else {
            throw ToolError.failed(output.isEmpty ? "Couldn’t run \(rawValue)." : String(output.prefix(500)))
        }
        if output.isEmpty {
            switch self {
            case .branch: return "No current branch (detached HEAD)."
            case .files: return "No visible files."
            default: return "No changes."
            }
        }
        return output
    }
}

/// Named workflows are always reviewed. The saved command is snapshotted for approval,
/// so editing a function while a prompt is open cannot change what runs.
enum KumoroWorkflow: Equatable {
    case saved(SavedFunction)
    case shortcut(String)
    case unavailable

    static func match(_ text: String, saved: [SavedFunction]) -> Self? {
        let request = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        guard let prefix = ["run saved ", "run shortcut "].first(where: { request.lowercased().hasPrefix($0) }) else { return nil }
        let name = String(request.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("-"), name.count <= 120, !name.contains(where: { $0.isNewline }) else { return .unavailable }
        if prefix == "run shortcut " { return .shortcut(name) }
        let hits = saved.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard hits.count == 1, let function = hits.first else { return .unavailable }
        return .saved(function)
    }

    var prompt: String {
        switch self {
        case .saved(let f): "Run “\(f.name)” in your home folder?"
        case .shortcut(let name): "Run the Mac shortcut “\(name)”?"
        case .unavailable: "Check the workflow name in Shortcuts or Saved functions."
        }
    }

    var preview: String {
        if case .saved(let f) = self { return f.command }
        return "This runs all actions in the shortcut."
    }

    func run() async throws -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .saved(let f):
            let output = try await SystemControls.sh(f.command, in: home, timeout: 300)
            return output.isEmpty ? "Finished “\(f.name)”." : output
        case .shortcut(let name):
            let output = try await ToolBroker.runProgram("/usr/bin/shortcuts", arguments: ["run", name],
                                                         environment: nil, in: home, timeout: 120)
            guard output.hasPrefix("[exit 0]") else { throw ToolError.failed("Couldn’t run “\(name)”. Check the Shortcuts app.") }
            let result = output.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
            return result.isEmpty ? "Finished “\(name)”." : result
        case .unavailable: throw ToolError.failed(prompt)
        }
    }
}
