import AppKit
import Foundation
import Network

/// A local-only HTTP API so other tools on this Mac (Claude Code, scripts, other agents) can use the companion:
/// point at things, drop labelled markers, glow around a spot, show a caption, or say something out loud.
/// Off by default; listens on 127.0.0.1 only and every call except /health needs the token from Settings.
/// It never clicks, types or starts tasks. (Modelled on OpenClicky's external control bridge.)
///
/// Coordinates are screen points with the origin at the top-left of the main display (what `screencapture`
/// and CGEvent use).
@MainActor
final class ControlBridge {
    static let shared = ControlBridge()
    private var listener: NWListener?
    private(set) var runningPort: UInt16?

    static let tools: [[String: Any]] = [
        ["path": "/point", "body": "{x, y, caption?, holdMs?}", "does": "The companion flies to the point, says the caption, then returns to the pointer."],
        ["path": "/markers", "body": "{markers: [{x, y, caption?, color?}], durationMs?}", "does": "Shows several labelled markers at once."],
        ["path": "/highlight", "body": "{x, y, width, height}", "does": "Glows around a rectangle for about a second and a half."],
        ["path": "/caption", "body": "{text, seconds?}", "does": "Shows a short caption beside the pointer."],
        ["path": "/speak", "body": "{text}", "does": "Says the text out loud."],
        ["path": "/clear", "body": "{}", "does": "Removes markers and stops any pointing."],
    ]

    func apply() {
        let s = AppState.shared.settings
        if s.controlBridgeEnabled, !s.controlBridgeToken.isEmpty {
            if runningPort != UInt16(clamping: s.controlBridgePort) { stop(); start(port: UInt16(clamping: s.controlBridgePort)) }
        } else {
            stop()
        }
    }

    private func start(port: UInt16) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else {
            AppState.shared.record("bridge.failed", "port=\(port)")
            return
        }
        l.newConnectionHandler = { conn in
            // Loopback only, belt and braces.
            if case .hostPort(let host, _) = conn.endpoint, !"\(host)".hasPrefix("127.") && "\(host)" != "::1" {
                conn.cancel(); return
            }
            conn.start(queue: .main)
            Self.receive(conn, buffer: Data())
        }
        l.start(queue: .main)
        listener = l
        runningPort = port
        AppState.shared.record("bridge.started", "port=\(port)")
    }

    func stop() {
        listener?.cancel()
        listener = nil
        runningPort = nil
    }

    nonisolated private static func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, done, error in
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 1_000_000 || error != nil { conn.cancel(); return }
            if let req = HTTPRequest(buf) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let (status, body) = ControlBridge.shared.handle(req)
                        send(conn, status: status, json: body)
                    }
                }
            } else if done {
                conn.cancel()
            } else {
                receive(conn, buffer: buf)
            }
        }
    }

    nonisolated private static func send(_ conn: NWConnection, status: Int, json: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "Error"
        let payload = status == 202 ? Data() : body   // MCP notifications get an empty 202
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(payload)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// Top-left-origin main-display points → global AppKit coordinates.
    static func appKit(_ x: Double, _ y: Double) -> NSPoint {
        NSPoint(x: x, y: (NSScreen.screens.first?.frame.height ?? 0) - y)
    }

    func handle(_ r: HTTPRequest) -> (Int, [String: Any]) {
        let app = AppState.shared
        if r.path == "/health" { return (200, ["ok": true, "app": "Kumoro"]) }
        let token = r.headers["authorization"].map { $0.replacingOccurrences(of: "Bearer ", with: "") }
            ?? r.headers["x-companion-token"] ?? r.query["token"]
        guard let token, !app.settings.controlBridgeToken.isEmpty, token == app.settings.controlBridgeToken else {
            return (401, ["error": "Missing or wrong token (Settings › Integrations › Local control API)."])
        }
        app.record("bridge.call", r.path)
        if r.path == "/mcp" {
            // Plain JSON responses only (no server-sent event stream): a GET to open one is declined, as MCP allows.
            guard r.method == "POST" else { return (405, ["error": "POST JSON-RPC to /mcp"]) }
            return mcp(r.json)
        }
        return perform(r.path, r.json)
    }

    /// MCP over HTTP (JSON-RPC 2.0): Claude Code, Cursor and other MCP clients can list the companion's tools and call
    /// them. Add it as a remote MCP server at http://127.0.0.1:<port>/mcp with the header "Authorization: Bearer <token>".
    func mcp(_ req: [String: Any]) -> (Int, [String: Any]) {
        let id = req["id"] ?? NSNull()
        let method = req["method"] as? String ?? ""
        func ok(_ result: [String: Any]) -> (Int, [String: Any]) { (200, ["jsonrpc": "2.0", "id": id, "result": result]) }
        switch method {
        case "initialize":
            return ok(["protocolVersion": (req["params"] as? [String: Any])?["protocolVersion"] as? String ?? "2025-06-18",
                       "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": "kumoro", "version": "1.0"],
                       "instructions": "Point at things on the user's Mac screen, show labelled markers, glow around an area, show a caption or speak. Coordinates are screen points from the top-left of the main display. These tools never click or type."])
        case "notifications/initialized", "notifications/cancelled":
            return (202, [:])
        case "ping":
            return ok([:])
        case "tools/list":
            return ok(["tools": Self.mcpTools])
        case "tools/call":
            let params = req["params"] as? [String: Any] ?? [:]
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            guard Self.mcpTools.contains(where: { $0["name"] as? String == name }) else {
                return (200, ["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool \(name)"] as [String: Any]])
            }
            let (status, body) = perform("/" + name, args)
            let text = (try? JSONSerialization.data(withJSONObject: body)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return ok(["content": [["type": "text", "text": text]], "isError": status != 200])
        default:
            return (200, ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"] as [String: Any]])
        }
    }

    static let mcpTools: [[String: Any]] = {
        func schema(_ props: [String: [String: Any]], _ required: [String]) -> [String: Any] {
            ["type": "object", "properties": props, "required": required]
        }
        let num: [String: Any] = ["type": "number"], str: [String: Any] = ["type": "string"]
        return [
            ["name": "point", "description": "The companion flies to a point on screen and shows a caption, then returns to the pointer.",
             "inputSchema": schema(["x": num, "y": num, "caption": str, "holdMs": num], ["x", "y"])],
            ["name": "markers", "description": "Show up to 12 labelled markers at once (a tour, or alternatives side by side).",
             "inputSchema": schema(["markers": ["type": "array", "items": schema(["x": num, "y": num, "caption": str, "color": str], ["x", "y"])],
                                    "durationMs": num], ["markers"])],
            ["name": "highlight", "description": "Glow around a rectangle on screen for about a second and a half.",
             "inputSchema": schema(["x": num, "y": num, "width": num, "height": num], ["x", "y", "width", "height"])],
            ["name": "caption", "description": "Show a short caption beside the user's pointer.", "inputSchema": schema(["text": str, "seconds": num], ["text"])],
            ["name": "speak", "description": "Say something out loud to the user.", "inputSchema": schema(["text": str], ["text"])],
            ["name": "clear", "description": "Remove markers and stop any pointing.", "inputSchema": schema([:], [])],
        ]
    }()

    /// One control call (shared by the plain HTTP paths and MCP tools/call).
    func perform(_ path: String, _ b: [String: Any]) -> (Int, [String: Any]) {
        let app = AppState.shared
        func num(_ k: String, in d: [String: Any]? = nil) -> Double? {
            let v = (d ?? b)[k]
            return (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)
        }
        switch path {
        case "/tools", "/mcp/tools":
            return (200, ["tools": Self.tools])
        case "/point", "/cursor":
            guard let x = num("x"), let y = num("y") else { return (400, ["error": "x and y are required"]) }
            Router.shared.cursorWake()
            Router.shared.bridgePoint(Self.appKit(x, y), b["caption"] as? String, (num("holdMs") ?? 3500) / 1000)
            return (200, ["ok": true])
        case "/markers", "/cursors":
            let list = (b["markers"] ?? b["cursors"]) as? [[String: Any]] ?? []
            let markers: [CursorMarker] = list.prefix(12).compactMap { m in
                guard let x = num("x", in: m), let y = num("y", in: m) else { return nil }
                return CursorMarker(point: Self.appKit(x, y), caption: m["caption"] as? String,
                                    colorHex: (m["color"] ?? m["accentHex"]) as? String)
            }
            guard !markers.isEmpty else { return (400, ["error": "markers: [{x, y, caption?}] is required"]) }
            Router.shared.cursorWake()
            Router.shared.bridgeMarkers(markers, (num("durationMs") ?? 4500) / 1000)
            return (200, ["ok": true, "shown": markers.count])
        case "/highlight":
            guard let x = num("x"), let y = num("y"), let w = num("width"), let h = num("height") else {
                return (400, ["error": "x, y, width and height are required"])
            }
            Router.shared.cursorWake()
            let bottomLeft = Self.appKit(x, y + h)
            Router.shared.bridgeHighlight(CGRect(x: bottomLeft.x, y: bottomLeft.y, width: w, height: h))
            return (200, ["ok": true])
        case "/caption":
            guard let text = b["text"] as? String, !text.isEmpty else { return (400, ["error": "text is required"]) }
            Router.shared.cursorWake()
            app.showBubble(String(text.prefix(300)), seconds: num("seconds") ?? 6)
            return (200, ["ok": true])
        case "/speak":
            guard let text = b["text"] as? String, !text.isEmpty else { return (400, ["error": "text is required"]) }
            app.say(String(text.prefix(1000)))
            return (200, ["ok": true])
        case "/clear":
            Router.shared.bridgeClear()
            return (200, ["ok": true])
        default:
            return (404, ["error": "Unknown path. GET /tools lists what's available."])
        }
    }

    static func newToken() -> String {
        (0..<24).map { _ in String("abcdefghijkmnopqrstuvwxyz23456789".randomElement()!) }.joined()
    }
}

/// Just enough HTTP/1.1 for local JSON calls. nil until the whole request (headers + Content-Length body) has arrived.
struct HTTPRequest {
    var method = ""
    var path = ""
    var query: [String: String] = [:]
    var headers: [String: String] = [:]
    var body = Data()

    init?(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        method = String(first[0])
        let target = String(first[1])
        let parts = target.split(separator: "?", maxSplits: 1)
        path = String(parts.first ?? "")
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if let k = kv.first { query[String(k)] = kv.count > 1 ? String(kv[1]).removingPercentEncoding : "" }
            }
        }
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { continue }
            headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard data.count - bodyStart >= length else { return nil }
        body = data.subdata(in: bodyStart..<(bodyStart + length))
    }

    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
}
