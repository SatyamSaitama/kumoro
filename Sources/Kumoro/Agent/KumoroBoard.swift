import AppKit
import SwiftUI

/// Drawing into Excalidraw as real shapes: the sketch becomes real, editable, hand-drawn Excalidraw shapes pasted
/// onto the board in free space, in small groups so it builds up, instead of being drawn over the window.
@MainActor
enum KumoroBoard {
    static let note = """
    EXCALIDRAW IS OPEN: your sketch is pasted onto its white board as real, editable hand-drawn shapes (not drawn over \
    the screen). Draw the picture itself in a viewBox of "0 0 1000 700", as a fresh drawing that fills it. Dark outlines \
    (#1e1e1e) with colour fills where they help, dark text; never white or pale strokes.
    """

    /// The board to draw on, if this request belongs there.
    static func target(goal: String, board: ExternalBoard?) -> ExternalBoard? {
        guard let board, board.kind == .excalidraw, !AppState.drawsOverScreen(goal) else { return nil }
        return board
    }

    /// The last drawing pasted, so a corrected version can take its place.
    struct Pasted { var pid: pid_t; var groups: Int; var drawnBefore: Int; var area: CGRect }
    static var last: Pasted?

    /// Pastes the sketch. `replacing`: a corrected version of the drawing just pasted, which is undone first and the
    /// new one put in the same place.
    static func paste(_ svg: String, onto board: ExternalBoard, pictureSize: CGSize, replacing: Bool = false) async -> String {
        let parsed = SVGDrawing.parse(svg, defaultColor: Color(red: 0.12, green: 0.12, blue: 0.12))
        guard !parsed.shapes.isEmpty else { return "FAILED: the sketch had nothing drawable" }
        let vb = parsed.viewBox.width > 1 && parsed.viewBox.height > 1 ? parsed.viewBox : CGRect(origin: .zero, size: pictureSize)
        let app = AppState.shared
        if let app = NSRunningApplication(processIdentifier: board.pid) { await KumoroFront.bring(app, timeout: .milliseconds(500)) }
        if replacing, let prev = last, prev.pid == board.pid, prev.groups > 0 {
            // Take the old version off the board: each pasted group is one undo in Excalidraw.
            try? await Task.sleep(for: .milliseconds(150))
            for _ in 0..<prev.groups {
                try? await ScreenDriver().key("cmd+z")
                try? await Task.sleep(for: .milliseconds(90))
            }
            app.boardDrawn = Array(app.boardDrawn.prefix(prev.drawnBefore))
            app.boardArea = prev.area
            defer { app.boardArea = nil }
            let groups = await pasteGroups(svg, parsed.shapes, viewBox: vb, board: board)
            last = Pasted(pid: board.pid, groups: groups, drawnBefore: prev.drawnBefore, area: prev.area)
            Log.app.notice("kumoro board: replaced the drawing with \(parsed.shapes.count) shapes")
            return "Replaced the drawing on the \(board.name) board with the corrected one (\(parsed.shapes.count) shapes)"
        }
        let area: CGRect
        if let r = reserved, r.pid == board.pid { area = r.area; reserved = nil } else { area = await chooseArea(board) }
        app.boardArea = area
        defer { app.boardArea = nil }
        let before = app.boardDrawn.count
        let shapes = parsed.shapes
        let step = await pasteGroups(svg, shapes, viewBox: vb, board: board)
        last = Pasted(pid: board.pid, groups: step, drawnBefore: before, area: area)
        Log.app.notice("kumoro board: pasted \(shapes.count) shapes into \(board.name, privacy: .public) in \(step) groups")
        return "Drew it on the \(board.name) board as \(shapes.count) editable shapes"
    }

    /// The latest look at the screen, to see what's already on the board (set by the session before board work).
    static var latestLook: KumoroLook?
    /// Where the drawing in progress will go, chosen before the first stroke so it can be previewed right there.
    static var reserved: (pid: pid_t, area: CGRect)?

    /// Picks (and keeps) the spot for the next drawing.
    static func reserveArea(_ board: ExternalBoard) async -> CGRect {
        let area = await chooseArea(board)
        reserved = (board.pid, area)
        return area
    }

    /// Where a drawing in `viewBox` shows on screen inside `area`: centred, scaled as the paste scales it.
    static func frame(for viewBox: CGRect, in area: CGRect) -> CGRect {
        let k = AppState.boardScale(viewBox: viewBox, area: area)
        return CGRect(x: area.midX - viewBox.width * k / 2, y: area.midY - viewBox.height * k / 2,
                      width: viewBox.width * k, height: viewBox.height * k)
    }

    /// Free space on the board for a new drawing. It looks at the board itself, so it sees everything already drawn
    /// there (yours too, not just Kumoro's); with no room it slides the board along to empty space.
    private static func chooseArea(_ board: ExternalBoard) async -> CGRect {
        let app = AppState.shared
        let content = AppState.boardContent(board)
        if let look = latestLook, look.jpeg != nil {
            if let free = freeArea(in: look, content: content) {
                Log.app.notice("kumoro board: free space \(Int(free.width))×\(Int(free.height)) of \(Int(content.width))×\(Int(content.height))")
                return free
            }
            // Full: move to a fresh stretch of board.
            if let app = NSRunningApplication(processIdentifier: board.pid) { await KumoroFront.bring(app, timeout: .milliseconds(500)) }
            try? await Task.sleep(for: .milliseconds(150))
            await Pointer.scroll(dx: Int(content.width * 0.95), dy: 0, at: CGPoint(x: content.midX, y: content.midY))
            try? await Task.sleep(for: .milliseconds(250))
            app.boardDrawn = app.boardDrawn.map { $0.pid == board.pid ? ($0.pid, $0.rect.offsetBy(dx: -content.width * 0.95, dy: 0)) : $0 }
            Log.app.notice("kumoro board: no free space, moved along the board")
            return content
        }
        let area = AppState.freeBoardArea(board, drawn: app.boardDrawn.filter { $0.pid == board.pid }.map(\.rect))
        let used = app.boardDrawn.filter { $0.pid == board.pid }.reduce(CGRect.null) { $0.union($1.rect) }
        if area == content, !used.isNull, used.intersects(content) {
            let shift = used.maxX - content.minX + 60
            if let app = NSRunningApplication(processIdentifier: board.pid) { await KumoroFront.bring(app, timeout: .milliseconds(500)) }
            try? await Task.sleep(for: .milliseconds(150))
            await Pointer.scroll(dx: Int(shift), dy: 0, at: CGPoint(x: content.midX, y: content.midY))
            app.boardDrawn = app.boardDrawn.map { $0.pid == board.pid ? ($0.pid, $0.rect.offsetBy(dx: -shift, dy: 0)) : $0 }
            return content
        }
        return area
    }

    /// The biggest empty rectangle (about the drawing's 10:7 shape) in the board's canvas, from the screenshot:
    /// anything that isn't the board's background colour counts as taken, with a margin. Nil when there's no
    /// room for a drawing at least ~300 points tall.
    static func freeArea(in look: KumoroLook, content: CGRect, aspect: CGFloat = 10.0 / 7, cell: CGFloat = 16) -> CGRect? {
        guard let jpeg = look.jpeg, let rep = NSBitmapImageRep(data: jpeg), let image = rep.cgImage else { return nil }
        let vf = look.viewport.frame, ps = look.viewport.pictureSize
        let sx = ps.width / max(1, vf.width), sy = ps.height / max(1, vf.height)
        let crop = CGRect(x: (content.minX - vf.minX) * sx, y: (content.minY - vf.minY) * sy, width: content.width * sx, height: content.height * sy)
            .intersection(CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        guard !crop.isEmpty, let part = image.cropping(to: crop) else { return nil }
        let cols = max(1, Int(content.width / cell)), rows = max(1, Int(content.height / cell))
        let px = 6   // pixels per cell, so thin pencil lines still register
        let w = cols * px, h = rows * px
        var gray = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &gray, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        // The background is the commonest shade (white, or dark in dark mode).
        var hist = [Int](repeating: 0, count: 32)
        for g in gray { hist[Int(g) / 8] += 1 }
        let bg = Int(hist.indices.max { hist[$0] < hist[$1] }!) * 8 + 4
        var taken = [Bool](repeating: false, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                var hit = false
                for y in 0..<px where !hit {
                    let row = (h - 1 - (r * px + y)) * w   // CGContext rows run bottom-up
                    for x in 0..<px where abs(Int(gray[row + c * px + x]) - bg) > 28 { hit = true; break }
                }
                taken[r * cols + c] = hit
            }
        }
        // A margin around everything already there.
        var grown = taken
        for r in 0..<rows { for c in 0..<cols where taken[r * cols + c] {
            for dr in -2...2 { for dc in -2...2 {
                let rr = r + dr, cc = c + dc
                if rr >= 0, rr < rows, cc >= 0, cc < cols { grown[rr * cols + cc] = true }
            } }
        } }
        // Summed-area table, then the largest empty rectangle of the drawing's shape, nearest the middle.
        var sum = [Int](repeating: 0, count: (cols + 1) * (rows + 1))
        for r in 0..<rows { for c in 0..<cols {
            sum[(r + 1) * (cols + 1) + c + 1] = (grown[r * cols + c] ? 1 : 0) + sum[r * (cols + 1) + c + 1]
                + sum[(r + 1) * (cols + 1) + c] - sum[r * (cols + 1) + c]
        } }
        func empty(_ r: Int, _ c: Int, _ hh: Int, _ ww: Int) -> Bool {
            sum[(r + hh) * (cols + 1) + c + ww] - sum[r * (cols + 1) + c + ww] - sum[(r + hh) * (cols + 1) + c] + sum[r * (cols + 1) + c] == 0
        }
        let minRows = Int(300 / cell)
        var hh = rows
        while hh >= minRows {
            let ww = min(cols, Int((CGFloat(hh) * aspect).rounded()))
            var best: (Int, Int)?
            var bestD = CGFloat.infinity
            if ww >= 1 {
                for r in 0...(rows - hh) { for c in 0...(cols - ww) where empty(r, c, hh, ww) {
                    let d = hypot(CGFloat(c) + CGFloat(ww) / 2 - CGFloat(cols) / 2, CGFloat(r) + CGFloat(hh) / 2 - CGFloat(rows) / 2)
                    if d < bestD { bestD = d; best = (r, c) }
                } }
            }
            if let (r, c) = best {
                return CGRect(x: content.minX + CGFloat(c) * cell, y: content.minY + CGFloat(r) * cell,
                              width: CGFloat(ww) * cell, height: CGFloat(hh) * cell)
            }
            hh -= max(1, hh / 12)
        }
        return nil
    }

    /// The board's zoom (Excalidraw shows it, e.g. "68%", at its bottom left), so shapes are sized for the zoom the
    /// board is at and steps line up. 1 when it can't be read.
    static var zoom: CGFloat = 1
    static func zoom(in look: KumoroLook, board: ExternalBoard) -> CGFloat {
        let f = look.viewport.frame
        for e in look.elements {
            let t = e.text.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard t.hasSuffix("%"), let v = Double(t.dropLast().trimmingCharacters(in: .whitespaces)), v >= 10, v <= 300 else { continue }
            let p = CGPoint(x: f.minX + e.rect.midX * f.width, y: f.minY + e.rect.midY * f.height)
            guard board.frame.contains(p), p.y > board.frame.midY, p.x < board.frame.midX else { continue }
            return CGFloat(v / 100)
        }
        return 1
    }

    /// A lesson on the board: one area for the whole lesson, every step pasted where it belongs in it.
    struct Lesson { var board: ExternalBoard; var area: CGRect; var viewBox: CGRect; var steps = 0 }
    static var lesson: Lesson?

    static func startLesson(on board: ExternalBoard, viewBox: CGRect) async {
        lesson = Lesson(board: board, area: await chooseArea(board), viewBox: viewBox)
    }

    static func pasteStep(_ svg: String) async -> Bool {
        guard var l = lesson else { return false }
        let parsed = SVGDrawing.parse(svg, defaultColor: Color(red: 0.12, green: 0.12, blue: 0.12))
        guard !parsed.shapes.isEmpty else { return false }
        if !(await pasteNative(svg, parsed.shapes, viewBox: l.viewBox, board: l.board, area: l.area)) {
            AppState.shared.boardArea = l.area
            await AppState.shared.pasteIntoBoard(parsed.shapes, viewBox: l.viewBox, board: l.board, step: l.steps)
            AppState.shared.boardArea = nil
        }
        l.steps += 1
        lesson = l
        Log.app.notice("kumoro board: lesson step \(l.steps), \(parsed.shapes.count) shapes")
        return true
    }

    /// Pastes the whole drawing in one go, as one group. (Pasting it in parts placed each part by screen position, so
    /// at any zoom but 100% the parts drifted apart: a head floating above its neck.) Returns the groups pasted: 1.
    private static func pasteGroups(_ svg: String, _ shapes: [DrawShape], viewBox vb: CGRect, board: ExternalBoard) async -> Int {
        guard !Task.isCancelled, !shapes.isEmpty else { return 0 }
        if await pasteNative(svg, shapes, viewBox: vb, board: board, area: AppState.shared.boardArea ?? AppState.boardContent(board)) { return 1 }
        await AppState.shared.pasteIntoBoard(shapes, viewBox: vb, board: board, step: 0)
        return 1
    }

    /// Kumoro's excalidraw-sketch skill: its converter makes native Excalidraw shapes, pasted centred in the free
    /// area of the board (a paste lands centred on the pointer). Your clipboard is put back afterwards.
    private static func pasteNative(_ svg: String, _ shapes: [DrawShape], viewBox vb: CGRect, board: ExternalBoard, area: CGRect) async -> Bool {
        let app = AppState.shared
        let k = AppState.boardScale(viewBox: vb, area: area)
        // Shapes are made in board units: at 68% zoom they need to be 1/0.68 as big to fill the same space on screen.
        guard let json = await KumoroExcalidrawSkill.clipboard(svg: svg, scale: k / max(0.1, zoom)) else { return false }
        let bounds = shapes.reduce(CGRect.null) { $0.union(AppState.bounds(of: $1)) }
        guard !bounds.isNull else { return false }
        let x = area.midX + (bounds.midX - vb.midX) * k
        let y = area.midY + (bounds.midY - vb.midY) * k
        app.boardDrawn.append((board.pid, CGRect(x: x - bounds.width * k / 2, y: y - bounds.height * k / 2,
                                                 width: bounds.width * k, height: bounds.height * k)))
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        _ = await AppState.glidePointer(to: NSPoint(x: x, y: primaryHeight - y), over: 0.25)
        let pb = NSPasteboard.general
        let saved = pb.pasteboardItems?.compactMap { item -> NSPasteboardItem? in
            let copy = NSPasteboardItem()
            for type in item.types { if let d = item.data(forType: type) { copy.setData(d, forType: type) } }
            return copy
        } ?? []
        pb.clearContents()
        pb.setString(json, forType: .string)
        // Kumoro's own control may hold the keyboard (its text field): ⌘V must reach the board, not it.
        KumoroControlController.passThrough(true)
        defer { KumoroControlController.passThrough(false) }
        if let app = NSRunningApplication(processIdentifier: board.pid) { await KumoroFront.bring(app, timeout: .milliseconds(500)) }
        try? await Task.sleep(for: .milliseconds(120))
        // The page only takes a paste once its canvas has focus: click there first.
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(80))
        try? await ScreenDriver().key("cmd+v")
        try? await Task.sleep(for: .milliseconds(450))
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
        Log.app.notice("kumoro board: pasted with the excalidraw-sketch skill (\(json.count) bytes)")
        return true
    }

    /// The drawing on its own, on white, as the board will show it: what the artist checks before anything is pasted.
    static func preview(_ svg: String) -> (jpeg: Data, size: CGSize)? {
        let parsed = SVGDrawing.parse(svg, defaultColor: Color(red: 0.12, green: 0.12, blue: 0.12))
        guard !parsed.shapes.isEmpty else { return nil }
        let vb = parsed.viewBox.width > 1 && parsed.viewBox.height > 1 ? parsed.viewBox : CGRect(x: 0, y: 0, width: 1000, height: 700)
        let k = min(1, 1280 / vb.width)
        let size = CGSize(width: vb.width * k, height: vb.height * k)
        let view = ZStack {
            Color.white
            DrawingLayer(shapes: parsed.shapes.map { var s = $0; s.at = nil; return s }, viewBox: vb, start: .distantPast, size: size, style: .classic)
        }.frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = 1
        guard let cg = r.cgImage,
              let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
        return (jpeg, size)
    }
}
