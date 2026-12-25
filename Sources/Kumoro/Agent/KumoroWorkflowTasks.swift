import CryptoKit
import Foundation

/// Safe, zero-shell web and YouTube search URL builder for common lookup requests.
struct KumoroWebSearchCommand: Equatable {
    enum Browser: Equatable { case chrome, safari, defaultBrowser }
    let browser: Browser
    let query: String
    let url: URL

    var bundleIdentifier: String? {
        switch browser {
        case .chrome: "com.google.Chrome"
        case .safari: "com.apple.Safari"
        case .defaultBrowser: nil
        }
    }

    static func parse(_ raw: String) -> Self? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 240, !text.contains(where: \.isNewline) else { return nil }
        if text.hasSuffix(".") || text.hasSuffix("?") { text.removeLast() }

        let patterns: [(String, Browser, Bool)] = [
            (#"(?i)^open (?:google )?chrome and (?:search(?: for)?|look up|google) (.+)$"#, .chrome, false),
            (#"(?i)^open safari and (?:search(?: for)?|look up|google) (.+)$"#, .safari, false),
            (#"(?i)^open (?:a )?browser and (?:search(?: for)?|look up|google) (.+)$"#, .defaultBrowser, false),
            (#"(?i)^search (?:the web|google|online) for (.+)$"#, .defaultBrowser, false),
            (#"(?i)^open youtube and (?:find|search(?: for)?|look up) (.+)$"#, .defaultBrowser, true),
            // Songs: opens the YouTube search for exactly what was asked (the user picks what plays).
            (#"(?i)^play (.+?) on youtube$"#, .defaultBrowser, true),
            (#"(?i)^play (?:the |a )?song (.+)$"#, .defaultBrowser, true),
            (#"(?i)^play (.+?) (?:song|music video)$"#, .defaultBrowser, true)
        ]

        for (pattern, browser, isYouTube) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            var query = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in ["the ", "for "] where query.lowercased().hasPrefix(prefix) && !isYouTube && query.count > 12 {
                if prefix == "for " { query.removeFirst(prefix.count) }
            }
            // "play this song" / "play the song" need the screen or a model, not a literal search.
            if isYouTube, ["this", "that", "it", "the", "a", "some", "my", "music"].contains(query.lowercased()) { continue }
            guard !query.isEmpty, query.count <= 160,
                  !KumoroGate.looksLikeSecret(query),
                  !containsSecretAssignment(query),
                  !query.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                return nil
            }
            var comps = URLComponents()
            comps.scheme = "https"
            if isYouTube {
                comps.host = "www.youtube.com"
                comps.path = "/results"
                comps.queryItems = [URLQueryItem(name: "search_query", value: query)]
            } else {
                comps.host = "www.google.com"
                comps.path = "/search"
                comps.queryItems = [URLQueryItem(name: "q", value: query)]
            }
            guard let url = comps.url, url.scheme == "https" else { return nil }
            return Self(browser: browser, query: query, url: url)
        }
        return nil
    }

    private static func containsSecretAssignment(_ query: String) -> Bool {
        let lower = query.lowercased()
        let markers = ["password=", "password:", "passwd=", "token=", "api_key=", "apikey=", "secret=", "bearer "]
        return markers.contains { lower.contains($0) }
    }
}

/// Strictly read-only folder analyzer: categorizes files, detects exact byte duplicates
/// via size bucketing + SHA256, and proposes a clean folder tree without moving or deleting anything.
enum KumoroFileAudit {
    struct DuplicateGroup: Equatable {
        let sha256Prefix: String
        let byteSize: Int64
        let paths: [String]
    }

    struct Report: Equatable {
        let folder: URL
        let totalFiles: Int
        let skippedSymlinks: Int
        let truncated: Bool
        let categories: [String: Int]
        let duplicates: [DuplicateGroup]
        let proposedFolders: [String]

        var summary: String {
            var lines: [String] = []
            lines.append("Analyzed \(totalFiles) file\(totalFiles == 1 ? "" : "s") in \(folder.lastPathComponent).")
            if !categories.isEmpty {
                let breakdown = categories
                    .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                    .map { "\($0.key): \($0.value)" }
                    .joined(separator: ", ")
                lines.append("Categories — \(breakdown).")
            }
            if duplicates.isEmpty {
                lines.append("Exact duplicates: none found.")
            } else {
                let extraCount = duplicates.reduce(0) { $0 + max(0, $1.paths.count - 1) }
                lines.append("Exact duplicates: \(duplicates.count) group\(duplicates.count == 1 ? "" : "s") (\(extraCount) extra cop\(extraCount == 1 ? "y" : "ies")).")
                for group in duplicates.prefix(5) {
                    lines.append("  • \(group.paths.joined(separator: " = "))")
                }
            }
            if !proposedFolders.isEmpty {
                lines.append("Proposed structure: \(proposedFolders.joined(separator: ", ")).")
            }
            if skippedSymlinks > 0 {
                lines.append("Skipped \(skippedSymlinks) symlink\(skippedSymlinks == 1 ? "" : "s").")
            }
            if truncated {
                lines.append("Stopped at the safety scan cap.")
            }
            lines.append("No files were moved or deleted.")
            return lines.joined(separator: "\n")
        }
    }

    static func isFolderAuditRequest(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return (lower.contains("analyze") || lower.contains("audit"))
            && (lower.contains("folder") || lower.contains("downloads") || lower.contains("desktop") || lower.contains("documents"))
    }

    static func parseFolderRequest(_ raw: String) -> URL? {
        let lower = raw.lowercased()
        guard isFolderAuditRequest(raw) else { return nil }
        let fm = FileManager.default
        if lower.contains("downloads") { return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first }
        if lower.contains("desktop") { return fm.urls(for: .desktopDirectory, in: .userDomainMask).first }
        if lower.contains("documents") { return fm.urls(for: .documentDirectory, in: .userDomainMask).first }
        return nil
    }

    static func category(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "tiff", "bmp", "svg": "Images"
        case "pdf", "doc", "docx", "pages", "rtf", "txt", "md", "odt": "Documents"
        case "xls", "xlsx", "csv", "tsv", "numbers", "ods": "Spreadsheets"
        case "ppt", "pptx", "key", "odp": "Presentations"
        case "mp4", "mov", "mkv", "avi", "webm", "m4v": "Videos"
        case "mp3", "wav", "m4a", "flac", "aac", "ogg": "Audio"
        case "zip", "tar", "gz", "tgz", "7z", "rar", "dmg": "Archives"
        case "swift", "py", "js", "ts", "tsx", "jsx", "json", "yaml", "yml", "html", "css", "sh", "go", "rs", "c", "cpp", "java": "Code"
        default: "Other"
        }
    }

    static func analyze(folder: URL, maxFiles: Int = 5_000) throws -> Report {
        let fm = FileManager.default
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw ToolError.failed("Folder not found: \(folder.path)")
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            throw ToolError.failed("Could not inspect folder contents.")
        }

        var categories: [String: Int] = [:]
        var bySize: [Int64: [(URL, String)]] = [:]
        var total = 0
        var skippedSymlinks = 0
        var truncated = false
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"

        for case let item as URL in enumerator {
            guard let vals = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if vals.isSymbolicLink == true {
                skippedSymlinks += 1
                enumerator.skipDescendants()
                continue
            }
            guard vals.isRegularFile == true else { continue }
            let resolved = item.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(rootPrefix) else {
                skippedSymlinks += 1
                continue
            }
            if total >= maxFiles {
                truncated = true
                break
            }
            total += 1
            let cat = category(for: resolved)
            categories[cat, default: 0] += 1
            let size = Int64(vals.fileSize ?? 0)
            let rel = String(resolved.path.dropFirst(rootPrefix.count))
            bySize[size, default: []].append((resolved, rel))
        }

        var duplicates: [DuplicateGroup] = []
        for (size, items) in bySize where size > 0 && items.count > 1 {
            var byHash: [String: [String]] = [:]
            for (url, rel) in items {
                guard let digest = sha256(of: url) else { continue }
                byHash[digest, default: []].append(rel)
            }
            for (hash, paths) in byHash where paths.count > 1 {
                duplicates.append(DuplicateGroup(sha256Prefix: String(hash.prefix(12)), byteSize: size, paths: paths.sorted()))
            }
        }
        duplicates.sort { $0.paths.first ?? "" < $1.paths.first ?? "" }

        var proposed = categories.keys.sorted {
            let ac = categories[$0] ?? 0, bc = categories[$1] ?? 0
            return ac == bc ? $0 < $1 : ac > bc
        }
        if !duplicates.isEmpty { proposed.append("Duplicates (Review)") }

        return Report(
            folder: root,
            totalFiles: total,
            skippedSymlinks: skippedSymlinks,
            truncated: truncated,
            categories: categories,
            duplicates: duplicates,
            proposedFolders: proposed
        )
    }

    private static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Detects grossly underspecified requests so Kumoro asks a focused question instead of guessing.
enum KumoroClarification {
    static func question(for raw: String) -> String? {
        var s = KumoroShortcuts.normalized(raw)
        if s.hasSuffix(".") || s.hasSuffix("?") || s.hasSuffix("!") { s.removeLast() }
        guard !s.isEmpty else { return nil }
        let exact: [String: String] = [
            "send an email": "Who should I email, what subject should I use, and what should the message say?",
            "send email": "Who should I email, what subject should I use, and what should the message say?",
            "write an email": "Who is this email for, and what should it say?",
            "send a message": "Which app and recipient should I message, and what should it say?",
            "create a folder": "What should I name the folder, and where should I create it?",
            "make a folder": "What should I name the folder, and where should I create it?",
            "new folder": "What should I name the folder, and where should I create it?",
            "book a flight": "What departure city, destination, dates, and budget should I look for?",
            "schedule a meeting": "Who should be invited, what date and time, and what is the topic?",
            "delete the files": "Which specific files or folder should I remove? (I’ll ask before deleting anything.)",
            "delete files": "Which specific files or folder should I remove? (I’ll ask before deleting anything.)",
            "buy a laptop": "What budget, screen size, and main use should I compare options for?",
            "create a spreadsheet": "What should the spreadsheet track, and which columns or file name would you like?",
            "make a presentation": "What topic, audience, and slide count would you like for the presentation?"
        ]
        return exact[s]
    }
}

/// Formats an honest progress summary when paused or asked mid-task so resume avoids repeating finished steps.
enum KumoroProgressSummary {
    static func isRequest(_ raw: String) -> Bool {
        let s = KumoroShortcuts.normalized(raw).trimmingCharacters(in: CharacterSet(charactersIn: "?.!"))
        return [
            "summarize progress", "summarize your progress", "progress summary",
            "what have you done so far", "what did you finish", "where did you stop", "status update"
        ].contains(s)
    }

    static func format(goal: String?, phase: KumoroPhase, log: [KumoroLogLine], pendingApproval: KumoroApproval?) -> String {
        var lines: [String] = []
        let status = phase == .off ? "Idle" : phase.pill
        lines.append("Status: \(status)" + (goal.map { " · Goal: \($0)" } ?? ""))
        let completed = log.filter { $0.kind == .result || $0.kind == .step }.suffix(6)
        if completed.isEmpty {
            lines.append("Completed steps: none recorded yet.")
        } else {
            lines.append("Completed so far:")
            for line in completed {
                lines.append("  • \(line.text)")
            }
        }
        if let warning = log.last(where: { $0.kind == .warning }) {
            lines.append("Last note: \(warning.text)")
        }
        if let approval = pendingApproval {
            lines.append("Waiting for approval: \(approval.reason)")
        }
        if phase == .paused {
            lines.append("Say or click Resume to continue from here without repeating finished steps.")
        }
        return lines.joined(separator: "\n")
    }
}

/// Strictly read-only browser tab reader for multi-tab synthesis tasks.
/// Reads titles and URLs only, never page contents.
enum KumoroBrowserTabs {
    struct TabInfo: Equatable {
        let title: String
        let url: String
        let snippet: String?
    }

    static func isRequest(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        let asksSummary = lower.contains("summarize") || lower.contains("consolidate") || lower.contains("combine") || lower.contains("list")
        let mentionsTabs = lower.contains("tabs") || lower.contains("open tab") || lower.contains("browser tab")
        return asksSummary && mentionsTabs
    }

    static func extractPlainText(fromHTML html: String, maxChars: Int = 260) -> String {
        var s = html.replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?s)<[^>]+>"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        let collapsed = s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return collapsed.count > maxChars ? String(collapsed.prefix(maxChars)) + "…" : collapsed
    }

    @MainActor static func readChromeTabs(maxTabs: Int = 25) -> [TabInfo] {
        guard let raw = try? SystemControls.script("""
            with timeout of 3 seconds
                tell application id "com.google.Chrome"
                    if (count of windows) = 0 then return ""
                    set out to ""
                    repeat with t in tabs of front window
                        set out to out & (title of t) & "\\t" & (URL of t) & linefeed
                    end repeat
                    return out
                end tell
            end timeout
            """) else { return [] }
        let blockedHosts = ["mail.google.com", "passwords", "accounts.google.com", "bank", "citrix"]
        var tabs: [TabInfo] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let title = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let urlStr = String(parts[1]).trimmingCharacters(in: .whitespaces)
            let lowerURL = urlStr.lowercased()
            guard !lowerURL.hasPrefix("chrome://"), !lowerURL.hasPrefix("chrome-extension://"),
                  !blockedHosts.contains(where: { lowerURL.contains($0) }) else { continue }
            tabs.append(TabInfo(title: title, url: urlStr, snippet: nil))
            if tabs.count >= maxTabs { break }
        }
        return tabs
    }

    static func formatSummary(_ tabs: [TabInfo]) -> String {
        guard !tabs.isEmpty else { return "No readable tabs were found in the front browser window." }
        var lines: [String] = ["Consolidated summary of \(tabs.count) browser tab\(tabs.count == 1 ? "" : "s"):"]
        for (i, tab) in tabs.enumerated() {
            if let snippet = tab.snippet, !snippet.isEmpty {
                lines.append("\(i + 1). \(tab.title) — \(snippet)")
            } else {
                lines.append("\(i + 1). \(tab.title) (\(tab.url))")
            }
        }
        return lines.joined(separator: "\n")
    }
}
