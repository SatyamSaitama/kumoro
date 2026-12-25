import AppKit
import ApplicationServices
import SwiftUI

/// A whiteboard app or site you have in front (Excalidraw, tldraw, Freeform, Miro…) that an explanation can be drawn in.
struct ExternalBoard: Equatable {
    enum Kind: Equatable { case excalidraw, image }
    var name: String
    var kind: Kind
    var pid: pid_t
    /// The board's window in screen coordinates (top-left origin), for placing each step.
    var frame: CGRect

    /// Whiteboards by page address or app name. Excalidraw takes real, editable shapes; the rest take each step as a picture.
    static let boards: [(match: String, name: String, kind: Kind)] = [
        ("excalidraw", "Excalidraw", .excalidraw), ("tldraw", "tldraw", .image), ("miro.com", "Miro", .image),
        ("figma.com/board", "FigJam", .image), ("app.diagrams.net", "draw.io", .image), ("draw.io", "draw.io", .image),
        ("whimsical.com", "Whimsical", .image), ("Freeform", "Freeform", .image), ("Miro", "Miro", .image),
    ]

    /// The whiteboard you can actually see right now: the windows on this screen, front to back, by their owner and
    /// title ("Excalidraw Whiteboard — Google Chrome", "Freeform"), skipping Kumoro's own, tiny ones, and ones mostly
    /// hidden behind others. Nothing is assumed from which app you used last.
    static func onScreen() -> ExternalBoard? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        var covering: [CGRect] = []   // windows in front of the one being looked at
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let frame = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard pid != me, frame.width >= 300, frame.height >= 200 else { continue }
            guard ScreenPrivacy.permitted(pid: pid) else { covering.append(frame); continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let title = w[kCGWindowName as String] as? String
            if let m = match(app: owner, url: nil, title: title), visibleShare(frame, under: covering) >= 0.5 {
                return ExternalBoard(name: m.name, kind: m.kind, pid: pid, frame: frame)
            }
            covering.append(frame)
        }
        return nil
    }

    /// Roughly how much of `frame` isn't covered by the windows in front of it (a 10×10 sample grid).
    static func visibleShare(_ frame: CGRect, under front: [CGRect]) -> Double {
        var seen = 0
        for i in 0..<10 { for j in 0..<10 {
            let p = CGPoint(x: frame.minX + frame.width * (CGFloat(i) + 0.5) / 10, y: frame.minY + frame.height * (CGFloat(j) + 0.5) / 10)
            if !front.contains(where: { $0.contains(p) }) { seen += 1 }
        } }
        return Double(seen) / 100
    }

    /// The board matching what's in front, from its app name and page address/title.
    static func match(app: String, url: String?, title: String?) -> (name: String, kind: Kind)? {
        let haystack = [app, url ?? "", title ?? ""].joined(separator: " ").lowercased()
        return boards.first { haystack.contains($0.match.lowercased()) }.map { ($0.name, $0.kind) }
    }
}

extension AppState {
    // MARK: Is this an explanation?

    /// "Explain patient finder", "teach me recursion", "how does DNS work", "walk me through the TCP handshake" — a topic to
    /// understand (a spoken and drawn lesson). Not something on screen ("explain this error"), and not a tutorial: learning to
    /// DO something by clicking ("how do I export", "teach me how to remove a background", "walk me through exporting a PDF")
    /// is a walkthrough, see `isWalkthroughRequest`. The two never both match.
    nonisolated static func explainTopic(_ text: String) -> String? {
        // Speech recognition punctuates pauses ("Explain, OAuth to me"): a comma after the first words isn't meaning.
        let t = droppingFillers(text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?")))
            .replacingOccurrences(of: "^((?:\\w+ ){0,2}\\w+), ", with: "$1 ", options: .regularExpression)
            .replacingOccurrences(of: "^(hey kumoro|kumoro|please|can you|could you|would you)[ ,]+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^(please|can you|could you)[ ,]+", with: "", options: .regularExpression)
        let prefixes = ["explain to me ", "explain me ", "explain ", "teach me about ", "teach me ", "help me understand ",
                        "walk me through how ", "walk me through ", "break down ", "eli5 ", "how does ", "how do ", "how is "]
        guard let p = prefixes.first(where: { t.hasPrefix($0) }) else { return nil }
        var topic = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
        // "Teach me how to…" / "walk me through how to…" / "walk me through exporting…" / "…in Photoshop": doing it, so a tutorial.
        if ["teach me ", "teach me about ", "walk me through how ", "walk me through "].contains(p), isDoingSomething(topic) { return nil }
        if p == "how do ", topic.hasPrefix("i ") || topic.hasPrefix("you ") || topic.hasPrefix("we ") { return nil }   // a task, not a topic
        // About the screen: the assistant looks instead of teaching from scratch.
        let deictic = ["this", "that", "these", "those", "it", "here", "the screen", "my screen", "on screen", "this error", "what i'm", "what i am"]
        if deictic.contains(where: { topic == $0 || topic.hasPrefix($0 + " ") }) || topic.contains("on my screen") || topic.contains("on screen") { return nil }
        topic = topic.replacingOccurrences(of: "^(what|how) (to )?", with: "", options: .regularExpression)
        topic = topic.replacingOccurrences(of: " (works?|work|is)$", with: "", options: .regularExpression)
        topic = topic.replacingOccurrences(of: " (to|for) (me|us)$", with: "", options: .regularExpression)
        return topic.count >= 3 ? topic : nil
    }

    /// The wording of someone learning to do something themselves: "how to export", "exporting a pdf", "remove the background in photoshop".
    nonisolated static func isDoingSomething(_ topic: String) -> Bool {
        let t = topic.lowercased()
        if t.hasPrefix("how to ") || t.hasPrefix("to ") { return true }
        // A gerund up front ("exporting a PDF", "setting up ssh"), except the few nouns that end in -ing.
        if let first = t.split(separator: " ").first, first.hasSuffix("ing"), first.count > 4,
           !["something", "anything", "everything", "nothing", "spring", "string", "building", "engineering", "programming", "networking", "computing", "marketing", "morphing"].contains(String(first)) { return true }
        // Named apps or sites: "… in photoshop", "… on github".
        return t.range(of: #" (in|on|with|using|inside) (the )?(photoshop|figma|excel|sheets|word|docs|gmail|github|slack|notion|chrome|safari|xcode|vs ?code|terminal|finder|settings|system settings|preview|keynote|pages|numbers|canva|illustrator|premiere|final cut|blender|zoom|teams|outlook|linear|jira|trello|shopify|wordpress|stripe|aws|vercel|firebase)\b"#, options: .regularExpression) != nil
    }

    // MARK: Explaining with a sketch

    /// Teaches a topic by drawing it step by step and saying each step. If a whiteboard app is in front, asks first
    /// whether to use it; otherwise draws on Kumoro's own board over the screen.
    func explainWithSketch(_ topic: String, request: String, fromVoice: Bool) async {
        record("explain.start", "chars=\(topic.count)")
        // Only a whiteboard that's actually visible on screen right now counts.
        if let board = ExternalBoard.onScreen() {
            boardOffer = (topic, request, board, fromVoice, Date())
            record("explain.board_offer", board.name)
            let ask = "I see \(board.name) on your screen — want me to explain \(topic) there? Or on my own board?"
            if fromVoice { say(ask); listenForAnswer() } else { explainReply(ask) }
            return
        }
        await sketchLesson(topic: topic, request: request, board: nil, fromVoice: fromVoice)
    }

    /// The answer to "want me to use Excalidraw?": starts the lesson there or on Kumoro's board. True when it was one.
    func takeBoardOfferAnswer(_ text: String) -> Bool {
        guard let offer = boardOffer else { return false }
        guard Date().timeIntervalSince(offer.at) < 120 else { boardOffer = nil; return false }
        guard let useIt = Self.boardAnswer(text, board: offer.board.name) else { return false }
        boardOffer = nil
        record("explain.board_answer", useIt ? "use" : "own")
        Task { await sketchLesson(topic: offer.topic, request: offer.request, board: useIt ? offer.board : nil, fromVoice: offer.fromVoice) }
        return true
    }

    /// true = use the board, false = Kumoro's own, nil = not an answer.
    nonisolated static func boardAnswer(_ text: String, board: String) -> Bool? {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        func said(_ list: [String]) -> Bool { list.contains { t == $0 || t.hasPrefix($0 + " ") || t.hasPrefix($0 + ",") } }
        if said(["no", "nope", "not there", "don't", "default"]) || ["your board", "own board", "your own"].contains(where: { t.contains($0) }) { return false }
        if said(["yes", "yeah", "yep", "sure", "ok", "okay", "go ahead", "use it", "do it", "please", "there", "sounds good"])
            || t.contains(board.lowercased()) { return true }
        return nil
    }

    /// A one-off line in the chat and the bubble (typed requests).
    private func explainReply(_ s: String) {
        showBubble(s, seconds: 10)
        let convID = ensureConversation()
        mutateConversation(convID) { $0.messages.append(Message(role: .coordinator, authorName: "Kumoro", text: s)) }
        scheduleSave()
    }

    /// Draws the lesson: a title, one idea per step in reading order, each drawn and then said.
    func sketchLesson(topic: String, request: String, board: ExternalBoard?, fromVoice: Bool) async {
        let ink = board?.kind == .excalidraw
            ? " It goes on a white whiteboard: use dark ink (#1e1e1e, #1971c2, #e03131, #2f9e44, #f08c00), never white or pale colors."
            : " It goes on a dark board: use bright colors that show on dark (#FFFFFF, #FFD166, #06D6A0, #4CC9F0, #FF4D6D)."
        let lesson = """
            Explain "\(topic)" as a whiteboard lesson, like a teacher sketching while talking (the user asked: "\(request)"). \
            Plan a title, then 3–6 steps in reading order (left to right, top to bottom), each ONE idea shown as a small diagram \
            with a short label, connected by arrows where one leads to the next, and a one-line takeaway at the end. \
            Each part's SAY explains that part in one or two plain spoken sentences, as you'd say it while drawing it.\(ink)
            """
        drawLesson = request
        drawBoard = board
        defer { drawLesson = nil; drawBoard = nil }
        if let board { NSRunningApplication(processIdentifier: board.pid)?.activate() }
        await runDrawing(lesson, fromVoice: fromVoice)
    }

    // MARK: Drawing into another app

    /// Puts one drawn step into the board: moves the pointer to where the step belongs in its window, then pastes it —
    /// as editable Excalidraw shapes, or as a picture for other boards. Your clipboard is put back afterwards.
    func pasteIntoBoard(_ shapes: [DrawShape], viewBox: CGRect, board: ExternalBoard, step: Int) async {
        guard !shapes.isEmpty else { return }
        let vb = viewBox.isEmpty ? CGRect(x: 0, y: 0, width: 1000, height: 1000) : viewBox
        let bounds = shapes.reduce(CGRect.null) { $0.union(Self.bounds(of: $1)) }
        guard !bounds.isNull else { return }
        // Where this step goes in the board's window (leaving room for the browser's toolbar and the board's own).
        // A paste lands centered on the pointer, so every step is placed at the same scale as its shapes are pasted:
        // a drawing pasted in several groups lines up as one.
        let area = boardArea ?? Self.boardContent(board)
        let k = Self.boardScale(viewBox: vb, area: area)
        let x = area.midX + (bounds.midX - vb.midX) * k
        let y = area.midY + (bounds.midY - vb.midY) * k
        boardDrawn.append((board.pid, CGRect(x: x - bounds.width * k / 2, y: y - bounds.height * k / 2, width: bounds.width * k, height: bounds.height * k)))
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        _ = await Self.glidePointer(to: NSPoint(x: x, y: primaryHeight - y), over: 0.25)

        let pb = NSPasteboard.general
        let saved = pb.pasteboardItems?.compactMap { item -> NSPasteboardItem? in
            let copy = NSPasteboardItem()
            for type in item.types { if let d = item.data(forType: type) { copy.setData(d, forType: type) } }
            return copy
        } ?? []
        pb.clearContents()
        switch board.kind {
        case .excalidraw:
            pb.setString(Self.excalidrawClipboard(shapes, group: "kumoro-step-\(step)-\(UUID().uuidString.prefix(6))", scale: k), forType: .string)
        case .image:
            guard let png = Self.png(of: shapes, viewBox: bounds.insetBy(dx: -20, dy: -20)) else { return }
            pb.setData(png, forType: .png)
        }
        NSRunningApplication(processIdentifier: board.pid)?.activate()
        try? await Task.sleep(for: .milliseconds(120))
        if board.kind == .excalidraw {
            // The page only takes a paste once its canvas has focus (not the address bar or a menu): click there first.
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(40))
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        try? await ScreenDriver().key("cmd+v")
        try? await Task.sleep(for: .milliseconds(450))
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
        record("explain.board_paste", "board=\(board.name) step=\(step) shapes=\(shapes.count)")
    }

    static func bounds(of s: DrawShape) -> CGRect {
        if let text = s.text {
            let w = CGFloat(text.count) * s.fontSize * 0.55
            let x = s.anchor == 1 ? s.textPoint.x - w / 2 : s.anchor == 2 ? s.textPoint.x - w : s.textPoint.x
            return CGRect(x: x, y: s.textPoint.y - s.fontSize, width: w, height: s.fontSize * 1.2)
        }
        return s.path.boundingRect
    }

    /// One step as a PNG (for boards that take pictures).
    static func png(of shapes: [DrawShape], viewBox: CGRect) -> Data? {
        let scale: CGFloat = 1.2
        let size = CGSize(width: viewBox.width * scale, height: viewBox.height * scale)
        let view = DrawingLayer(shapes: shapes.map { var s = $0; s.at = nil; return s }, viewBox: viewBox, start: .distantPast, size: size, style: .classic)
            .frame(width: size.width, height: size.height)   // started long ago, so every stroke is finished
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// Shapes as Excalidraw's own clipboard format, so a paste makes real, editable, hand-drawn-looking elements grouped
    /// per step. Paths become lines (curves sampled), text stays text.
    /// The part of the board's window drawings go in: clear of the browser's toolbar and the board's own.
    static func boardContent(_ board: ExternalBoard) -> CGRect {
        let f = board.frame
        return CGRect(x: f.minX + f.width * 0.08, y: f.minY + 140, width: f.width * 0.84, height: max(100, f.height - 200))
    }

    /// A spot on the board with nothing drawn on it (to click so nothing stays selected).
    static func emptyBoardPoint(_ board: ExternalBoard, drawn: [CGRect]) -> CGPoint {
        let c = boardContent(board)
        let candidates = [CGPoint(x: c.maxX - 30, y: c.midY), CGPoint(x: c.maxX - 30, y: c.minY + 40),
                          CGPoint(x: c.midX, y: c.maxY - 10), CGPoint(x: c.minX + 260, y: c.maxY - 10)]
        return candidates.first { p in !drawn.contains { $0.insetBy(dx: -12, dy: -12).contains(p) } } ?? candidates[0]
    }

    /// Board units per viewBox unit: the whole drawing fits `area` at 100% zoom.
    static func boardScale(viewBox vb: CGRect, area: CGRect) -> CGFloat {
        min(1.2, area.width / max(vb.width, 1), area.height / max(vb.height, 1))
    }

    /// Where a new picture goes on a board that already has drawings: the wider empty side beside them
    /// (or the whole window when nothing's there yet or neither side has room).
    static func freeBoardArea(_ board: ExternalBoard, drawn: [CGRect]) -> CGRect {
        let content = boardContent(board)
        let used = drawn.reduce(CGRect.null) { $0.union($1) }.intersection(content)
        guard !used.isNull, !used.isEmpty else { return content }
        let left = CGRect(x: content.minX, y: content.minY, width: used.minX - content.minX - 30, height: content.height)
        let right = CGRect(x: used.maxX + 30, y: content.minY, width: content.maxX - used.maxX - 30, height: content.height)
        let side = left.width >= right.width ? left : right
        // A narrow strip would make a tiny picture (and Excalidraw's panel sits on the left): then there's no room.
        return side.width >= content.width * 0.45 ? side : content
    }

    static func excalidrawClipboard(_ shapes: [DrawShape], group: String, scale k: CGFloat = 1.2) -> String {
        func hex(_ c: Color?) -> String {
            guard let c, let ns = NSColor(c).usingColorSpace(.sRGB) else { return "#1e1e1e" }
            return String(format: "#%02x%02x%02x", Int(ns.redComponent * 255), Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
        }
        func base(_ type: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, stroke: String) -> [String: Any] {
            ["id": UUID().uuidString, "type": type, "x": x, "y": y, "width": w, "height": h, "angle": 0,
             "strokeColor": stroke, "backgroundColor": "transparent", "fillStyle": "solid", "strokeWidth": 2,
             "strokeStyle": "solid", "roughness": 1, "opacity": 100, "groupIds": [group], "frameId": NSNull(),
             "roundness": NSNull(), "seed": Int.random(in: 1...2_000_000_000), "version": 1,
             "versionNonce": Int.random(in: 1...2_000_000_000), "isDeleted": false, "boundElements": NSNull(),
             "updated": Int(Date().timeIntervalSince1970 * 1000), "link": NSNull(), "locked": false]
        }
        var elements: [[String: Any]] = []
        for s in shapes {
            if let text = s.text {
                let size = s.fontSize * k * 0.85
                let w = CGFloat(text.count) * size * 0.55
                let x = s.textPoint.x * k - (s.anchor == 1 ? w / 2 : s.anchor == 2 ? w : 0)
                var e = base("text", x: x, y: (s.textPoint.y - s.fontSize) * k, w: w, h: size * 1.25, stroke: hex(s.fill ?? s.stroke))
                e["text"] = text; e["originalText"] = text; e["fontSize"] = size; e["fontFamily"] = 1
                e["textAlign"] = s.anchor == 1 ? "center" : s.anchor == 2 ? "right" : "left"
                e["verticalAlign"] = "top"; e["containerId"] = NSNull(); e["lineHeight"] = 1.25; e["autoResize"] = true
                elements.append(e)
                continue
            }
            for points in Self.polylines(s.path) where points.count >= 2 {
                let pts = points.map { CGPoint(x: $0.x * k, y: $0.y * k) }
                let minX = pts.map(\.x).min()!, minY = pts.map(\.y).min()!
                let maxX = pts.map(\.x).max()!, maxY = pts.map(\.y).max()!
                let origin = pts[0]
                var e = base("line", x: origin.x, y: origin.y, w: maxX - minX, h: maxY - minY, stroke: hex(s.stroke ?? s.fill))
                e["points"] = pts.map { [$0.x - origin.x, $0.y - origin.y] }
                e["lastCommittedPoint"] = NSNull(); e["startBinding"] = NSNull(); e["endBinding"] = NSNull()
                e["startArrowhead"] = NSNull(); e["endArrowhead"] = NSNull()
                e["strokeWidth"] = max(1, min(4, Int((s.width / 2).rounded())))
                if !s.dash.isEmpty { e["strokeStyle"] = "dashed" }
                let closed = hypot(pts[0].x - pts.last!.x, pts[0].y - pts.last!.y) < 2
                if closed, let fill = s.fill { e["backgroundColor"] = hex(fill); e["fillStyle"] = "hachure" }
                elements.append(e)
            }
        }
        let clip: [String: Any] = ["type": "excalidraw/clipboard", "elements": elements, "files": [String: Any]()]
        guard let d = try? JSONSerialization.data(withJSONObject: clip) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    /// A path's subpaths as point lists, curves sampled into short segments; closed subpaths end where they began.
    static func polylines(_ path: Path) -> [[CGPoint]] {
        var out: [[CGPoint]] = [], current: [CGPoint] = []
        var last = CGPoint.zero, start = CGPoint.zero
        func sample(_ n: Int, _ f: (CGFloat) -> CGPoint) { for i in 1...n { current.append(f(CGFloat(i) / CGFloat(n))) } }
        path.forEach { (el: Path.Element) -> Void in
            switch el {
            case .move(let p):
                if current.count > 1 { out.append(current) }
                current = [p]; last = p; start = p
            case .line(let p):
                current.append(p); last = p
            case .quadCurve(let p, let c):
                let a = last
                sample(8) { Gestures.bezier([a, c, p], $0) }
                last = p
            case .curve(let p, let c1, let c2):
                let a = last
                sample(12) { Gestures.bezier([a, c1, c2, p], $0) }
                last = p
            case .closeSubpath:
                current.append(start); last = start
            }
        }
        if current.count > 1 { out.append(current) }
        return out
    }
}
