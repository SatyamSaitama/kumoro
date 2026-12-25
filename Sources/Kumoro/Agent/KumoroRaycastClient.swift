import Foundation

protocol KumoroRaycastProviding: Sendable {
    func connectAndDiscover(endpoint: URL, token: String) async throws -> KumoroRaycastDiscovery
    func resolveQuicklinks(query: String, catalog: KumoroRaycastCatalog, endpoint: URL, token: String) async throws -> [KumoroRaycastQuicklink]
    func readSnippets(query: String, catalog: KumoroRaycastCatalog, endpoint: URL, token: String) async throws -> [KumoroRaycastSnippet]
}

enum KumoroRaycastClientError: LocalizedError, Equatable, Sendable {
    case invalidEndpoint
    case redirectRejected
    case unauthorized
    case responseTooLarge
    case malformedResponse(String)
    case capabilityUnavailable(String)
    case httpError(Int)
    case rpcError(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "Refused non-loopback MCP endpoint."
        case .redirectRejected: "Rejected unexpected HTTP redirect from local MCP endpoint."
        case .unauthorized: "Raycast MCP token was rejected or revoked."
        case .responseTooLarge: "Response exceeded the safe size limit."
        case .malformedResponse(let reason): "Unexpected MCP response: \(reason)."
        case .capabilityUnavailable(let cap): "Raycast MCP server does not expose a safe \(cap) tool."
        case .httpError(let code): "Local MCP endpoint returned HTTP \(code)."
        case .rpcError(let msg): "Local MCP error: \(msg)."
        }
    }
}

/// Strictly outbound, cancellable local MCP HTTP/JSON-RPC 2.0 client.
/// Rejects redirects, enforces loopback-only endpoints, bounds response bytes/pages/timeouts,
/// and scrubs Bearer tokens from all surfaced errors.
final class KumoroRaycastClient: KumoroRaycastProviding, @unchecked Sendable {
    static let maxResponseBytes = 65_536
    static let maxPages = 5
    static let requestTimeout: TimeInterval = 4.0

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Self.requestTimeout
        config.timeoutIntervalForResource = Self.requestTimeout
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    static func sanitize(_ text: String, secret: String) -> String {
        guard !secret.isEmpty else { return text }
        return text.replacingOccurrences(of: secret, with: "[redacted]")
    }

    func connectAndDiscover(endpoint: URL, token: String) async throws -> KumoroRaycastDiscovery {
        _ = try KumoroRaycastValidation.validateLoopbackEndpoint(endpoint.absoluteString).get()
        let initRes = try await rpc(endpoint: endpoint, token: token, method: "initialize", params: [
            "protocolVersion": "2024-11-05",
            "capabilities": [:],
            "clientInfo": ["name": "Kumoro", "version": "1.0"]
        ])
        let serverInfo = initRes["serverInfo"] as? [String: Any]
        let serverName = (serverInfo?["name"] as? String) ?? "Raycast MCP"
        let serverVersion = (serverInfo?["version"] as? String) ?? "unknown"

        // Paginated read-only metadata discovery.
        var tools: [KumoroMCPToolDescriptor] = []
        var cursor: String? = nil
        for _ in 0..<Self.maxPages {
            try Task.checkCancellation()
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let res = try await rpc(endpoint: endpoint, token: token, method: "tools/list", params: params)
            if let rawTools = res["tools"] as? [[String: Any]] {
                for item in rawTools {
                    guard let name = item["name"] as? String, !name.isEmpty else { continue }
                    let desc = (item["description"] as? String) ?? ""
                    let schema = item["inputSchema"] as? [String: Any]
                    let props = (schema?["properties"] as? [String: Any])?.keys.sorted() ?? []
                    tools.append(KumoroMCPToolDescriptor(name: name, description: desc, inputKeys: props))
                }
            }
            if let next = res["nextCursor"] as? String, !next.isEmpty { cursor = next } else { break }
        }

        var resources: [KumoroMCPResourceDescriptor] = []
        cursor = nil
        for _ in 0..<Self.maxPages {
            try Task.checkCancellation()
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            guard let res = try? await rpc(endpoint: endpoint, token: token, method: "resources/list", params: params) else {
                break
            }
            if let raw = res["resources"] as? [[String: Any]] {
                for item in raw {
                    guard let uri = item["uri"] as? String, let name = item["name"] as? String else { continue }
                    resources.append(KumoroMCPResourceDescriptor(uri: uri, name: name, description: (item["description"] as? String) ?? ""))
                }
            }
            if let next = res["nextCursor"] as? String, !next.isEmpty { cursor = next } else { break }
        }
        return KumoroRaycastDiscovery(serverName: serverName, serverVersion: serverVersion, tools: tools, resources: resources)
    }

    func resolveQuicklinks(query: String, catalog: KumoroRaycastCatalog, endpoint: URL, token: String) async throws -> [KumoroRaycastQuicklink] {
        guard let entry = catalog.entries[.quicklinks] else {
            throw KumoroRaycastClientError.capabilityUnavailable("Quicklinks")
        }
        let res = try await rpc(endpoint: endpoint, token: token, method: "tools/call", params: [
            "name": entry.toolName,
            "arguments": [entry.queryKey: query]
        ])
        return Self.parseQuicklinks(from: res)
    }

    func readSnippets(query: String, catalog: KumoroRaycastCatalog, endpoint: URL, token: String) async throws -> [KumoroRaycastSnippet] {
        guard let entry = catalog.entries[.snippets] else {
            throw KumoroRaycastClientError.capabilityUnavailable("Snippets")
        }
        let res = try await rpc(endpoint: endpoint, token: token, method: "tools/call", params: [
            "name": entry.toolName,
            "arguments": [entry.queryKey: query]
        ])
        return Self.parseSnippets(from: res)
    }

    // MARK: - Strict JSON-RPC Transport

    private func rpc(endpoint: URL, token: String, method: String, params: [String: Any]) async throws -> [String: Any] {
        guard case .success(let validURL) = KumoroRaycastValidation.validateLoopbackEndpoint(endpoint.absoluteString) else {
            throw KumoroRaycastClientError.invalidEndpoint
        }
        var req = URLRequest(url: validURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = ["jsonrpc": "2.0", "id": UUID().uuidString, "method": method, "params": params]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw KumoroRaycastClientError.malformedResponse("missing HTTP response")
        }
        if (300...399).contains(http.statusCode) { throw KumoroRaycastClientError.redirectRejected }
        if http.statusCode == 401 || http.statusCode == 403 { throw KumoroRaycastClientError.unauthorized }
        guard (200...299).contains(http.statusCode) else { throw KumoroRaycastClientError.httpError(http.statusCode) }
        guard data.count <= Self.maxResponseBytes else { throw KumoroRaycastClientError.responseTooLarge }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KumoroRaycastClientError.malformedResponse("invalid JSON")
        }
        if let err = obj["error"] as? [String: Any] {
            let msg = Self.sanitize((err["message"] as? String) ?? "unknown error", secret: token)
            throw KumoroRaycastClientError.rpcError(msg)
        }
        guard let result = obj["result"] as? [String: Any] else {
            throw KumoroRaycastClientError.malformedResponse("missing result object")
        }
        return result
    }

    // MARK: - Defensive Response Decoders (Treat All Payloads as Untrusted Data)

    static func parseQuicklinks(from result: [String: Any]) -> [KumoroRaycastQuicklink] {
        let items = extractJSONItems(from: result)
        return items.compactMap { item in
            guard let name = (item["name"] as? String ?? item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let link = (item["link"] as? String ?? item["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, !link.isEmpty else { return nil }
            let id = (item["id"] as? String) ?? name.lowercased()
            let aliases = (item["aliases"] as? [String]) ?? []
            return KumoroRaycastQuicklink(id: id, name: name, aliases: aliases, urlString: link, source: .raycastMCP)
        }
    }

    static func parseSnippets(from result: [String: Any]) -> [KumoroRaycastSnippet] {
        let items = extractJSONItems(from: result)
        return items.compactMap { item in
            guard let name = (item["name"] as? String ?? item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let text = (item["text"] as? String ?? item["content"] as? String),
                  !name.isEmpty, !text.isEmpty else { return nil }
            let id = (item["id"] as? String) ?? name.lowercased()
            let aliases = (item["aliases"] as? [String]) ?? []
            return KumoroRaycastSnippet(id: id, name: name, aliases: aliases, text: text, source: .raycastMCP)
        }
    }

    private static func extractJSONItems(from result: [String: Any]) -> [[String: Any]] {
        if let arr = result["items"] as? [[String: Any]] { return arr }
        if let content = result["content"] as? [[String: Any]] {
            var out: [[String: Any]] = []
            for block in content {
                if let jsonStr = block["text"] as? String,
                   let data = jsonStr.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) {
                    if let arr = parsed as? [[String: Any]] { out += arr }
                    else if let dict = parsed as? [String: Any], let inner = dict["items"] as? [[String: Any]] { out += inner }
                    else if let dict = parsed as? [String: Any] { out.append(dict) }
                }
            }
            return out
        }
        return []
    }
}
