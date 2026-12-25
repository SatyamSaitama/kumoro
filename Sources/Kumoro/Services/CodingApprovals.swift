import Foundation

/// Decides what to do when the coding agent asks "may I?": let harmless things through, ask about the rest (in the notch), and
/// never offer "always" for anything that pushes, deletes broadly, deploys or escalates.
enum CodingApprovals {
    struct Review: Equatable {
        /// "Run a command?", "Change a file outside this project?"
        var title: String
        /// What it wants, in plain words or the command itself.
        var summary: String
        /// Why this one is serious (shown in orange; "Always" is not offered).
        var warning: String?
        /// Saved under this key when you pick "Always in this project" (nil: can't be saved).
        var ruleKey: String?
        /// Harmless: goes through without asking.
        var autoAllow: Bool

        var risky: Bool { warning != nil }
    }

    // MARK: commands

    /// Commands that only look: they go through without a question.
    static let readOnly: Set<String> = ["ls", "pwd", "cat", "head", "tail", "wc", "echo", "which", "whoami", "date", "uname", "printenv", "grep", "rg",
                                        "tree", "du", "df", "stat", "file", "uniq", "diff", "basename", "dirname", "realpath", "true", "false", "sleep", "test", "["]
    /// Only the ones that can't change anything (not branch, tag, config or remote, which can).
    static let readOnlyGit: Set<String> = ["status", "diff", "log", "show", "rev-parse", "ls-files", "blame", "describe"]

    /// Commands whose meaning is in their second word ("git push", "npm install").
    private static let subcommandTools: Set<String> = ["git", "npm", "npx", "yarn", "pnpm", "bun", "pip", "pip3", "cargo", "go", "docker", "kubectl", "gh", "brew", "make", "swift",
                                                       "python", "python3", "node", "deno", "composer", "bundle", "gem", "rails", "flutter", "dart", "terraform", "vercel", "netlify", "fly"]

    /// Splits "a && b | c; d" into its commands. Anything hard to read (substitution, redirects to files) comes back as one "compound".
    /// `tricky`: substitution, a redirect into a file or a newline: too hard to judge, so never read-only and never saved.
    static func segments(_ command: String) -> (parts: [String], compound: Bool, tricky: Bool) {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let tricky = c.contains("$(") || c.contains("`") || c.contains(">") || c.contains("<(") || c.contains("\n") || c.contains("&")
            && !c.contains("&&")
        let parts = c.replacingOccurrences(of: "&&", with: ";").replacingOccurrences(of: "||", with: ";").replacingOccurrences(of: "|", with: ";")
            .split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (parts, tricky || parts.count > 1, tricky)
    }

    /// The words of one command, without leading VAR=value assignments.
    private static func words(_ part: String) -> [String] {
        var w = part.split(separator: " ").map(String.init)
        while let f = w.first, f.contains("="), !f.hasPrefix("-"), f.firstIndex(of: "=")! != f.startIndex { w.removeFirst() }
        if w.first == "cd" || w.first == "time" || w.first == "nohup" { w.removeFirst() }
        return w
    }

    /// "npm install", "git status", "ls": what "always" remembers.
    static func prefix(_ part: String) -> String {
        let w = words(part)
        guard let first = w.first else { return "" }
        let name = (first as NSString).lastPathComponent
        if subcommandTools.contains(name), w.count > 1, !w[1].hasPrefix("-") { return "\(name) \(w[1])" }
        return name
    }

    static func isReadOnly(_ part: String) -> Bool {
        let w = words(part)
        guard let first = w.first else { return false }
        let name = (first as NSString).lastPathComponent
        // Asking any tool for its version is always fine.
        if w.count == 2, ["--version", "-v", "-V", "version"].contains(w[1]) { return true }
        if readOnly.contains(name) { return true }
        // find only looks, unless it is told to delete or run something.
        if name == "find" { return !w.contains { ["-delete", "-exec", "-execdir", "-ok", "-fprint"].contains($0) } }
        if name == "sort" { return !w.contains("-o") }
        if name == "git", w.count > 1, readOnlyGit.contains(w[1]) { return true }
        return false
    }

    /// Why this command is serious (never offered as "always"), or nil.
    static func warning(forCommand command: String) -> String? {
        let c = command.lowercased()
        func has(_ needles: [String]) -> Bool { needles.contains { c.contains($0) } }
        if has(["sudo ", "doas "]) { return "It asks for administrator rights." }
        if c.range(of: #"\brm\s+(-[a-z]*[rf][a-z]*\s+)+(/|~|\*|\.\s|\.$|\$home)"#, options: .regularExpression) != nil { return "It deletes broadly." }
        if has(["git push", "git push\t"]) { return "It pushes to a remote, where others can see it." }
        if has(["git reset --hard", "git clean -f", "git clean -d", "git checkout -- .", "git restore ."]) { return "It throws away uncommitted work." }
        if has(["npm publish", "yarn publish", "pnpm publish", "cargo publish", "twine upload", "gem push"]) { return "It publishes a package." }
        if has(["vercel --prod", "vercel deploy", "netlify deploy", "fly deploy", "firebase deploy", "wrangler deploy", "wrangler publish", "kubectl apply", "kubectl delete",
                "terraform apply", "terraform destroy", "helm upgrade", "helm install", "serverless deploy", "gcloud app deploy", "aws s3 sync", "aws s3 rm"]) { return "It deploys or changes something live." }
        if c.range(of: #"(curl|wget)[^|]*\|\s*(sudo\s+)?(ba|z)?sh"#, options: .regularExpression) != nil { return "It runs a script straight from the internet." }
        if has(["chmod -r", "chown -r", "dd if=", "mkfs", "diskutil erase", "diskutil partition", "docker system prune", "docker rm", "docker volume rm", "brew uninstall"]) { return "It changes or removes things beyond this project." }
        return nil
    }

    // MARK: reviewing a request

    /// `tool` and `input` are what the agent asked to do; `folder` is the project; `rules` are what you've allowed here before.
    static func review(tool: String, input: [String: Any], folder: URL, rules: [String] = []) -> Review {
        switch tool {
        case "Bash":
            let command = (input["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let (parts, compound, tricky) = segments(command)
            let warn = warning(forCommand: command)
            let title = warn == nil ? "Run a command?" : "Run this command? It's serious."
            if warn == nil, !tricky, !parts.isEmpty, parts.allSatisfy(isReadOnly) { return Review(title: title, summary: command, warning: nil, ruleKey: nil, autoAllow: true) }
            // "Always here" only for a plain, single command that isn't serious.
            let key: String? = (warn == nil && !compound && parts.count == 1) ? "Bash:\(prefix(parts[0]))" : nil
            let saved = key.map { rules.contains($0) } ?? false
            // A compound of commands you've each allowed before is fine too.
            let allSaved = warn == nil && parts.count > 1 && !tricky
                && parts.allSatisfy { isReadOnly($0) || rules.contains("Bash:\(prefix($0))") }
            return Review(title: title, summary: command, warning: warn, ruleKey: key, autoAllow: saved || allSaved)
        case "Write", "Edit", "MultiEdit", "NotebookEdit":
            let path = (input["file_path"] as? String ?? input["notebook_path"] as? String ?? "")
            let inside = path.hasPrefix(folder.path + "/") || path == folder.path
            let tmp = path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/") || path.hasPrefix(NSTemporaryDirectory())
            if inside || tmp { return Review(title: "Change a file?", summary: path, warning: nil, ruleKey: nil, autoAllow: true) }
            return Review(title: "Change a file outside this project?", summary: path.isEmpty ? "a file" : path,
                          warning: "It's outside \(folder.lastPathComponent), so it isn't part of this project.", ruleKey: nil, autoAllow: false)
        case "WebFetch", "WebSearch":
            return Review(title: "Look something up?", summary: (input["url"] as? String) ?? (input["query"] as? String) ?? "the web", warning: nil, ruleKey: nil, autoAllow: true)
        default:
            let detail = (try? JSONSerialization.data(withJSONObject: input)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return Review(title: "Allow \(tool)?", summary: String(detail.prefix(200)), warning: nil, ruleKey: "Tool:\(tool)", autoAllow: rules.contains("Tool:\(tool)"))
        }
    }

    // MARK: answers

    enum Choice: Equatable { case allow, always, deny }

    /// What you said or typed in answer to an approval, or nil when it wasn't one.
    static func choice(from text: String) -> Choice? {
        let t = text.lowercased().replacingOccurrences(of: #"[,.!?;:]+"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        func starts(_ list: [String]) -> Bool { list.contains { t == $0 || t.hasPrefix($0 + " ") } }
        if starts(["always", "always allow", "yes always", "allow always", "always here", "always in this project"]) { return .always }
        if starts(["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "allow", "approve", "go ahead", "do it", "go for it", "sounds good", "please do", "allow once", "once"]) { return .allow }
        if starts(["no", "nope", "nah", "deny", "don't", "do not", "stop", "cancel", "not now", "never mind", "nevermind", "decline", "block"]) { return .deny }
        return nil
    }

    /// The JSON the agent's permission-prompt tool must return.
    static func verdict(_ choice: Choice, input: [String: Any], denyMessage: String = "The user said no.") -> String {
        let obj: [String: Any] = choice == .deny ? ["behavior": "deny", "message": denyMessage] : ["behavior": "allow", "updatedInput": input]
        return (try? JSONSerialization.data(withJSONObject: obj)).map { String(decoding: $0, as: UTF8.self) } ?? "{\"behavior\":\"deny\",\"message\":\"error\"}"
    }
}
