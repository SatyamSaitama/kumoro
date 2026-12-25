import Foundation
import Security

// MARK: - Free Raycast JSON Import / Export (No Raycast Pro Required)

/// Imports Raycast Free exported Snippets / Quicklinks JSON (or Kumoro's own backup format)
/// into the free Local Workflow Library with strict validation and per-item rejection reporting.
enum KumoroRaycastImport {
    struct RejectedItem: Equatable, Sendable {
        let name: String
        let reason: String
    }

    struct ImportReport: Equatable, Sendable {
        var importedQuicklinks: Int = 0
        var importedSnippets: Int = 0
        var skippedDuplicates: Int = 0
        var rejected: [RejectedItem] = []

        var totalImported: Int { importedQuicklinks + importedSnippets }

        var summary: String {
            var parts: [String] = []
            if importedQuicklinks > 0 { parts.append("\(importedQuicklinks) link\(importedQuicklinks == 1 ? "" : "s")") }
            if importedSnippets > 0 { parts.append("\(importedSnippets) snippet\(importedSnippets == 1 ? "" : "s")") }
            let lead = parts.isEmpty ? "Imported 0 items" : "Imported \(parts.joined(separator: " & "))"
            var details: [String] = [lead]
            if skippedDuplicates > 0 { details.append("skipped \(skippedDuplicates) duplicate\(skippedDuplicates == 1 ? "" : "s")") }
            if !rejected.isEmpty { details.append("rejected \(rejected.count)") }
            return details.joined(separator: " · ")
        }
    }

    static let maxImportBytes = 2_000_000

    static func parseAndMerge(
        data: Data,
        into library: inout KumoroLocalWorkflowLibrary,
        approvedHosts: Set<String> = []
    ) throws -> ImportReport {
        guard data.count <= maxImportBytes else {
            throw ToolError.failed("JSON file is too large (limit 2 MB).")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw ToolError.failed("File is not valid JSON.")
        }

        var rawQuicklinks: [[String: Any]] = []
        var rawSnippets: [[String: Any]] = []

        if let arr = root as? [[String: Any]] {
            for obj in arr {
                if obj["link"] is String || obj["url"] is String || obj["urlString"] is String {
                    rawQuicklinks.append(obj)
                } else if obj["text"] is String || obj["content"] is String {
                    rawSnippets.append(obj)
                }
            }
        } else if let dict = root as? [String: Any] {
            if let q = dict["quicklinks"] as? [[String: Any]] { rawQuicklinks.append(contentsOf: q) }
            if let s = dict["snippets"] as? [[String: Any]] { rawSnippets.append(contentsOf: s) }
        } else {
            throw ToolError.failed("Expected a JSON array or an object containing “snippets” / “quicklinks”.")
        }

        var report = ImportReport()
        var existingLinks = Set(library.quicklinks.map { "\($0.name.lowercased())|\($0.urlString.lowercased())" })
        var existingSnippets = Set(library.snippets.map { "\($0.name.lowercased())|\($0.text)" })

        for obj in rawQuicklinks {
            let name = ((obj["name"] as? String) ?? (obj["title"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawURL = ((obj["link"] as? String) ?? (obj["urlString"] as? String) ?? (obj["url"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= KumoroRaycastValidation.maxNameLength else {
                report.rejected.append(.init(name: name.isEmpty ? "(unnamed link)" : name, reason: "Invalid name."))
                continue
            }
            switch KumoroRaycastValidation.validateQuicklinkURL(rawURL, approvedHosts: approvedHosts) {
            case .failure(let err):
                report.rejected.append(.init(name: name, reason: err.localizedDescription))
            case .success(let url):
                let key = "\(name.lowercased())|\(url.absoluteString.lowercased())"
                guard !existingLinks.contains(key) else {
                    report.skippedDuplicates += 1
                    continue
                }
                existingLinks.insert(key)
                let aliases = extractAliases(from: obj)
                library.quicklinks.append(KumoroRaycastQuicklink(
                    id: UUID().uuidString,
                    name: name,
                    aliases: aliases,
                    urlString: url.absoluteString,
                    source: .localLibrary
                ))
                report.importedQuicklinks += 1
            }
        }

        for obj in rawSnippets {
            let name = ((obj["name"] as? String) ?? (obj["title"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawText = (obj["text"] as? String) ?? (obj["content"] as? String) ?? ""
            guard !name.isEmpty, name.count <= KumoroRaycastValidation.maxNameLength else {
                report.rejected.append(.init(name: name.isEmpty ? "(unnamed snippet)" : name, reason: "Invalid name."))
                continue
            }
            switch KumoroRaycastValidation.validateSnippetText(rawText) {
            case .failure(let err):
                report.rejected.append(.init(name: name, reason: err.localizedDescription))
            case .success(let text):
                let key = "\(name.lowercased())|\(text)"
                guard !existingSnippets.contains(key) else {
                    report.skippedDuplicates += 1
                    continue
                }
                existingSnippets.insert(key)
                let aliases = extractAliases(from: obj)
                library.snippets.append(KumoroRaycastSnippet(
                    id: UUID().uuidString,
                    name: name,
                    aliases: aliases,
                    text: text,
                    source: .localLibrary
                ))
                report.importedSnippets += 1
            }
        }
        return report
    }

    static func exportJSON(from library: KumoroLocalWorkflowLibrary) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(library)
    }

    private static func extractAliases(from obj: [String: Any]) -> [String] {
        var out: [String] = []
        if let kw = obj["keyword"] as? String {
            let clean = kw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { out.append(clean) }
        }
        if let list = obj["aliases"] as? [String] {
            for item in list {
                let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty && !out.contains(clean) { out.append(clean) }
            }
        }
        return out
    }
}

// MARK: - Free Generic Local MCP Server Profiles (Zero Raycast Pro Required)

struct KumoroMCPServerProfile: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var endpoint: String
    var enabled: Bool = false

    var keychainAccount: String { "mcp-server-\(id)" }
}

/// Keychain wrapper scoped to a specific account key so each local MCP server keeps an isolated token.
struct KumoroScopedKeychain: KumoroTokenStoring {
    let service: String
    let account: String

    init(service: String = KumoroRaycastKeychain.service, account: String) {
        self.service = service
        self.account = account
    }

    func save(_ token: String) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw ToolError.failed("Could not store token in macOS Keychain (status \(status)).")
        }
    }

    func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Conservative read-only metadata filter for any standard local MCP server (GitHub, Linear, Notion, etc.).
enum KumoroMCPHub {
    private static let blockedVerbs = [
        "delete", "remove", "drop", "destroy", "create", "update", "write", "edit",
        "put", "post", "patch", "run", "exec", "shell", "command", "bash", "send",
        "push", "merge", "close", "comment", "reply", "uninstall", "clipboard",
        "password", "secret", "token", "keychain", "history"
    ]

    /// Keeps only tools whose names look explicitly read/list/search/get/find without any mutating or sensitive verb.
    static func readOnlyTools(from tools: [KumoroMCPToolDescriptor]) -> [KumoroMCPToolDescriptor] {
        let readHints = ["get", "list", "search", "find", "read", "fetch", "resolve", "lookup", "status", "info"]
        return tools.filter { tool in
            let n = tool.name.lowercased()
            if blockedVerbs.contains(where: { n.contains($0) }) { return false }
            return readHints.contains(where: { n.contains($0) })
        }
    }
}
