import CoreMedia
import Foundation
import ScreenCaptureKit
import Vision

/// The real-time loop: captures one screen region at up to 60 fps, hands every frame to a skill on its own queue,
/// and presses the keys it asks for straight away. The model only starts it; the moves are all local, so they
/// don't wait on Claude (or whichever model is chosen).
final class KumoroRealtimeEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Stats {
        var frames = 0
        var processedMs: Double = 0
        var maxProcessMs: Double = 0
        /// From the frame being shown on screen to the skill's decision.
        var latencyMs: Double = 0
        var latencySamples = 0
        var reads = 0
        var readMs: Double = 0
        var presses = 0
        var staleFrames = 0
        var inputLatencyMs = 0.0
        var inputSamples = 0
        var started: TimeInterval = 0
        var ended: TimeInterval = 0

        var line: String {
            let secs = max(0.001, ended - started)
            return String(format: "%d frames in %.1f s (%.0f fps), frame %.1f ms avg / %.1f max, screen→decision %.0f ms, %d reads %.0f ms avg, %d presses, %d stale frames, frame→key %@ ms avg",
                          frames, secs, Double(frames) / secs, processedMs / Double(max(1, frames)), maxProcessMs,
                          latencyMs / Double(max(1, latencySamples)), reads, readMs / Double(max(1, reads)), presses, staleFrames,
                          inputSamples > 0 ? String(format: "%.1f", inputLatencyMs / Double(inputSamples)) : "n/a")
        }
    }

    let skill: KumoroRealtimeSkill
    let keys: KumoroKeyScheduler
    /// Checked on the main thread just before dispatch, never while holding the engine lock.
    var inputBlock: (@MainActor () -> String?)?
    /// Checks a click's screen point (in global points) before it's posted; a reason refuses that click only.
    var clickGuard: (@MainActor (CGPoint) -> String?)?
    private(set) var clicks = 0
    private(set) var refusedClicks = 0
    private var displayOrigin = CGPoint.zero
    private var area = CGRect.zero
    /// Where the playfield is now (display points), polled a few times a second. A page can reflow
    /// (ads load, the user scrolls) or the window can move during a round: the capture follows it.
    var regionTracker: (@MainActor () -> CGRect?)?
    private var config: SCStreamConfiguration?
    private(set) var moves = 0
    private let queue = DispatchQueue(label: "kumoro.realtime.frames", qos: .userInteractive)
    private let readQueue = DispatchQueue(label: "kumoro.realtime.read", qos: .userInitiated)
    private let lock = NSLock()
    private var stream: SCStream?
    private var reading = false
    private var lastFocusCheck = -Double.infinity
    private var lastInput: TimeInterval?
    private var lastFrame: TimeInterval?
    private var lastMenuScan = -Double.infinity
    var inputCount: Int { lock.withLock { stats.presses } }
    private var finished: CheckedContinuation<String, Never>?
    enum Outcome { case finished, unmatched, failure }
    private(set) var outcome: Outcome = .finished
    private var result: String?
    private(set) var stats = Stats()

    init(skill: KumoroRealtimeSkill, keys: KumoroKeyScheduler = KumoroKeyScheduler()) {
        self.skill = skill
        self.keys = keys
    }

    /// Plays until the skill finishes, `stop()` is called, or capture fails; returns why it ended.
    func run(display: SCDisplay, region: CGRect, filter: SCContentFilter, fps: Int = 60) async -> String {
        let config = SCStreamConfiguration()
        config.sourceRect = region
        // One pixel per point: the game reads fine (measured on smaller frames), frames scan in ~1 ms and text
        // reads in ~20 ms instead of 4 ms and ~80 ms at Retina size.
        let scale = 1.0
        config.width = Int(region.width * scale)
        config.height = Int(region.height * scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 4
        config.showsCursor = false
        let s = SCStream(filter: filter, configuration: config, delegate: self)
        self.config = config
        lock.withLock { displayOrigin = display.frame.origin; area = region }
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            lock.withLock { stream = s; stats.started = ProcessInfo.processInfo.systemUptime }
            try await s.startCapture()
        } catch {
            let reason = "Couldn't capture the window: \(error.localizedDescription)"
            end(reason, .failure)
            return reason
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        let follow = Task { @MainActor [weak self] in
            var current = region
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let tracker = self.regionTracker, let next = tracker(),
                      abs(next.width - current.width) < 2, abs(next.height - current.height) < 2,
                      abs(next.minX - current.minX) >= 2 || abs(next.minY - current.minY) >= 2,
                      let config = self.config else { continue }
                config.sourceRect = next
                do { try await s.updateConfiguration(config) } catch { continue }
                current = next
                self.lock.withLock { self.area = next }
                self.moves += 1
                Log.app.notice("kumoro realtime: playfield moved by \(Int(next.minX - region.minX)), \(Int(next.minY - region.minY))")
            }
        }
        defer { follow.cancel() }
        let why = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            let done = lock.withLock { () -> String? in
                if let result { return result }
                finished = c
                return nil
            }
            if let done { c.resume(returning: done) }
        }
        timer.cancel()
        try? await s.stopCapture()
        queue.sync {}  // Drain the final frame before the session reads the skill summary.
        lock.withLock { stats.ended = ProcessInfo.processInfo.systemUptime }
        return why
    }

    func stop(_ why: String = "Stopped.") { end(why) }

    /// A plain left click at a global point, tagged as Kumoro's own input.
    static func postClick(_ point: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { continue }
            e.setIntegerValueField(.eventSourceUserData, value: ScreenDriver.eventTag)
            e.post(tap: .cghidEventTap)
        }
        KumoroWire.add("click", ["x": point.x, "y": point.y, "by": "live loop"])
    }

    var statsLine: String { lock.withLock { stats.line } }

    private func end(_ why: String, _ status: Outcome = .finished) {
        let c = lock.withLock { () -> CheckedContinuation<String, Never>? in
            guard result == nil else { return nil }
            outcome = status
            result = why
            defer { finished = nil }
            return finished
        }
        keys.releaseAll()
        c?.resume(returning: why)
    }

    // MARK: frames

    func stream(_ stream: SCStream, didStopWithError error: Error) { end("Capture stopped: \(error.localizedDescription)", .failure) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer, lock.withLock({ result == nil }) else { return }
        let shownAt = (info[.displayTime] as? UInt64).map(Self.seconds)
        let t0 = ProcessInfo.processInfo.systemUptime
        // Skip a backlog rather than playing through outdated positions.
        if let shownAt, t0 - shownAt > 0.080 {
            lock.withLock { stats.staleFrames += 1 }
            keys.steer(nil)
            return
        }
        lastFrame = t0
        var readRequest: (CGImage, CGRect)?
        let actions = KumoroFrame.reading(buffer) { frame -> [KumoroRealtimeAction] in
            let actions = skill.process(frame, now: t0)
            if KumoroWire.shared.enabled {
                var shot: String?
                if t0 - lastSnapshot >= 1, let img = frame.crop(x0: 0, x1: 1, y0: 0, y1: 1) {
                    lastSnapshot = t0
                    snapshots += 1
                    shot = String(format: "frame-%03d.jpg", snapshots)
                    KumoroWire.save(img, as: shot!)
                }
                var row: [String: Any] = ["actions": actions.map { String(describing: $0) },
                                          "age_ms": shownAt.map { Int((t0 - $0) * 1000) } ?? -1, "size": [frame.width, frame.height]]
                if let tr = skill.trace { row["seen"] = tr }
                if let shot { row["snapshot"] = shot }
                KumoroWire.add("frame", row)
            }
            if skill is KumoroGameScene, t0 - lastMenuScan >= 0.5, !lock.withLock({ reading }) {
                lastMenuScan = t0
                let middle = CGRect(x: 0.15, y: 0.18, width: 0.7, height: 0.64)
                if let img = frame.crop(x0: middle.minX, x1: middle.maxX, y0: middle.minY, y1: middle.maxY) {
                    readRequest = (img, middle)
                }
            }
            for case .read(let r) in actions where readRequest == nil {
                if let img = frame.crop(x0: r.minX, x1: r.maxX, y0: r.minY, y1: r.maxY) { readRequest = (img, r) }
            }
            return actions
        } ?? []
        let t1 = ProcessInfo.processInfo.systemUptime
        dispatch(actions, shownAt: shownAt)
        lock.withLock {
            stats.frames += 1
            let ms = (t1 - t0) * 1000
            stats.processedMs += ms
            stats.maxProcessMs = max(stats.maxProcessMs, ms)
            if let shownAt, t1 > shownAt, t1 - shownAt < 1 {
                stats.latencyMs += (t1 - shownAt) * 1000
                stats.latencySamples += 1
            }
        }
        if let (image, region) = readRequest { read(image, region: region, capturedAt: t0) }
    }

    private func poll() {
        guard lock.withLock({ result == nil }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let start = lock.withLock { stats.started }
        let waitingForRunner = skill is KumoroTypingRunner && lastInput == nil
        if now - (lastFrame ?? start) > (waitingForRunner ? 15 : 5) {
            end("The window stopped updating. " + KumoroGameFocus.refocus, .failure)
            return
        }
        if !(skill is KumoroTypingRunner), !(skill is KumoroGameRules), now - (lastInput ?? start) > (lastInput == nil ? (skill is KumoroTypingPassage ? 2.5 : 4) : 8) {
            end("No matching targets.", lastInput == nil ? .unmatched : .finished)
            return
        }
        if now - lastFocusCheck >= (keys.hasHeldKeys ? 0.1 : 0.45), !checkFocus() { return }
        dispatch(skill.tick(now: now))
    }

    private func checkFocus() -> Bool {
        lastFocusCheck = ProcessInfo.processInfo.systemUptime
        guard let inputBlock else { return true }
        if let reason = DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { inputBlock() } }) {
            end(reason, .failure)
            return false
        }
        return true
    }

    /// Called only on the frame queue. A denied key ends the round before any
    /// success counter changes or a later action in the same frame can run.
    private var lastSnapshot = -Double.infinity
    private var snapshots = 0

    func dispatch(_ actions: [KumoroRealtimeAction], shownAt: TimeInterval? = nil) {
        func sent(_ key: Character) {
            let now = ProcessInfo.processInfo.systemUptime
            stats.presses += 1
            skill.didPress(key)
            lastInput = now
            if let shownAt, now >= shownAt {
                stats.inputSamples += 1
                stats.inputLatencyMs += (now - shownAt) * 1000
            }
        }
        for action in actions {
            switch action {
            case .steer(nil):
                keys.steer(nil)
            case .steer(let key?), .press(let key, _):
                // Continuing a direction generates no new key event. The poll
                // timer still checks focus while a direction is held.
                let t = ProcessInfo.processInfo.systemUptime
                if case .steer = action, t - lastFocusCheck < 0.1, t - (shownAt ?? t) <= 0.080,
                   lock.withLock({ result == nil && keys.renewIfHeld(key) }) {
                    lastInput = t
                    continue
                }
                guard checkFocus() else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if let shownAt, now - shownAt > 0.080 {
                    keys.steer(nil)
                    lock.withLock { stats.staleFrames += 1 }
                    return
                }
                lock.withLock {
                    guard result == nil else { return }
                    if case .press(_, let hold) = action {
                        if keys.press(key, hold: hold) { sent(key) }
                    } else {
                        if keys.steer(key) { sent(key) }
                        lastInput = now
                    }
                }
            case .keep(let key, let hold):
                guard checkFocus() else { return }
                lock.withLock {
                    guard result == nil else { return }
                    if keys.keep(key, for: hold) { sent(key) } else { lastInput = ProcessInfo.processInfo.systemUptime }
                }
            case .release(let key):
                keys.release(key)
            case .click(let p):
                guard checkFocus(), lock.withLock({ result == nil }) else { return }
                let point = lock.withLock { () -> CGPoint in
                    CGPoint(x: displayOrigin.x + area.minX + min(1, max(0, p.x)) * area.width,
                            y: displayOrigin.y + area.minY + min(1, max(0, p.y)) * area.height)
                }
                if let clickGuard, DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { clickGuard(point) } }) != nil {
                    lock.withLock { refusedClicks += 1 }
                    continue
                }
                Self.postClick(point)
                lock.withLock { clicks += 1; lastInput = ProcessInfo.processInfo.systemUptime }
            case .finish(let why):
                end(why)
                return
            case .read:
                break
            }
        }
    }

    /// Text recognition (accurate: the fast one garbles the game's lettering) on its own queue, one at a time.
    private func read(_ image: CGImage, region: CGRect, capturedAt: TimeInterval) {
        guard lock.withLock({ () -> Bool in if reading { return false }; reading = true; return true }) else { return }
        readQueue.async { [weak self] in
            guard let self else { return }
            let t = ProcessInfo.processInfo.systemUptime
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            let lines = (request.results ?? []).compactMap { o -> (String, CGRect)? in
                guard let s = o.topCandidates(1).first?.string else { return nil }
                let b = o.boundingBox
                return (s, CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height))
            }
            let done = ProcessInfo.processInfo.systemUptime
            KumoroWire.add("text_read", ["region": [region.minX, region.minY, region.width, region.height],
                                          "lines": lines.map { $0.0 }, "ms": Int((done - t) * 1000)])
            self.queue.async {
                guard self.lock.withLock({ self.result == nil }) else { return }
                // The letter belongs to the captured frame, not to the time Vision finished.
                if done - capturedAt < self.skill.readTolerance {
                    if self.skill is KumoroGameScene, lines.contains(where: { KumoroGameText.isRoundEnd($0.0) }) {
                        self.end("Round paused or finished. Check the result.")
                    }
                    self.skill.read(lines.map { (text: $0.0, box: $0.1) }, in: region, now: capturedAt)
                }
                self.lock.withLock {
                    self.reading = false
                    self.stats.reads += 1
                    self.stats.readMs += (done - t) * 1000
                }
            }
        }
    }

    private static let timebase: mach_timebase_info_data_t = { var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); return tb }()
    private static func seconds(_ machTime: UInt64) -> TimeInterval {
        Double(machTime) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }
}

/// Finds a game on screen by the text it shows, and the area around it to capture.
enum KumoroGameFinder {
    struct Found {
        var display: SCDisplay
        var region: CGRect      // display points
        var filter: SCContentFilter
    }

    /// Vision's line height varies with the letter and background. Anchor to the whole
    /// prompt's width and midpoint, measured in a 16:9 playfield, instead.
    static func playfield(prompt: CGRect, display: CGRect) -> CGRect? {
        let width = prompt.width / 0.175
        let height = width * 9 / 16
        guard width > 100, (0.035...0.085).contains(prompt.height / height) else { return nil }
        let region = CGRect(x: prompt.minX - 0.466 * width, y: prompt.midY - 0.315 * height,
                            width: width, height: height)
        // Preserve relative coordinates when the browser only clips a margin.
        guard width <= display.width * 1.06, height <= display.height * 1.06,
              display.contains(CGPoint(x: region.midX, y: region.minY + height * 0.7)) else { return nil }
        let w = min(display.width, width), h = min(display.height, height)
        return CGRect(x: max(display.minX, min(display.maxX - w, region.minX)),
                      y: max(display.minY, min(display.maxY - h, region.minY)), width: w, height: h)
    }

    /// For the runner, whose layout is measured in a 16:9 canvas: the focused embedded frame's canvas
    /// when it is the same playfield as the visual match (mostly overlapping, similar size).
    static func refined(_ field: CGRect, selected: KumoroGamePlan.Kind, frame: CGRect?, visible: CGRect) -> CGRect? {
        guard selected == .typingRunner, let frame, let canvas = embeddedCanvas(frame, in: visible) else { return nil }
        let overlap = canvas.intersection(field)
        guard !overlap.isNull, overlap.width * overlap.height >= 0.8 * canvas.width * canvas.height,
              abs(canvas.width - field.width) <= canvas.width * 0.1 else { return nil }
        return canvas
    }

    /// The selected foreground window is the only source for detection and gameplay.
    /// All rects below are in global Quartz points until converted to display-local points.
    static func find(target: KumoroKeyboardTarget, kind: KumoroGamePlan.Kind, area: CGRect?, focus: KumoroGameFocus,
                     allowed: @escaping @MainActor () -> Bool) async throws -> (Found, KumoroGamePlan.Kind)? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == target.window && $0.owningApplication?.processID == target.pid }),
              let display = content.displays.max(by: { a, b in
                  let ia = a.frame.intersection(window.frame)
                  let ib = b.frame.intersection(window.frame)
                  let areaA = ia.isNull ? 0 : ia.width * ia.height
                  let areaB = ib.isNull ? 0 : ib.width * ib.height
                  return areaA < areaB
              }),
              !display.frame.intersection(window.frame).isNull else { throw CaptureError.windowGone }
        let visible = window.frame.intersection(display.frame)
        let bounds = area ?? visible
        guard !bounds.isNull, bounds.width >= 32, bounds.height >= 24,
              visible.insetBy(dx: -2, dy: -2).contains(bounds) else {
            if area != nil { return nil }
            throw CaptureError.failed("The front window is too small. Bring the window forward.")
        }
        let filter = SCContentFilter(display: display, including: [window])
        func found(_ r: CGRect) -> Found {
            Found(display: display, region: r.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY), filter: filter)
        }
        // Typing and watched plans look at the focused page or embedded game frame, not the rest of the window.
        let page = kind == .maneuver || kind == .rules ? focus.webBounds ?? focus.pageBounds : focus.webBounds
        if kind == .passage || kind == .maneuver || kind == .rules, area == nil, let frame = page?.intersection(bounds), !frame.isNull,
           frame.width >= 160, frame.height >= 100 { return (found(frame), kind) }
        if kind != .auto && kind != .typingRunner { return (found(bounds), kind) }
        // The focused embedded frame (an iframe holding the game) is where to look, whatever the game is.
        if kind == .typingRunner, let frame = focus.webBounds, let canvas = embeddedCanvas(frame, in: bounds) {
            Log.app.notice("kumoro realtime: focused embedded canvas, \(Int(canvas.width)) x \(Int(canvas.height))")
            return (found(canvas), .typingRunner)
        }
        let scan = area == nil ? (focus.webBounds.map { $0.intersection(bounds) }.flatMap {
            !$0.isNull && $0.width >= 160 && $0.height >= 100 ? $0 : nil } ?? bounds) : bounds
        let config = SCStreamConfiguration()
        config.sourceRect = found(scan).region
        config.width = Int(scan.width * 2)
        config.height = Int(scan.height * 2)
        config.showsCursor = false
        var attempts = 0
        let detection = try await acquire(sample: {
            let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let text = try lines(in: shot, bounds: scan)
            attempts += 1
            if attempts == 1 {
                Log.app.notice("kumoro realtime: scanning \(shot.width) x \(shot.height), \(text.count) lines, embedded width \(Int(focus.webBounds?.width ?? 0))")
            }
            return detect(shot, lines: text, bounds: scan, kind: kind)
        }, pause: { try await Task.sleep(for: .milliseconds(180)) }, allowed: { await allowed() })
        switch detection {
        case .ready(let field, let selected):
            Log.app.notice("kumoro realtime: visual match \(Int(field.width)) x \(Int(field.height)) after \(attempts) scans")
            // The focused frame's exact canvas beats a pixel estimate of the same playfield: a few
            // percent of error is enough to lose the floor once the camera moves.
            if let canvas = refined(field, selected: selected, frame: focus.webBounds, visible: bounds) {
                Log.app.notice("kumoro realtime: using focused frame canvas \(Int(canvas.width)) x \(Int(canvas.height))")
                return (found(canvas), selected)
            }
            return (found(field), selected)
        case .unknown: return nil
        case .loading: throw CaptureError.failed("Still waiting for something to react to. Bring it into view.")
        }
    }
}
