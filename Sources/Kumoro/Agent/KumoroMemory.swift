import Foundation
import CoreGraphics

/// Text the app read somewhere on screen; rect is normalized to the viewport, top-left origin.
struct KumoroText: Equatable {
    var text: String
    var rect: CGRect
}

/// Something that changed on screen between turns, with when.
struct KumoroEvent: Equatable {
    var at: TimeInterval
    var appeared: [String]
    var disappeared: [String]
    var region: CGRect
    var app: String? = nil

    func describe(now: TimeInterval) -> String {
        let ago = String(format: "%.1f s ago", max(0, now - at))
        var parts: [String] = []
        if !appeared.isEmpty { parts.append("appeared " + appeared.prefix(8).map { "“\($0)”" }.joined(separator: ", ")) }
        if !disappeared.isEmpty { parts.append("disappeared " + disappeared.prefix(8).map { "“\($0)”" }.joined(separator: ", ")) }
        if parts.isEmpty { parts.append("changed (no readable text)") }
        let source = app.map { " (app context: " + $0 + ")" } ?? ""
        return "\(ago)\(source) near \(KumoroMemory.area(region)): " + parts.joined(separator: "; ")
    }
}

/// The session's short memory of the screen. The app watches continuously; this keeps the meaningful changes so a
/// question about something that already disappeared ("what number just flashed?") can be answered from evidence.
/// Bounded: at most 24 keyframes, ten seconds of keyframes and 64 MiB, whichever comes first; text events for two
/// minutes. Nothing is written to disk; `purge()` forgets everything.
actor KumoroMemory {
    typealias OCR = @Sendable (CGImage) async -> [KumoroText]

    struct Keyframe {
        var at: TimeInterval
        var region: CGRect
        var crop: CGImage
        var texts: [KumoroText]
        var bytes: Int { crop.bytesPerRow * crop.height }
    }

    static let maxKeyframes = 24
    static let keyframeWindow: TimeInterval = 10
    static let maxBytes = 64 << 20
    static let eventWindow: TimeInterval = 120
    static let grid = (cols: 48, rows: 30)
    /// Average luminance difference (0…255) for a tile to count as changed. Low enough for a small label.
    static let tileThreshold = 6

    private let ocr: OCR
    private var lastPrint: [UInt8]?
    private var visible: [KumoroText] = []
    private(set) var keyframes: [Keyframe] = []
    private(set) var events: [KumoroEvent] = []
    private(set) var framesSeen = 0
    private(set) var framesProcessed = 0
    /// When the last frame arrived and when the screen last changed (the stream only delivers frames on change).
    private(set) var lastFrameAt: TimeInterval?
    private(set) var lastChangeAt: TimeInterval?
    private(set) var epoch = 0
    private var motion = KumoroMotion()
    private var lastLargeRead = -Double.infinity
    private var deferred: Job?
    private var flushTask: Task<Void, Never>?
    private var fullRead: (at: TimeInterval, texts: [KumoroText])?

    /// Reuse only a full OCR result from exactly the requested capture.
    func elements(at t: TimeInterval) -> [ScreenElement]? {
        guard let fullRead, fullRead.at == t else { return nil }
        return fullRead.texts.enumerated().map { ScreenElement(id: $0.offset+1, text: $0.element.text, rect: $0.element.rect) }
    }

    init(ocr: @escaping OCR) { self.ocr = ocr }

    /// Feeds one complete frame and reads it now (tests and one-off use). Returns the first event it recorded.
    @discardableResult
    func observe(_ frame: CGImage, at t: TimeInterval) async -> KumoroEvent? {
        await observeAll(frame, at: t).first
    }

    /// Like `observe`, but each separate changed area (a number flashing on the left while a chat streams on the
    /// right) is read on its own, in parallel, so a busy region can't hide a small change.
    @discardableResult
    func observeAll(_ frame: CGImage, at t: TimeInterval) async -> [KumoroEvent] {
        guard let job = detect(frame, at: t) else { return [] }
        let reads = await read(job)
        guard job.epoch == epoch else { return [] }   // purged while reading
        return apply(job, reads)
    }

    /// The live path: change detection runs on every frame (cheap) and changed areas queue for reading, so a
    /// 750 ms flash is still read even while an earlier, larger area is being read. Returns at once.
    func ingest(_ frame: CGImage, at t: TimeInterval, epoch source: Int? = nil, app: String? = nil) {
        guard source == nil || source == epoch, var job = detect(frame, at: t) else { return }
        job.app = app
        // A large changing panel (often video) should not consume every OCR
        // slot. Retain its newest complete state, including the final still.
        let large = job.crops.contains { $0.region.width * $0.region.height > Self.smallArea }
        if deferred != nil || large && !job.first && t - lastLargeRead < 0.20 {
            let small = job.crops.filter { $0.region.width * $0.region.height <= Self.smallArea }
            if !small.isEmpty { enqueue(Job(at: t, crops: small, first: false, epoch: epoch, app: app)) }
            deferred = Job(at: t, crops: [(CGRect(x: 0, y: 0, width: 1, height: 1), frame)], first: false, epoch: epoch, app: app)
            if t - lastLargeRead >= 0.20 { flush(); return }
            if flushTask == nil {
                let delay = min(0.20, max(0, 0.20 - (t-lastLargeRead)))
                flushTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    await self?.flush()
                }
            }
            return
        }
        if large { lastLargeRead = t }
        enqueue(job)
    }

    private func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard let job = deferred else { return }
        deferred = nil
        lastLargeRead = job.at
        enqueue(job)
    }

    private func enqueue(_ job: Job) {
        queue.append(job)
        // Falling behind (a chat streaming, a video): older frames keep only their small areas, which is where
        // brief things like a flashed number live; the big busy area is read again from newer frames anyway.
        if queue.count > Self.backlog, job.crops.contains(where: { $0.region.width * $0.region.height > Self.smallArea }) {
            for i in 0..<(queue.count - 1) { queue[i].crops.removeAll { $0.region.width * $0.region.height > Self.smallArea } }
            queue.removeAll { $0.crops.isEmpty }
        }
        if queue.count > Self.maxQueue { queue.removeFirst(queue.count - Self.maxQueue) }
        guard !reading else { return }
        reading = true
        // Below the planner's own look, which must never wait behind memory.
        Task(priority: .background) { await self.drain() }
    }

    /// Waits until queued frames are read (tests).
    func settle() async {
        while reading || deferred != nil || !queue.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private struct Job {
        var at: TimeInterval
        var crops: [(region: CGRect, crop: CGImage)]
        var first: Bool
        var epoch: Int
        var app: String? = nil
    }

    private var queue: [Job] = []
    private var reading = false
    static let maxQueue = 36
    static let backlog = 4
    static let smallArea = 0.06

    private func drain() async {
        while !queue.isEmpty {
            let job = queue.removeFirst()
            guard job.epoch == epoch else { continue }
            let reads = await read(job)
            guard job.epoch == epoch else { continue }
            apply(job, reads)
        }
        reading = false
    }

    private func detect(_ frame: CGImage, at t: TimeInterval) -> Job? {
        if let lastFrameAt, t < lastFrameAt { return nil }
        framesSeen += 1
        lastFrameAt = max(lastFrameAt ?? t, t)
        let print = Self.luma(frame, cols: Self.grid.cols, rows: Self.grid.rows)
        let prevPrint = lastPrint
        lastPrint = print
        let regions: [CGRect]
        if let prev = prevPrint, prev.count == print.count {
            regions = Self.changedRegions(prev, print, cols: Self.grid.cols, rows: Self.grid.rows, threshold: Self.tileThreshold)
        } else {
            regions = [CGRect(x: 0, y: 0, width: 1, height: 1)]
        }
        guard !regions.isEmpty else { return nil }
        if let prevPrint { motion.observe(prevPrint, print, cols: Self.grid.cols, rows: Self.grid.rows, at: t) }
        lastChangeAt = max(lastChangeAt ?? t, t)
        framesProcessed += 1
        return Job(at: t, crops: regions.map { (region: $0, crop: Self.crop(frame, $0) ?? frame) }, first: prevPrint == nil, epoch: epoch)
    }

    private func read(_ job: Job) async -> [[KumoroText]] {
        let ocr = self.ocr
        // Vision is thread-safe per request: read every area at once.
        return await withTaskGroup(of: (Int, [KumoroText]).self) { group in
            for (i, c) in job.crops.enumerated() {
                let crop = c.crop
                group.addTask { (i, await ocr(crop)) }
            }
            var out = [[KumoroText]](repeating: [], count: job.crops.count)
            for await (i, r) in group { out[i] = r }
            return out
        }
    }

    @discardableResult
    private func apply(_ job: Job, _ reads: [[KumoroText]]) -> [KumoroEvent] {
        var recorded: [KumoroEvent] = []
        for (i, c) in job.crops.enumerated() {
            let region = c.region
            let read = reads[i].map { KumoroText(text: $0.text, rect: Self.unnormalize($0.rect, in: region)) }
            if region == CGRect(x: 0, y: 0, width: 1, height: 1) { fullRead = (job.at, read) }
            let before = visible.filter { $0.rect.intersects(region) }
            let beforeSet = Set(before.map { Self.key($0.text) }), nowSet = Set(read.map { Self.key($0.text) })
            let appeared = read.map(\.text).filter { !beforeSet.contains(Self.key($0)) }
            let disappeared = before.map(\.text).filter { !nowSet.contains(Self.key($0)) }
            visible.removeAll { $0.rect.intersects(region) }
            visible.append(contentsOf: read)
            keyframes.append(Keyframe(at: job.at, region: region, crop: c.crop, texts: read))
            guard !job.first, !(appeared.isEmpty && disappeared.isEmpty) else { continue }
            let e = KumoroEvent(at: job.at, appeared: Self.dedupe(appeared), disappeared: Self.dedupe(disappeared), region: region, app: job.app)
            events.append(e)
            recorded.append(e)
        }
        evict(now: job.at)
        return recorded
    }

    /// Recent changes for the planner, oldest first, as text.
    func recent(now: TimeInterval, limit: Int = 10) -> [String] {
        guard limit > 0 else { return [] }
        evict(now: now)
        var result = events.suffix(limit).map { ($0.at, $0.describe(now: now)) }
        if let at = motion.confirmedAt, let hint = motion.description(now: now) {
            result.insert((at, hint), at: result.firstIndex { $0.0 > at } ?? result.endIndex)
        }
        return result.suffix(limit).map { $0.1 }
    }

    /// The newest keyframe crop that showed `text` (for sending a picture of a past moment when allowed).
    func keyframe(containing text: String) -> Keyframe? {
        keyframes.last { k in k.texts.contains { Self.key($0.text).contains(Self.key(text)) } }
    }

    var bytes: Int { keyframes.reduce(0) { $0 + $1.bytes } }

    /// Counts only, for the timing log (never content).
    var stats: String { "frames \(framesSeen) changed \(framesProcessed) queued \(queue.count) events \(events.count)" }

    /// Forget everything (Stop, Pause, private app, new session). Work already in flight is discarded.
    func purge() {
        epoch &+= 1
        flushTask?.cancel()
        flushTask = nil
        deferred = nil
        fullRead = nil
        lastLargeRead = -.infinity
        motion = KumoroMotion()
        lastFrameAt = nil
        lastChangeAt = nil
        framesSeen = 0
        framesProcessed = 0
        queue = []
        lastPrint = nil
        visible = []
        keyframes = []
        events = []
    }

    private func evict(now: TimeInterval) {
        keyframes.removeAll { now - $0.at > Self.keyframeWindow }
        while keyframes.count > Self.maxKeyframes { keyframes.removeFirst() }
        while bytes > Self.maxBytes, !keyframes.isEmpty { keyframes.removeFirst() }
        events.removeAll { now - $0.at > Self.eventWindow }
        if events.count > 200 { events.removeFirst(events.count - 200) }
    }

    // MARK: pixels

    static func key(_ s: String) -> String { s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }

    static func dedupe(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert(key($0)).inserted }
    }

    /// "top-left", "center", "bottom-right"…
    static func area(_ r: CGRect) -> String {
        let v = r.midY < 0.34 ? "top" : r.midY > 0.66 ? "bottom" : "middle"
        let h = r.midX < 0.34 ? "left" : r.midX > 0.66 ? "right" : "center"
        return v == "middle" && h == "center" ? "the center" : v == "middle" ? "the \(h)" : "the \(v)-\(h)"
    }

    /// A cols×rows grid of average luminance.
    static func luma(_ image: CGImage, cols: Int, rows: Int) -> [UInt8] {
        // Downscale in the image's own colour space (no colour management), then weigh RGB by hand.
        var rgba = [UInt8](repeating: 0, count: cols * rows * 4)
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: cols * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: cols, height: rows))
            return true
        }
        guard ok else { return [UInt8](repeating: 0, count: cols * rows) }
        // A bitmap context's first row in memory is the top of the image, so index 0 is the top row.
        var out = [UInt8](repeating: 0, count: cols * rows)
        for i in 0..<(cols * rows) {
            let r = Int(rgba[i * 4]), g = Int(rgba[i * 4 + 1]), b = Int(rgba[i * 4 + 2])
            let y: Int = (r * 77 + g * 150 + b * 29) >> 8
            out[i] = UInt8(y)
        }
        return out
    }

    /// The bounding box (normalized, top-left origin, padded by a tile) of tiles that changed, or nil.
    static func changedRegion(_ a: [UInt8], _ b: [UInt8], cols: Int, rows: Int, threshold: Int) -> CGRect? {
        var minC = cols, minR = rows, maxC = -1, maxR = -1
        for r in 0..<rows {
            for c in 0..<cols where abs(Int(a[r * cols + c]) - Int(b[r * cols + c])) >= threshold {
                minC = min(minC, c); maxC = max(maxC, c); minR = min(minR, r); maxR = max(maxR, r)
            }
        }
        guard maxC >= 0 else { return nil }
        let c0 = max(0, minC - 1), r0 = max(0, minR - 1), c1 = min(cols, maxC + 2), r1 = min(rows, maxR + 2)
        return CGRect(x: Double(c0) / Double(cols), y: Double(r0) / Double(rows),
                      width: Double(c1 - c0) / Double(cols), height: Double(r1 - r0) / Double(rows))
    }

    /// Separate changed areas (tiles within one tile of each other join), each padded by a tile, smallest first.
    /// More than `limit` areas merge into one box so a frame never costs more than `limit` reads.
    static func changedRegions(_ a: [UInt8], _ b: [UInt8], cols: Int, rows: Int, threshold: Int, limit: Int = 6) -> [CGRect] {
        var changed = [Bool](repeating: false, count: cols * rows)
        for i in 0..<min(a.count, b.count, cols * rows) where abs(Int(a[i]) - Int(b[i])) >= threshold { changed[i] = true }
        var seen = [Bool](repeating: false, count: cols * rows)
        var boxes: [(c0: Int, r0: Int, c1: Int, r1: Int)] = []
        for start in 0..<(cols * rows) where changed[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var box = (c0: cols, r0: rows, c1: -1, r1: -1)
            while let i = stack.popLast() {
                let r = i / cols, c = i % cols
                box = (min(box.c0, c), min(box.r0, r), max(box.c1, c), max(box.r1, r))
                for dr in -2...2 { for dc in -2...2 {
                    let nr = r + dr, nc = c + dc
                    guard nr >= 0, nr < rows, nc >= 0, nc < cols else { continue }
                    let j = nr * cols + nc
                    if changed[j] && !seen[j] { seen[j] = true; stack.append(j) }
                } }
            }
            boxes.append(box)
        }
        guard !boxes.isEmpty else { return [] }
        if boxes.count > limit {
            boxes = [boxes.dropFirst().reduce(boxes[0]) { (min($0.c0, $1.c0), min($0.r0, $1.r0), max($0.c1, $1.c1), max($0.r1, $1.r1)) }]
        }
        return boxes.map { b in
            let c0 = max(0, b.c0 - 1), r0 = max(0, b.r0 - 1), c1 = min(cols, b.c1 + 2), r1 = min(rows, b.r1 + 2)
            return CGRect(x: Double(c0) / Double(cols), y: Double(r0) / Double(rows),
                          width: Double(c1 - c0) / Double(cols), height: Double(r1 - r0) / Double(rows))
        }
        .sorted { $0.width * $0.height < $1.width * $1.height }
    }

    static func crop(_ image: CGImage, _ r: CGRect) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return image.cropping(to: CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h).integral)
    }

    /// A rect normalized to a crop → normalized to the whole frame.
    static func unnormalize(_ r: CGRect, in region: CGRect) -> CGRect {
        CGRect(x: region.minX + r.minX * region.width, y: region.minY + r.minY * region.height,
               width: r.width * region.width, height: r.height * region.height)
    }

    /// On-device Vision OCR, as the production reader.
    static let visionOCR: OCR = { image in
        await ScreenGuide.elements(from: image).map { KumoroText(text: $0.text, rect: $0.rect) }
    }
}
