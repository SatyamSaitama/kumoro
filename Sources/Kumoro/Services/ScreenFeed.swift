import AppKit
import ScreenCaptureKit
import VideoToolbox

/// Only a significant change followed by a quiet interval can shorten the wait.
/// A static or continuously changing display takes the normal one-shot path.
struct FrameSettling {
    var baseline: [UInt8]
    var lastChange: TimeInterval?

    mutating func observe(_ thumbnail: [UInt8], at time: TimeInterval) {
        guard !thumbnail.isEmpty, AppState.screenChanged(baseline, thumbnail) else { return }
        baseline = thumbnail
        lastChange = time
    }

    func ready(at time: TimeInterval, dispatched: TimeInterval) -> Bool {
        guard let lastChange else { return false }
        return time - max(lastChange, dispatched) >= 0.20
    }
}

/// Short-lived, low-resolution motion detector. Never stores or sends a video.
/// The next decision always gets a fresh, full resolution capture.
@MainActor final class ScreenFeed: NSObject, SCStreamOutput, SCStreamDelegate {
    static let shared = ScreenFeed()
    static let enabledKey = "screen.adaptiveWait"
    private var stream: SCStream?
    private var generation = 0
    private var policy = Set<String>()
    private var state: FrameSettling?
    private var expiry: Task<Void, Never>?

    func start(screen: NSScreen, before: CGImage) {
        stop()
        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool != false,
              !ScreenPrivacy.paused,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        let token = generation
        policy = ScreenPrivacy.exclusions
        state = FrameSettling(baseline: AppState.screenPrint(before))
        expiry = Task {
            try? await Task.sleep(for: .seconds(5))
            if generation == token { stop() }
        }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard generation == token, !ScreenPrivacy.paused, policy == ScreenPrivacy.exclusions,
                      let display = content.displays.first(where: { $0.displayID == id }) else { return }
                let config = SCStreamConfiguration()
                config.width = 320
                config.height = max(2, 320 * display.height / display.width)
                config.minimumFrameInterval = CMTime(value: 1, timescale: 8)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.queueDepth = 3
                config.showsCursor = false
                let feed = SCStream(filter: try ScreenPrivacy.displayFilter(display, content: content),
                                    configuration: config, delegate: self)
                try feed.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "dev.kumoro.motion"))
                stream = feed
                try await feed.startCapture()
                if token != generation { try? await feed.stopCapture() }
            } catch {
                if generation == token { stop() }
            }
        }
    }

    func stop() {
        generation &+= 1
        expiry?.cancel()
        expiry = nil
        state = nil
        let previous = stream
        stream = nil
        if let previous { Task { try? await previous.stopCapture() } }
    }

    func wait(milliseconds: Int) async throws {
        let token = generation
        let start = ProcessInfo.processInfo.systemUptime
        defer { if token == generation { stop() } }
        if milliseconds != 700 || state == nil {
            try await Task.sleep(for: .milliseconds(milliseconds))
            return
        }
        while ProcessInfo.processInfo.systemUptime - start < 0.7 {
            if token == generation, policy == ScreenPrivacy.exclusions,
               state?.ready(at: ProcessInfo.processInfo.systemUptime, dispatched: start) == true { return }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in if stream === self.stream { self.stop() } }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image else { return }
        let thumbnail = AppState.screenPrint(image)
        Task { @MainActor in
            guard stream === self.stream else { return }
            guard !ScreenPrivacy.paused, self.policy == ScreenPrivacy.exclusions else { self.stop(); return }
            self.state?.observe(thumbnail, at: ProcessInfo.processInfo.systemUptime)
        }
    }
}
