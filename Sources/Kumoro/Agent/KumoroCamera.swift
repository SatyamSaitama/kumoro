import AppKit
import AVFoundation
import SwiftUI

/// What a request can do with the camera.
enum KumoroCameraUse: String { case live, watch, clear, close }

/// The camera while it stays open. The app's own answers for it; tests stand in for it.
@MainActor
protocol KumoroLiveEyes: AnyObject {
    var isLive: Bool { get }
    /// Nil once it's open, else what went wrong.
    func open() async -> String?
    /// The last few seconds as one picture, oldest first (nil when there's nothing yet).
    func strip() -> Data?
    /// Waits until something moves in front of the camera and holds still again. False when nothing did.
    func watch() async -> Bool
    /// Circles and names something in the last picture given (its pixels), and follows it. False when it can't be placed.
    func point(at box: CGRect, _ label: String) -> Bool
    /// Draws something on them, or on a thing, in the last picture given, and keeps it there.
    func draw(_ svg: String, at box: CGRect) -> Bool
    /// The circles go; `all` takes off what was drawn on them too.
    func clearMarks(all: Bool)
    /// Kumoro's own move in a game, large on the live view.
    func show(move: String)
    /// "Hold still, 3, 2, 1" on the live view, before a portrait. Ends early if the camera is closed.
    func countDown(_ seconds: Int) async
    /// Out of the middle while a sheet of paper is there, and back afterwards.
    func stepAside(_ on: Bool)
    func close()
}

/// "Show me your hand on three // ✊ Rock | ✋ Paper | ✌️ Scissors": what to tell them, and Kumoro's own move for a game
/// where both show at once. The app picks it before looking, so it's neither predictable nor a peek at theirs.
struct KumoroRound: Equatable {
    var line: String?
    var move: String?

    init(_ text: String?) {
        let parts = (text ?? "").components(separatedBy: "//").map { $0.trimmingCharacters(in: .whitespaces) }
        line = parts[0].isEmpty ? nil : parts[0]
        guard parts.count > 1 else { return }
        move = parts[1].split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.randomElement()
    }
}

/// "They moved, and now they're holding still": decided from how much each small frame differs from the one before.
struct KumoroStillness {
    /// Average brightness change per cell (0…255). Camera noise stays well under the first; a waving hand is over it.
    static let moving = 5.0, still = 3.0
    static let hold: TimeInterval = 0.7
    private(set) var moved = false
    private var stillSince: TimeInterval?

    /// True once there was movement and it has been still for a moment.
    mutating func see(change: Double, at t: TimeInterval) -> Bool {
        if change >= Self.moving { moved = true; stillSince = nil; return false }
        guard moved, change < Self.still else { stillSince = nil; return false }
        if stillSince == nil { stillSince = t }
        return t - stillSince! >= Self.hold
    }
}

/// The Mac's camera, opened when you ask about something it has to see ("how do I look?", "is this a Diet Coke?"). It
/// stays on in the middle of the screen, always in view, so you can keep asking, until you say stop, press Esc or Stop, or leave it
/// alone. A few seconds are held in memory and never saved.
@MainActor
final class KumoroCamera: NSObject, KumoroLiveEyes {
    static let shared = KumoroCamera()

    private var panel: NSPanel?
    private var live: KumoroCameraCapture?
    private var idle: Task<Void, Never>?
    private let marks = KumoroCameraMarks()
    /// The newest moment in the last picture the AI was given, and that picture's size: its boxes are measured there.
    private var given: (frame: KumoroFrameRing.Frame, picture: CGSize)?
    /// Left alone this long, the live camera closes by itself.
    private static let idleSeconds = 600.0

    var isLive: Bool { live != nil }

    func open() async -> String? {
        if live != nil { stayOpen(); return nil }
        let capture: KumoroCameraCapture
        switch await ready() {
        case .failure(let why): return why.text
        case .success(let c): capture = c
        }
        guard live == nil else { stayOpen(); return nil }
        live = capture
        show(capture.session)
        await capture.start()
        // The first frames are dark while the camera settles.
        for _ in 0..<40 {
            guard live === capture, !Task.isCancelled else { close(); return "Cancelled" }
            if capture.ring.recent(within: 3, now: ProcessInfo.processInfo.systemUptime).count >= 6 { stayOpen(); return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        close()
        return "The camera opened but no picture came. Another app may be using it."
    }

    func close() {
        idle?.cancel()
        guard let capture = live else { return }
        live = nil
        given = nil
        marks.clear()
        capture.stop()
        panel?.orderOut(nil)
        panel = nil
    }

    func strip() -> Data? {
        guard let live else { return nil }
        stayOpen()
        let now = ProcessInfo.processInfo.systemUptime
        let frames = live.ring.recent(within: 3, now: now)
        guard frames.count >= 3, let newest = frames.last,
              let data = KumoroStitch.compose(KumoroStitch.select(frames.map { KumoroStitch.signature($0.image) }).map { frames[$0] }, reference: now),
              let picture = NSBitmapImageRep(data: data) else { return nil }
        given = (newest, CGSize(width: picture.pixelsWide, height: picture.pixelsHigh))
        return data
    }

    func point(at box: CGRect, _ label: String) -> Bool {
        guard let live, let given else { return false }
        let aspect = CGFloat(given.frame.image.width) / CGFloat(max(1, given.frame.image.height))
        guard let seen = KumoroCameraMarks.frameBox(box, picture: given.picture, aspect: aspect) else { return false }
        let id = marks.add(seen, label, aspect: aspect)
        // From the moment the AI saw, through what has happened since, to now.
        live.follow(id, KumoroCameraTracker(box: seen), from: given.frame) { [weak self] rect in
            Task { @MainActor in self?.marks.move(id, to: rect, aspect: aspect) }
        }
        return true
    }

    func show(move: String) { marks.move = move }

    func countDown(_ seconds: Int) async {
        defer { marks.count = nil }
        for left in stride(from: seconds, to: 0, by: -1) {
            guard isLive, !Task.isCancelled else { return }
            marks.count = left
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func draw(_ svg: String, at box: CGRect) -> Bool {
        guard let live, let given else { return false }
        let aspect = CGFloat(given.frame.image.width) / CGFloat(max(1, given.frame.image.height))
        guard let seen = KumoroCameraMarks.frameBox(box, picture: given.picture, aspect: aspect), let id = marks.wear(svg, at: seen, aspect: aspect) else { return false }
        live.follow(id, KumoroWornFollower(box: seen), from: given.frame) { [weak self] spot in
            Task { @MainActor in self?.marks.move(id, to: spot, aspect: aspect) }
        }
        return true
    }

    func clearMarks(all: Bool) { live?.unfollow(marks.clear(all: all)) }

    func watch() async -> Bool {
        guard let capture = live else { return false }
        stayOpen()
        var stillness = KumoroStillness(), before: [UInt8]?, seen = 0.0
        let end = ProcessInfo.processInfo.systemUptime + 25
        while ProcessInfo.processInfo.systemUptime < end {
            try? await Task.sleep(for: .milliseconds(80))
            guard live === capture, !Task.isCancelled else { return false }
            guard let f = capture.ring.recent(within: 1, now: ProcessInfo.processInfo.systemUptime).last, f.at > seen else { continue }
            seen = f.at
            let now = KumoroStitch.signature(f.image)
            if let before, stillness.see(change: Double(KumoroStitch.difference(before, now)) / Double(now.count), at: f.at) { return true }
            before = now
        }
        return stillness.moved   // still moving after all this time: have a look anyway
    }

    private func stayOpen() {
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.idleSeconds)) } catch { return }
            self?.close()
        }
    }

    private struct Problem: Error { let text: String }

    private func ready() async -> Result<KumoroCameraCapture, Problem> {
        guard let device = AVCaptureDevice.default(for: .video) else { return .failure(Problem(text: "This Mac has no camera connected.")) }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            return .failure(Problem(text: "Kumoro isn't allowed to use the camera. It's turned on in System Settings > Privacy & Security > Camera."))
        }
        guard !Task.isCancelled else { return .failure(Problem(text: "Cancelled")) }
        let capture = KumoroCameraCapture()
        guard capture.open(device) else { return .failure(Problem(text: "The camera couldn't be opened. Another app may be using it.")) }
        return .success(capture)
    }

    private var aside = false
    func stepAside(_ on: Bool) {
        guard on != aside else { return }
        aside = on
        guard let panel, let screen = (panel.screen ?? NSScreen.screens.first)?.visibleFrame else { return }
        panel.setFrame(Self.frame(in: screen, aside: on), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    nonisolated static func frame(in screen: CGRect, aside: Bool) -> CGRect {
        let size = KumoroCameraMarks.size
        return CGRect(x: aside ? screen.maxX - size.width - 20 : screen.midX - size.width / 2,
                      y: aside ? screen.minY + 20 : screen.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func show(_ session: AVCaptureSession) {
        let host = NSHostingView(rootView: KumoroCameraView(session: session, marks: marks, stop: { [weak self] in self?.close() }))
        // The first screen is the one with the menu bar; `NSScreen.main` is only the one being typed in.
        let screen = NSScreen.screens.first?.visibleFrame ?? .zero
        let p = NSPanel(contentRect: Self.frame(in: screen, aside: aside),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = host
        p.orderFrontRegardless()
        panel = p
    }
}

/// The capture session, used from its own queue (starting a camera takes a moment).
private final class KumoroCameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    /// The last few seconds, in memory only, and gone when the camera closes.
    let ring = KumoroFrameRing()
    private let video = AVCaptureVideoDataOutput()
    private let context = CIContext()
    private let queue = DispatchQueue(label: "dev.kumoro.camera")

    func open(_ device: AVCaptureDevice) -> Bool {
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input), session.canAddOutput(video) else { return false }
        session.beginConfiguration()
        session.sessionPreset = .high
        session.addInput(input)
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(video)
        session.commitConfiguration()
        return true
    }

    func start() async { await withCheckedContinuation { c in queue.async { self.session.startRunning(); c.resume() } } }
    func stop() { queue.async { self.following = [:]; self.session.stopRunning(); self.ring.clear() } }

    // Only touched on `queue`.
    private var following: [Int: (any KumoroFollower, @Sendable (KumoroSpot?) -> Void)] = [:]
    private var followedAt = 0.0

    func follow(_ id: Int, _ tracker: any KumoroFollower, from seen: KumoroFrameRing.Frame, moved: @escaping @Sendable (KumoroSpot?) -> Void) {
        queue.async {
            var at = tracker.follow(seen.image)
            for f in self.ring.recent(within: KumoroFrameRing.span, now: ProcessInfo.processInfo.systemUptime) where f.at > seen.at { at = tracker.follow(f.image) }
            moved(at)
            if at != nil { self.following[id] = (tracker, moved) }
        }
    }
    func unfollow(_ ids: [Int]) { queue.async { for id in ids { self.following[id] = nil } } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        let keep = ring.wants(now), track = !following.isEmpty && now - followedAt > 1.0 / 15
        guard keep || track, let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        let full = CIImage(cvPixelBuffer: pixels)
        let k = min(1, 960 / max(full.extent.width, full.extent.height))
        let small = full.transformed(by: CGAffineTransform(scaleX: k, y: k))
        guard let image = context.createCGImage(small, from: small.extent.integral) else { return }
        if keep { ring.add(image, at: now) }
        guard track else { return }
        followedAt = now
        for (id, (tracker, moved)) in following {
            let at = tracker.follow(image)
            moved(at)
            if at == nil { following[id] = nil }
        }
    }

}

struct KumoroCameraView: View {
    let session: AVCaptureSession
    let marks: KumoroCameraMarks
    let stop: () -> Void
    @State private var opened = Date()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            KumoroCameraPreview(session: session)
            KumoroCameraMarksView(marks: marks, start: opened)
            HStack(spacing: 10) {
                Circle().fill(.red).frame(width: 9, height: 9)
                Text(marks.count.map { "Hold still · \($0)" } ?? "Live").monospacedDigit()
                Button("Stop", action: stop)
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.25)))
    }
}

private struct KumoroCameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)   // mirrored, like a mirror; what the AI gets isn't
        layer.videoGravity = .resizeAspectFill
        // The marks are placed for a mirrored view, so it can't be left to each camera's own default.
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.layer = layer
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
