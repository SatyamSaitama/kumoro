import AppKit
import Foundation
import Network

/// What a coding agent can ask of Kumoro while it works, as an MCP server on this Mac only: look at your screen
/// (the area you circled, or the whole display), point at things, say a short note, and (next to it) ask you a question or
/// an approval. Each job gets its own address; every call needs a secret made fresh at launch. Unlike the
/// Settings › Integrations control API this one is internal: it is only ever handed to the agent Kumoro starts.
@MainActor
final class CodingBridge {
    static let shared = CodingBridge()
    private var listener: NWListener?
    private(set) var port: UInt16?
    /// Made new every launch; only the agents Kumoro starts are given it.
    let token = ControlBridge.newToken()

    /// What this job can look at, and the last picture it was shown (so pixel coordinates map back to the screen).
    struct Job {
        var id: UUID
        var folder: URL
        var circleRect: CGRect?
        var circleScreen: CGRect?
        var lastLook: Look?
        /// "Run commands freely": everything but the serious ones goes through without a question.
        var freeCommands = false
    }
    struct Look {
        /// Where the picture came from, in global screen points (AppKit, bottom-left origin), and its size in pixels.
        var rect: CGRect
        var pixels: CGSize
    }
    private var jobs: [UUID: Job] = [:]

    // MARK: lifecycle

    /// Starts listening (once) on a free port; true when it is up.
    func ensureStarted() async -> Bool {
        if port != nil { return true }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let l = try? NWListener(using: params) else { return false }
        l.newConnectionHandler = { conn in
            if case .hostPort(let host, _) = conn.endpoint, !"\(host)".hasPrefix("127.") && "\(host)" != "::1" { conn.cancel(); return }
            conn.start(queue: .main)
            Self.receive(conn, buffer: Data())
        }
        let up: Bool = await withCheckedContinuation { cont in
            var resumed = false
            l.stateUpdateHandler = { state in
                switch state {
                case .ready: if !resumed { resumed = true; cont.resume(returning: true) }
                case .failed, .cancelled: if !resumed { resumed = true; cont.resume(returning: false) }
                default: break
                }
            }
            l.start(queue: .main)
        }
        guard up, let p = l.port?.rawValue else { l.cancel(); return false }
        listener = l
        port = p
        AppState.shared.record("codingbridge.started", "")
        return true
    }

    /// The `--mcp-config` JSON that lets an agent reach this job's tools.
    func mcpConfig(for job: Job) -> String? {
        guard let port else { return nil }
        jobs[job.id] = job
        let cfg: [String: Any] = ["mcpServers": ["kumoro": ["type": "http", "url": "http://127.0.0.1:\(port)/mcp/\(job.id.uuidString)",
                                                              "headers": ["Authorization": "Bearer \(token)"]]]]
        return (try? JSONSerialization.data(withJSONObject: cfg)).map { String(decoding: $0, as: UTF8.self) }
    }

    func finish(_ id: UUID) { jobs[id] = nil }

    /// The tools Claude may use without asking (they only show things or note progress).
    static let allowedTools = ["mcp__kumoro__look", "mcp__kumoro__point", "mcp__kumoro__highlight", "mcp__kumoro__say", "mcp__kumoro__ask"]

    // MARK: HTTP

    nonisolated private static func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, done, error in
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 2_000_000 || error != nil { conn.cancel(); return }
            if let req = HTTPRequest(buf) {
                Task { @MainActor in
                    let (status, body) = await CodingBridge.shared.handle(req)
                    send(conn, status: status, json: body)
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
        let payload = status == 202 ? Data() : body
        let reason = [200: "OK", 202: "Accepted", 401: "Unauthorized", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "Error"
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(payload)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func handle(_ r: HTTPRequest) async -> (Int, [String: Any]) {
        let given = r.headers["authorization"].map { $0.replacingOccurrences(of: "Bearer ", with: "") }
        guard given == token else { return (401, ["error": "unauthorized"]) }
        let parts = r.path.split(separator: "/").map(String.init)           // ["mcp", "<job id>"]
        guard parts.count == 2, parts[0] == "mcp", let id = UUID(uuidString: parts[1]), jobs[id] != nil else { return (404, ["error": "no such job"]) }
        guard r.method == "POST" else { return (405, ["error": "POST JSON-RPC"]) }
        return await rpc(r.json, job: id)
    }

    private func rpc(_ req: [String: Any], job id: UUID) async -> (Int, [String: Any]) {
        let rid = req["id"] ?? NSNull()
        func ok(_ result: [String: Any]) -> (Int, [String: Any]) { (200, ["jsonrpc": "2.0", "id": rid, "result": result]) }
        func fail(_ code: Int, _ msg: String) -> (Int, [String: Any]) { (200, ["jsonrpc": "2.0", "id": rid, "error": ["code": code, "message": msg] as [String: Any]]) }
        let method = req["method"] as? String ?? ""
        switch method {
        case "initialize":
            return ok(["protocolVersion": (req["params"] as? [String: Any])?["protocolVersion"] as? String ?? "2025-06-18",
                       "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": "kumoro", "version": "1.0"],
                       "instructions": Self.instructions])
        case "ping": return ok([:])
        case let m where m.hasPrefix("notifications/"): return (202, [:])
        case "tools/list": return ok(["tools": Self.tools])
        case "tools/call":
            let params = req["params"] as? [String: Any] ?? [:]
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            guard Self.tools.contains(where: { $0["name"] as? String == name }) else { return fail(-32602, "Unknown tool \(name)") }
            return ok(await call(name, args, job: id))
        default: return fail(-32601, "Method not found: \(method)")
        }
    }

    // MARK: tools

    static let instructions = """
    You are working for the user through Kumoro, their assistant on this Mac. You can see what they see: call `look` to get a \
    picture of the part of the screen they circled (or the whole display), for example after a visual change, once the page \
    has reloaded, to check it really looks right. Pixel coordinates in `point` and `highlight` refer to the most recent picture \
    `look` returned. Use `say` for one short progress note, sparingly. Use `ask` only when you truly need the user to decide \
    something you can't settle yourself: it shows them a short question and waits for the answer. Never mention Kumoro's tools to the user by name.
    """

    static let tools: [[String: Any]] = {
        func schema(_ props: [String: [String: Any]], _ required: [String]) -> [String: Any] { ["type": "object", "properties": props, "required": required] }
        let num: [String: Any] = ["type": "number"], str: [String: Any] = ["type": "string"]
        return [
            ["name": "look", "description": "A picture of what the user is looking at: the part they circled (target \"circled\", the default when they circled something), the browser window showing their page (\"page\", the default otherwise, even if another window is on top of it), or the whole display (\"screen\"). On a web page job the tab is reloaded first, so you see your latest changes. Use it to check a visual change.",
             "inputSchema": schema(["target": ["type": "string", "enum": ["circled", "page", "screen"]]], [])],
            ["name": "point", "description": "Flies Kumoro's cursor to a spot in the picture `look` last returned (x, y in its pixels from the top-left) with a short caption.",
             "inputSchema": schema(["x": num, "y": num, "caption": str], ["x", "y"])],
            ["name": "highlight", "description": "Glows around a rectangle in the picture `look` last returned (x, y, width, height in its pixels), e.g. to show where you changed something.",
             "inputSchema": schema(["x": num, "y": num, "width": num, "height": num], ["x", "y", "width", "height"])],
            ["name": "ask", "description": "Asks the user a short question and waits for their answer (they can tap an option or just say it). Only for a real decision you can't make yourself.",
             "inputSchema": schema(["question": str, "options": ["type": "array", "items": str, "description": "Up to 3 short choices"]], ["question"])],
            ["name": "approve", "description": "Permission prompt: the coding agent's permission requests are sent here for the user to allow or deny.",
             "inputSchema": schema(["tool_name": str, "input": ["type": "object"], "tool_use_id": str], ["tool_name", "input"])],
            ["name": "say", "description": "Shows the user one short progress note beside their cursor (and says it aloud when they have spoken replies on). Use sparingly.",
             "inputSchema": schema(["text": str], ["text"])],
        ]
    }()

    private func text(_ s: String, error: Bool = false) -> [String: Any] { ["content": [["type": "text", "text": s]], "isError": error] }

    private func call(_ name: String, _ args: [String: Any], job id: UUID) async -> [String: Any] {
        let app = AppState.shared
        func num(_ k: String) -> Double? { (args[k] as? NSNumber)?.doubleValue ?? (args[k] as? String).flatMap(Double.init) }
        guard var job = jobs[id] else { return text("That job has ended.", error: true) }
        app.record("codingbridge.call", name)
        switch name {
        case "look":
            app.mutateCodingJob(id) { $0.activity = "Looking at your screen" }
            guard app.permissions.state(.screenRecording) == .allowed else { return text("Screen Recording isn't allowed for Kumoro, so I can't see the screen.", error: true) }
            // "circled" (default when they circled something), "page" (the browser window itself, even with something on top of it),
            // or "screen" (the whole display).
            let asked = args["target"] as? String
            let target = asked ?? (job.circleRect != nil ? "circled" : "page")
            let wantScreen = target == "screen"
            // A page job looks at its own work: reload the tab first, or it sees the old page and can't confirm the change.
            if !wantScreen, let cj = app.codingJobs.first(where: { $0.id == id }), cj.pageURL != nil, app.settings.codingReloadPages {
                app.reloadPages(for: cj)
                try? await Task.sleep(for: .milliseconds(1500))
            }
            if target == "page", let win = try? await ScreenContextService.shared.frontWindowChoice(),
               let image = try? await ScreenContextService.shared.captureWindow(win.id), let frame = await ScreenContextService.shared.windowFrame(win.id),
               let png = ScreenContextService.png(image, maxSide: 1400), let rep = NSBitmapImageRep(data: png) {
                job.lastLook = Look(rect: frame, pixels: CGSize(width: rep.pixelsWide, height: rep.pixelsHigh))
                jobs[id] = job
                return ["content": [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
                                    ["type": "text", "text": "This is the \(win.appName) window (\(win.title.prefix(60))), \(rep.pixelsWide)×\(rep.pixelsHigh) pixels. Coordinates for point and highlight are pixels in this image, from the top-left."]]]
            }
            let screen = job.circleScreen.flatMap { f in NSScreen.screens.first { $0.frame == f } }
                ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            guard let screen, let full = try? await ScreenContextService.shared.captureDisplay(screen) else { return text("I couldn't capture the screen.", error: true) }
            var image = full
            var rect = screen.frame
            if !wantScreen, let c = job.circleRect {
                let f = screen.frame, k = CGFloat(full.width) / f.width
                let px = CGRect(x: (c.minX - f.minX) * k, y: (f.maxY - c.maxY) * k, width: c.width * k, height: c.height * k).integral
                if let crop = full.cropping(to: px) { image = crop; rect = c }
            }
            guard let png = ScreenContextService.png(image, maxSide: 1400), let rep = NSBitmapImageRep(data: png) else { return text("I couldn't read the picture.", error: true) }
            job.lastLook = Look(rect: rect, pixels: CGSize(width: rep.pixelsWide, height: rep.pixelsHigh))
            jobs[id] = job
            let what = wantScreen || job.circleRect == nil ? "the whole display" : "the area the user circled"
            return ["content": [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
                                ["type": "text", "text": "This is \(what), \(rep.pixelsWide)×\(rep.pixelsHigh) pixels. Coordinates for point and highlight are pixels in this image, from the top-left."]]]
        case "point", "highlight":
            guard let look = job.lastLook else { return text("Call look first, so I know which picture your coordinates are in.", error: true) }
            func global(_ x: Double, _ y: Double) -> NSPoint {
                NSPoint(x: look.rect.minX + CGFloat(x) / look.pixels.width * look.rect.width, y: look.rect.maxY - CGFloat(y) / look.pixels.height * look.rect.height)
            }
            guard let x = num("x"), let y = num("y") else { return text("x and y are required.", error: true) }
            Router.shared.cursorWake()
            if name == "point" {
                Router.shared.bridgePoint(global(x, y), (args["caption"] as? String).map { String($0.prefix(120)) }, 3.5)
            } else {
                guard let w = num("width"), let h = num("height") else { return text("width and height are required.", error: true) }
                let bl = global(x, y + h)
                Router.shared.bridgeHighlight(CGRect(x: bl.x, y: bl.y, width: CGFloat(w) / look.pixels.width * look.rect.width,
                                                     height: CGFloat(h) / look.pixels.height * look.rect.height))
            }
            return text("Shown.")
        case "say":
            guard let t = args["text"] as? String, !t.isEmpty else { return text("text is required.", error: true) }
            app.announce(String(t.prefix(200)), spoken: String(t.prefix(200)))
            return text("Shown.")
        case "ask":
            guard let q = args["question"] as? String, !q.isEmpty else { return text("question is required.", error: true) }
            let opts = (args["options"] as? [String] ?? []).prefix(3).map { NotchQuestion.Option(id: $0, label: String($0.prefix(28)), style: .plain) }
            var question = NotchQuestion(jobID: id, title: String(q.prefix(140)), options: opts, freeText: true)
            if question.options.isEmpty { question.options = [] }
            app.mutateCodingJob(id) { $0.activity = "Waiting for your answer" }
            let answer = await app.askUser(question)
            app.mutateCodingJob(id) { $0.activity = "Working" }
            return text(answer ?? "The user didn't answer. Decide for yourself, conservatively.")
        case "approve":
            let tool = args["tool_name"] as? String ?? ""
            let input = args["input"] as? [String: Any] ?? [:]
            let rules = app.settings.codingAllow[job.folder.path] ?? []
            let review = CodingApprovals.review(tool: tool, input: input, folder: job.folder, rules: rules)
            app.record("codingbridge.approve", "tool=\(tool) auto=\(review.autoAllow) risky=\(review.risky)")
            if review.autoAllow || ((job.freeCommands || app.settings.codingAgentAccess == .editsAndCommands) && tool == "Bash" && !review.risky) { return text(CodingApprovals.verdict(.allow, input: input)) }
            var options = [NotchQuestion.Option(id: "allow", label: "Allow", style: .primary)]
            if review.ruleKey != nil { options.append(.init(id: "always", label: "Always here", style: .plain)) }
            options.append(.init(id: "deny", label: "Deny", style: .destructive))
            let q = NotchQuestion(jobID: id, title: review.title, detail: String(review.summary.prefix(300)), warning: review.warning, options: options)
            app.mutateCodingJob(id) { $0.activity = "Waiting for your OK" }
            let answer = await app.askUser(q)
            app.mutateCodingJob(id) { $0.activity = "Working" }
            switch answer {
            case "always":
                if let key = review.ruleKey { var list = app.settings.codingAllow[job.folder.path] ?? []; if !list.contains(key) { list.append(key) }; app.settings.codingAllow[job.folder.path] = list }
                return text(CodingApprovals.verdict(.allow, input: input))
            case "allow":
                return text(CodingApprovals.verdict(.allow, input: input))
            case nil:
                return text(CodingApprovals.verdict(.deny, input: input, denyMessage: "The user didn't answer in time, so this wasn't done. Carry on without it, or say what you couldn't do."))
            default:
                return text(CodingApprovals.verdict(.deny, input: input, denyMessage: "The user said no to this. Don't try it another way; carry on without it or say what you couldn't do."))
            }
        default:
            return text("Unknown tool.", error: true)
        }
    }
}
