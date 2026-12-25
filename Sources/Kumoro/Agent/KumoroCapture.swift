import AppKit
import ScreenCaptureKit
import VideoToolbox

/// What the session shares: the whole display ("This computer") or one window.
enum KumoroScope: Equatable {
    case display(CGDirectDisplayID)
    case window(CGWindowID, app: String, title: String)

    var title: String {
        switch self {
        case .display: "This computer"
        case .window(_, let app, let title): title.isEmpty ? app : "\(app) — \(title)"
        }
    }
}

/// The area a picture covers, in global Quartz points (top-left origin of the primary display).
struct KumoroViewport: Equatable {
    var frame: CGRect
    var pictureSize: CGSize

    /// A point in picture pixels → global Quartz point.
    func global(_ p: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + p.x * frame.width / max(1, pictureSize.width),
                y: frame.minY + p.y * frame.height / max(1, pictureSize.height))
    }

    /// A rect normalized to the picture → global Quartz rect.
    func global(normalized r: CGRect) -> CGRect {
        CGRect(x: frame.minX + r.minX * frame.width, y: frame.minY + r.minY * frame.height,
               width: r.width * frame.width, height: r.height * frame.height)
    }
}

extension KumoroCapture {
    /// The modification date of the file shown in the app's focused window, if it shows one.
    nonisolated static func documentSaved(pid: pid_t) -> Date? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success,
              let w, CFGetTypeID(w) == AXUIElementGetTypeID(),
              let doc = ScreenControls.str(w as! AXUIElement, kAXDocumentAttribute), let url = URL(string: doc), url.isFileURL
        else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

/// One look at the screen for a planner turn.
struct KumoroLook {
    struct Element: Equatable {
        var id: String          // "e12"
        var text: String        // "[button] Send" or recognized text
        var rect: CGRect        // normalized to the picture, top-left origin
        var role: String        // "button", "secure text field", "" for text
        /// The control's Accessibility element, when it was read from Accessibility.
        var handle: AXHandle? = nil
    }
    var viewport: KumoroViewport
    var elements: [Element]
    var jpeg: Data?
    var cleanFrame: CGImage?
    var imagePaste: KumoroImagePaste?
    var requestedNotesPaste = false
    var app: String
    var window: String
    var url: String?
    var keyboardTarget: KumoroKeyboardTarget? = nil
    var layoutLight: [UInt8] = []
    /// The app, focused window and moment this reading was taken. Input planned from it is checked against it.
    var anchor: KumoroAnchor? = nil
    /// When the front window's document file was last written (metadata only, never its contents).
    var documentSaved: Date? = nil

    var ids: Set<String> { Set(elements.map(\.id)) }

    func element(_ id: String) -> Element? { elements.first { $0.id == id } }

    /// The element's center in picture pixels.
    func center(_ e: Element) -> CGPoint {
        CGPoint(x: e.rect.midX * viewport.pictureSize.width, y: e.rect.midY * viewport.pictureSize.height)
    }

    /// The smallest element under a picture point (to know what a coordinate click hits).
    func element(at p: CGPoint) -> Element? {
        let n = CGPoint(x: p.x / max(1, viewport.pictureSize.width), y: p.y / max(1, viewport.pictureSize.height))
        return elements.filter { $0.rect.insetBy(dx: -0.004, dy: -0.004).contains(n) }
            .min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
    }

    /// The screen as text for the planner.
    func describe(limit: Int = 160) -> String {
        let w = viewport.pictureSize.width, h = viewport.pictureSize.height
        var lines = ["App: \(app). Window: \(window.isEmpty ? "(untitled)" : window)." + (url.map { " URL: \($0)" } ?? ""),
                     "Picture \(Int(w))×\(Int(h)) px, origin top-left. Elements (id, text or [control], center x,y):"]
        for e in elements.prefix(limit) {
            lines.append("\(e.id) \(e.text) @ \(Int(e.rect.midX * w)),\(Int(e.rect.midY * h))")
        }
        if elements.count > limit { lines.append("…\(elements.count - limit) more not listed.") }
        if elements.isEmpty { lines.append("(nothing readable)") }
        return lines.joined(separator: "\n")
    }
}

/// Live capture for the session: one ScreenCaptureKit stream at up to 24 fps feeding `KumoroMemory`,
/// private apps filtered out of every frame (Citrix and the user's exclusions), our own windows never included.
/// Frames are dropped, never queued, while the previous one is still being read.
@MainActor
final class KumoroCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var generation = 0
    private var activeScope: KumoroScope?
    var controlGoal: String?
    var forcePicture = false
    /// The first look at a request: identical buttons it could mean are worth a picture right away.
    var firstLook = false
    /// Read by every look, advanced only by the session when it shows a list to the model.
    var numbering = KumoroNumbering()
    private var allowedPIDs = Set<pid_t>()
    private var policy = Set<String>()
    private var memoryEpoch = 0
    private var latest: KumoroFeedFrame?
    private var notBefore = -Double.infinity
    private(set) var reused = 0
    private(set) var snapshots = 0
    private var activation: NSObjectProtocol?
    private var refreshing = false
    private(set) var frames = 0

    private var prepared: (at: TimeInterval, task: Task<[ScreenElement], Never>)?

    /// Overlap OCR with settling. Never reuse control handles or text from a different frame.
    func prepareText() {
        guard let frame = latest, prepared?.at != frame.at, !ScreenPrivacy.paused,
              frame.usable(frame.scope, pid: ScreenContextService.shared.lastExternalApp?.processIdentifier,
                           exclusions: ScreenPrivacy.exclusions, after: notBefore,
                           now: ProcessInfo.processInfo.systemUptime) else { return }
        prepared?.task.cancel()
        prepared = (frame.at, Task { [memory] in
            if let text = await memory.elements(at: frame.at) { return text }
            guard !Task.isCancelled else { return [] }
            return await ScreenGuide.elements(from: frame.image)
        })
    }

    func invalidate() {
        prepared?.task.cancel()
        prepared = nil
        latest = nil
        notBefore = ProcessInfo.processInfo.systemUptime
    }

    /// The display as it looks now, for choosing where to write on it. Nil when the live view can't be used.
    var surface: (frame: CGRect, image: CGImage)? {
        guard running, !ScreenPrivacy.paused, let latest, latest.exclusions == ScreenPrivacy.exclusions,
              latest.pid == ScreenContextService.shared.lastExternalApp?.processIdentifier,
              case .display(let id) = latest.scope else { return nil }
        return (CGDisplayBounds(id), latest.image)
    }
    let memory: KumoroMemory
    /// A few seconds of small frames for stitched motion views. Memory only; cleared on stop.
    nonisolated let ring = KumoroFrameRing()
    private let busy = BusyFlag()
    var onStopped: ((String) -> Void)?
    private(set) var running = false

    init(memory: KumoroMemory) { self.memory = memory }

    final class BusyFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        private var count = 0
        var dropped: Int { lock.withLock { count } }
        func tryBegin() -> Bool { lock.withLock { if value { count += 1; return false }; value = true; return true } }
        func end() { lock.withLock { value = false } }
    }

    var droppedFrames: Int { busy.dropped }

    func start(_ scope: KumoroScope, fps: Int = 24) async throws {
        stop()
        let token = generation
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard token == generation else { return }
        let epoch = await memory.epoch
        guard generation == token else { return }
        guard !ScreenPrivacy.paused else { throw CaptureError.failed(ScreenPrivacy.notice) }
        memoryEpoch = epoch
        activeScope = scope
        policy = ScreenPrivacy.exclusions
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        switch scope {
        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.noDisplay }
            filter = try ScreenPrivacy.displayFilter(display, content: content)
            allowedPIDs = Set(content.applications.filter { ScreenPrivacy.permitted($0, extra: policy) }.map(\.processID))
            (config.width, config.height) = Self.streamSize(width: display.width, height: display.height)
        case .window(let id, _, _):
            guard let w = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowGone }
            guard ScreenPrivacy.permitted(w.owningApplication, extra: ScreenPrivacy.exclusions) else { throw CaptureError.failed(ScreenPrivacy.notice) }
            filter = SCContentFilter(desktopIndependentWindow: w)
            guard let owner = w.owningApplication else { throw CaptureError.windowGone }
            allowedPIDs = [owner.processID]
            (config.width, config.height) = Self.streamSize(width: Int(w.frame.width), height: Int(w.frame.height))
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 3
        config.showsCursor = false
        let s = SCStream(filter: filter, configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "kumoro.capture"))
        stream = s
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidate()
                self?.refreshFilterIfNeeded()
            }
        }
        do { try await s.startCapture() }
        catch { if token == generation { stop() }; throw error }
        if token != generation { try? await s.stopCapture(); return }
        running = true
        // Change checks need global coordinates; a shared display has them, a shared window moves.
        if case .display(let id) = scope, let display = content.displays.first(where: { $0.displayID == id }) {
            KumoroPixelWatch.shared.start(area: display.frame)
        }
    }

    /// The display filter includes only apps present when it was created.
    /// Refresh it for a newly launched foreground app, retaining all exclusions.
    private func refreshFilterIfNeeded() {
        guard !refreshing, let stream, case .display(let id) = activeScope,
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              !allowedPIDs.contains(app.processIdentifier), !ScreenPrivacy.blocked(app) else { return }
        refreshing = true
        Task { [weak self] in
            guard let self else { return }
            defer { if self.stream === stream { self.refreshing = false } }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  self.stream === stream, self.policy == ScreenPrivacy.exclusions, !ScreenPrivacy.paused,
                  let display = content.displays.first(where: { $0.displayID == id }),
                  let filter = try? ScreenPrivacy.displayFilter(display, content: content) else { return }
            do { try await stream.updateContentFilter(filter) } catch { return }
            guard self.stream === stream else { return }
            self.allowedPIDs = Set(content.applications.filter { ScreenPrivacy.permitted($0, extra: self.policy) }.map(\.processID))
            self.invalidate()
        }
    }

    func stop() {
        generation &+= 1
        running = false
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        invalidate()
        activeScope = nil
        allowedPIDs = []
        ring.clear()
        KumoroPixelWatch.shared.stop()
        frames = 0
        refreshing = false
        reused = 0
        snapshots = 0
        let s = stream
        stream = nil
        if let s { Task { try? await s.stopCapture() } }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard stream === self.stream else { return }
            self.stop()
            self.onStopped?(error.localizedDescription)
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return }
        let hostTime = (info[.displayTime] as? UInt64).map { CMClockMakeHostTimeFromSystemUnits($0) }
            ?? sample.presentationTimeStamp
        let t = ProcessInfo.processInfo.systemUptime - (CMClockGetTime(CMClockGetHostTimeClock()) - hostTime).seconds
        guard t.isFinite else { return }
        // Every frame, even when the main thread is behind: change checks want the first frame after an action.
        if KumoroPixelWatch.shared.active, let grid = KumoroPixelWatch.grid(buffer, at: t) { KumoroPixelWatch.shared.add(grid) }
        guard busy.tryBegin() else { return }
        var surfaceImage: CGImage?
        // That image still points at the stream's own buffer (a pool of `queueDepth`). Copy it out at once, or
        // remembered keyframes would hold every buffer and the stream would stop delivering frames.
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &surfaceImage) == noErr,
              let surfaceImage, let image = Self.detach(surfaceImage, maxSide: 1920) else { busy.end(); return }
        let small = ring.wants(t) ? Self.detach(image, maxSide: KumoroFrameRing.maxSide) : nil
        Task { @MainActor [weak self, busy] in
            defer { busy.end() }
            guard let self, stream === self.stream, let scope = self.activeScope else { return }
            guard !ScreenPrivacy.paused, self.policy == ScreenPrivacy.exclusions else {
                self.stop()
                self.onStopped?(ScreenPrivacy.notice)
                return
            }
            let app: String?
            switch scope {
            case .display:
                guard let front = ScreenContextService.shared.lastExternalApp, self.allowedPIDs.contains(front.processIdentifier) else {
                    self.refreshFilterIfNeeded()
                    return
                }
                app = front.localizedName
            case .window(_, let owner, _): app = owner
            }
            self.frames += 1
            if let pid = ScreenContextService.shared.lastExternalApp?.processIdentifier, self.allowedPIDs.contains(pid),
               t > self.notBefore {
                self.latest = KumoroFeedFrame(image: image, at: t, scope: scope, pid: pid, exclusions: self.policy)
                if let small { self.ring.add(small, at: t) }
            }
            await self.memory.ingest(image, at: t, epoch: self.memoryEpoch, app: app)
        }
    }

    /// Bound both landscape and portrait surfaces before copying them off the stream.
    nonisolated static func streamSize(width: Int, height: Int) -> (Int, Int) {
        let scale = min(2, 1920.0 / Double(max(1, width, height)))
        return (max(1, Int(Double(width)*scale)), max(1, Int(Double(height)*scale)))
    }

    /// An independent copy (own memory), scaled so the longer side is at most `maxSide`.
    nonisolated static func detach(_ image: CGImage, maxSide: Int) -> CGImage? {
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        // Same colour space as the source: no colour conversion, just a copy and a scale.
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: one look

    /// A still of the scope with every readable element, for one planner turn. Never captures a private app.
    func look(_ scope: KumoroScope, picture: Bool) async throws -> KumoroLook {
        guard !ScreenPrivacy.paused else { throw CaptureError.failed(ScreenPrivacy.notice) }
        let front = ScreenContextService.shared.lastExternalApp
        let pid = front?.processIdentifier
        let exclusions = ScreenPrivacy.exclusions
        let token = generation, numbering = numbering
        // A shared window that isn't in front gets no anchor: clicks bring it forward first.
        let anchor = KumoroAnchor.current().flatMap { a -> KumoroAnchor? in
            if case .window(let wid, _, _) = scope, a.window != wid { return nil }
            return a
        }
        var frame = latest
        if frame?.usable(scope, pid: pid, exclusions: exclusions, after: notBefore,
                         now: ProcessInfo.processInfo.systemUptime) != true { frame = nil }
        let text = frame.flatMap { $0.at == prepared?.at ? prepared?.task : nil }
        let crop: CGRect?
        if case .display = scope, controlGoal != nil, let anchor, anchor.pid == pid, anchor.window != nil {
            crop = KumoroWindowPick.focusedFrame(anchor.pid)?.frame
        } else if case .display = scope, controlGoal != nil, let pid {
            // No anchor yet (first look, or just after a switch): the front app's focused window, so the model
            // still gets a picture when it needs one, never the whole display.
            crop = KumoroWindowPick.focusedFrame(pid)?.frame
        } else { crop = nil }
        let result = try await Self.read(scope, picture: picture, front: front, frame: frame, memory: memory,
                                         prepared: text, crop: crop, goal: controlGoal, forcePicture: forcePicture, firstLook: firstLook,
                                         numbering: numbering)
        try Task.checkCancellation()
        guard !ScreenPrivacy.paused, exclusions == ScreenPrivacy.exclusions else {
            throw CaptureError.failed(ScreenPrivacy.notice)
        }
        guard generation == token, frame.map({ $0.at > notBefore }) ?? true else {
            throw CaptureError.changed("The shared screen changed during the screen read.")
        }
        if case .display = scope, pid != ScreenContextService.shared.lastExternalApp?.processIdentifier {
            throw CaptureError.changed("The active app changed during the screen read.")
        }
        if let anchor, let reason = anchor.drift(to: KumoroAnchor.current(), strict: false) {
            throw CaptureError.changed(reason)
        }
        if frame == nil { snapshots += 1 } else { reused += 1 }
        var stamped = result
        stamped.anchor = anchor
        if let anchor { stamped.documentSaved = Self.documentSaved(pid: anchor.pid) }
        // Single-window capture supplies OCR only. Add just the front window's visible AX controls.
        if case .window = scope, let anchor, let screen = NSScreen.screens.first(where: {
            guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayBounds(id).contains(CGPoint(x: result.viewport.frame.midX, y: result.viewport.frame.midY))
        }) {
            let bounds = result.viewport.frame
            let controls = await ScreenControls.read(on: screen).compactMap { control -> ScreenControl? in
                guard let h = control.handle, h.pid == anchor.pid, bounds.contains(h.frame) else { return nil }
                var c = control
                c.rect = CGRect(x: (h.frame.minX - bounds.minX) / bounds.width, y: (h.frame.minY - bounds.minY) / bounds.height,
                                width: h.frame.width / bounds.width, height: h.frame.height / bounds.height)
                return c
            }
            guard generation == token, !ScreenPrivacy.paused, anchor.drift(to: KumoroAnchor.current(), strict: true) == nil else {
                throw CaptureError.changed("Window changed.")
            }
            if !controls.isEmpty {
                let text = result.elements.map { ScreenElement(id: 0, text: $0.text, rect: $0.rect) }
                let merged = numbering.number(ScreenControls.merge(text, controls), in: result.viewport, app: result.app)
                stamped.elements = merged.map { e in
                    KumoroLook.Element(id: "e\(e.id)", text: e.text, rect: e.rect,
                                        role: e.handle == nil ? "" : String(e.text.dropFirst().prefix { $0 != "]" }), handle: e.handle)
                }
                // The picture was marked before the controls joined the list: mark it again so its numbers agree.
                if result.jpeg != nil, let image = result.cleanFrame {
                    stamped.jpeg = ScreenDriver.marked(image, elements: merged, size: result.viewport.pictureSize, jpegQuality: 0.6)
                }
            }
        }
        if let anchor, case .display = scope, stamped.window.isEmpty { stamped.window = anchor.title }
        return stamped
    }

    private static func read(_ scope: KumoroScope, picture: Bool, front: NSRunningApplication?,
                             frame: KumoroFeedFrame?, memory: KumoroMemory, prepared: Task<[ScreenElement], Never>?,
                             crop: CGRect?, goal: String?, forcePicture: Bool, firstLook: Bool,
                             numbering: KumoroNumbering) async throws -> KumoroLook {
        let appName = front?.localizedName ?? ""
        let t0 = ProcessInfo.processInfo.systemUptime
        func ms(_ a: Double, _ b: Double) -> Int { Int(((b - a) * 1000).rounded()) }
        switch scope {
        case .display(let id):
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let fallbackScreen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id }) ?? NSScreen.main
            guard let fallbackScreen else { throw CaptureError.noDisplay }
            let targetScreen = crop.map { KumoroViewport.screen(for: $0, in: NSScreen.screens, primaryHeight: primaryHeight, fallback: fallbackScreen) } ?? fallbackScreen
            let targetID = (targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? id
            // Only reuse a streamed frame when the focused window is on the same display that SCStream is capturing.
            let reusableFrame = targetID == id ? frame : nil
            let screen = targetScreen
            let image: CGImage
            if let reusableFrame { image = reusableFrame.image }
            else { image = try await ScreenContextService.shared.captureDisplay(screen) }
            let t1 = ProcessInfo.processInfo.systemUptime
            let raw: [ScreenElement]
            let source = (targetID == id && prepared != nil) ? "prepared" : reusableFrame != nil ? "memory" : "fresh"
            if targetID == id, let prepared {
                let controls = await ScreenControls.read(on: screen)
                raw = await ScreenControls.merge(prepared.value, controls)
            } else if let reusableFrame, let text = await memory.elements(at: reusableFrame.at) {
                raw = ScreenControls.merge(text, await ScreenControls.read(on: screen))
            } else { raw = await ScreenControls.readWithText(image, on: screen) }
            let t2 = ProcessInfo.processInfo.systemUptime
            defer {
                let t3 = ProcessInfo.processInfo.systemUptime
                Log.app.notice("kumoro look: frame \(reusableFrame == nil ? "captured" : "reused", privacy: .public) \(ms(t0, t1)) ms, elements \(raw.count) (\(source, privacy: .public)) \(ms(t1, t2)) ms, picture+rest \(ms(t2, t3)) ms")
            }
            let s = min(1, ScreenDriver.maxSide / CGFloat(max(image.width, image.height)))
            let size = CGSize(width: (CGFloat(image.width) * s).rounded(), height: (CGFloat(image.height) * s).rounded())
            let f = screen.frame
            let viewport = KumoroViewport(frame: CGRect(x: f.minX, y: (primaryHeight > 0 ? primaryHeight : f.height) - f.maxY, width: f.width, height: f.height), pictureSize: size)
            if let crop, let region = KumoroViewport.crop(crop, in: viewport.frame, pixels: CGSize(width: image.width, height: image.height)),
               let cropped = image.cropping(to: region.pixels) {
                let controls = region.viewport.remap(raw, from: viewport.frame)
                return make(image: cropped, raw: controls, viewport: region.viewport,
                            picture: picture && (forcePicture || needsPicture(goal, controls) || (firstLook && ambiguous(goal, controls))), app: appName, window: frontWindowTitle(front), numbering: numbering)
            }
            // Don't fall back to a full-display upload if a focused window couldn't be identified.
            return make(image: image, raw: raw, viewport: viewport, picture: picture && goal == nil, app: appName, window: frontWindowTitle(front), numbering: numbering)
        case .window(let wid, let app, let title):
            let image: CGImage
            if let frame { image = frame.image }
            else { image = try await ScreenContextService.shared.captureWindow(wid) }
            guard let bounds = await ScreenContextService.shared.windowFrame(wid) else { throw CaptureError.windowGone }
            let ocr: [ScreenElement]
            if let prepared { ocr = await prepared.value }
            else if let frame, let text = await memory.elements(at: frame.at) { ocr = text }
            else { ocr = await ScreenGuide.elements(from: image) }
            let s = min(1, ScreenDriver.maxSide / CGFloat(max(image.width, image.height)))
            let size = CGSize(width: (CGFloat(image.width) * s).rounded(), height: (CGFloat(image.height) * s).rounded())
            let viewport = KumoroViewport(frame: bounds, pictureSize: size)
            return make(image: image, raw: ocr, viewport: viewport, picture: picture, app: app, window: title, numbering: numbering)
        }
    }

    /// Several identical controls match the request ("Add to cart" beside each item): their names can't tell them
    /// apart, so the model would spend a whole call asking for a picture.
    static func ambiguous(_ goal: String?, _ elements: [ScreenElement]) -> Bool {
        guard let goal else { return false }
        let words = KumoroScreenUpdate.keywords(goal)
        var seen: [String: Int] = [:]
        for e in elements {
            guard let h = e.handle, ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton"].contains(h.role),
                  h.state.enabled != false else { continue }
            let label = KumoroScreenUpdate.key(e.text)
            guard !words.isDisjoint(with: KumoroScreenUpdate.keywords(label)) else { continue }
            seen[label, default: 0] += 1
            if seen[label] == 3 { return true }
        }
        return false
    }

    static func needsPicture(_ goal: String?, _ elements: [ScreenElement]) -> Bool {
        guard let goal else { return true }
        if goal.range(of: #"(?i)\b(looks?|looking at|see|visually|what(?:'s|’s| is| are)? (?:this|that|these|those|on (?:my|the) screen)|watching|video|map|meme|image|photo|icon|color|chart|graph|drawing|drag|picture|screenshot|design|diagram|play|playing|game|level|drive|driving|race|steer|jump)\b"#,
                      options: .regularExpression) != nil { return true }
        return !elements.contains { $0.handle != nil } || elements.count < 3
    }

    private static func make(image: CGImage, raw: [ScreenElement], viewport: KumoroViewport, picture: Bool, app: String, window: String,
                             numbering: KumoroNumbering) -> KumoroLook {
        let raw = numbering.number(raw, in: viewport, app: app)   // before the marks, so picture and list agree
        let elements = raw.map { e -> KumoroLook.Element in
            var role = ""
            if e.text.hasPrefix("["), let close = e.text.firstIndex(of: "]") {
                role = String(e.text[e.text.index(after: e.text.startIndex)..<close])
            }
            return KumoroLook.Element(id: "e\(e.id)", text: e.text, rect: e.rect, role: role, handle: e.handle)
        }
        let jpeg = picture ? ScreenDriver.marked(image, elements: raw, size: viewport.pictureSize, jpegQuality: 0.6) : nil
        return KumoroLook(viewport: viewport, elements: elements, jpeg: jpeg, cleanFrame: picture ? image : nil, app: app, window: window, url: nil,
                           layoutLight: KumoroMemory.luma(image, cols: 64, rows: 48))
    }

    private static func frontWindowTitle(_ app: NSRunningApplication?) -> String {
        guard let app else { return "" }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win) == .success, let win else { return "" }
        return ScreenControls.str(win as! AXUIElement, kAXTitleAttribute) ?? ""
    }
}

extension KumoroViewport {
    /// True when a Quartz top-left window frame overlaps any active connected display.
    static func onAnyDisplay(_ window: CGRect, screens: [NSScreen]) -> Bool {
        guard window.width > 0, window.height > 0, !screens.isEmpty else { return false }
        let h = screens.first?.frame.height ?? 0
        return screens.contains { s in
            let f = s.frame
            let quartz = CGRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height)
            let hit = quartz.intersection(window)
            return !hit.isNull && hit.width > 0 && hit.height > 0
        }
    }

    /// Picks the screen with the largest overlap against a Quartz top-left window frame.
    static func screen(for window: CGRect, in screens: [NSScreen], primaryHeight: CGFloat, fallback: NSScreen) -> NSScreen {
        guard !screens.isEmpty, window.width > 0, window.height > 0 else { return fallback }
        let h = primaryHeight > 0 ? primaryHeight : (screens.first?.frame.height ?? fallback.frame.height)
        var best = fallback
        var bestArea: CGFloat = 0
        for s in screens {
            let f = s.frame
            let quartz = CGRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height)
            let hit = quartz.intersection(window)
            let area = hit.isNull ? 0 : hit.width * hit.height
            if area > bestArea {
                bestArea = area
                best = s
            }
        }
        return best
    }

    /// Crop in source pixels, then map the integral pixel boundary back to Quartz points.
    /// Accessibility handles always keep their original global frames.
    static func crop(_ window: CGRect, in display: CGRect, pixels: CGSize) -> (pixels: CGRect, viewport: Self)? {
        let visible = display.intersection(window)
        guard !visible.isEmpty, display.width > 0, display.height > 0, pixels.width > 0, pixels.height > 0 else { return nil }
        let sx = pixels.width / display.width, sy = pixels.height / display.height
        let rect = CGRect(x: (visible.minX-display.minX)*sx, y: (visible.minY-display.minY)*sy,
                          width: visible.width*sx, height: visible.height*sy).integral.intersection(CGRect(origin: .zero, size: pixels))
        guard !rect.isEmpty else { return nil }
        let frame = CGRect(x: display.minX + rect.minX/sx, y: display.minY + rect.minY/sy, width: rect.width/sx, height: rect.height/sy)
        let s = min(1, ScreenDriver.maxSide / max(rect.width, rect.height))
        return (rect, Self(frame: frame, pictureSize: CGSize(width: (rect.width*s).rounded(), height: (rect.height*s).rounded())))
    }

    func remap(_ elements: [ScreenElement], from display: CGRect) -> [ScreenElement] {
        let full = KumoroViewport(frame: display, pictureSize: .zero)
        return elements.compactMap { item in
            let bounds = full.global(normalized: item.rect)
            guard frame.contains(CGPoint(x: bounds.midX, y: bounds.midY)) else { return nil }
            let visible = frame.intersection(bounds)
            guard !visible.isEmpty else { return nil }
            var element = item
            element.rect = CGRect(x: (visible.minX-frame.minX)/frame.width, y: (visible.minY-frame.minY)/frame.height,
                                  width: visible.width/frame.width, height: visible.height/frame.height)
            return element
        }
    }
}
