import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroP1MediaAndVoiceTests {
    private func makeSyntheticImage(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    @Test func regionCaptureVerifiesDecodedDimensionsProtectsClipboardAndReportsPartialSuccess() {
        // Scaled 2x second display: 1000x600 points -> 2000x1200 pixels
        let img = makeSyntheticImage(width: 2000, height: 1200)
        var clipboardData: Data?
        let out = KumoroRegionCapture.saveAndCopy(
            image: img,
            regionInPoints: CGRect(x: 100, y: 50, width: 300, height: 200),
            displaySizeInPoints: CGSize(width: 1000, height: 600),
            displayScale: 2.0,
            destinationURL: URL(fileURLWithPath: "/tmp/denied.png"),
            saveWriter: { _, _ in throw NSError(domain: "io", code: 13, userInfo: [NSLocalizedDescriptionKey: "Permission denied"]) },
            clipboardChangeCount: { 5 },
            expectedChangeCount: 5,
            clipboardWriter: { clipboardData = $0; return true }
        )
        #expect(!out.fileSaved)
        #expect(out.clipboardCopied)
        #expect(out.isPartialSuccess)
        #expect(out.decodedWidth == 600 && out.decodedHeight == 400)
        #expect(clipboardData != nil)
        #expect(out.summary.contains("save failed"))

        // Never overwrite a newer clipboard when changeCount advanced
        var overwritten = false
        let skip = KumoroRegionCapture.saveAndCopy(
            image: img,
            regionInPoints: CGRect(x: 0, y: 0, width: 100, height: 100),
            displaySizeInPoints: CGSize(width: 1000, height: 600),
            displayScale: 2.0,
            destinationURL: URL(fileURLWithPath: "/tmp/ok.png"),
            saveWriter: { _, _ in },
            clipboardChangeCount: { 8 },
            expectedChangeCount: 5,
            clipboardWriter: { _ in overwritten = true; return true }
        )
        #expect(skip.fileSaved && !skip.clipboardCopied && !overwritten)
        #expect(skip.clipboardSkippedReason == "Clipboard changed by user")
    }

    @Test func inkAnnotationsSupportMoveEraseClearInvalidationAndSafeMemoryExplanation() {
        var store = KumoroInkAnnotationStore()
        let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let id = store.add(rect: CGRect(x: 20, y: 20, width: 200, height: 40), label: "Usage banner", windowID: 5, sourceFrame: frame)
        store.move(id: id, to: CGRect(x: 40, y: 30, width: 200, height: 40))
        #expect(store.annotations[0].rect.minX == 40)
        store.setPinnedLabel(id: id, label: "CPU usage")
        #expect(store.annotations[0].displayLabel(currentWindowID: 5, currentFrame: frame) == "CPU usage")

        // Moving window invalidates annotation and exposes previous-location-only wording
        let moved = CGRect(x: 100, y: 50, width: 1200, height: 800)
        store.invalidateStale(currentWindowID: 5, currentFrame: moved)
        #expect(store.annotations[0].displayLabel(currentWindowID: 5, currentFrame: moved) == "CPU usage — Previous location only")

        store.erase(id: id)
        #expect(store.annotations.isEmpty)
        _ = store.add(rect: .zero, label: nil, windowID: 5, sourceFrame: frame)
        store.clear()
        #expect(store.annotations.isEmpty)

        // Activity Monitor explanation NEVER sums swap into RAM or terminates processes
        let exp = KumoroInkAnnotationStore.explainMemory(physicalTotalGB: 16.0, physicalUsedGB: 10.5, swapUsedGB: 4.0)
        #expect(exp.physicalUsedGB == 10.5)
        #expect(exp.swapUsedGB == 4.0)
        #expect(exp.terminatedProcesses == 0)
        #expect(exp.summary.contains("not added to physical memory"))
        #expect(!exp.summary.contains("14.5"))
    }

    @Test func voiceSteeringRejectsPlaybackEchoLateTranscriptsAndHandlesMicDenial() {
        var echo = KumoroEchoFilter()
        echo.started("Opening Safari now for your request")
        // Echo of playback must NOT self-trigger
        let echoed = KumoroVoiceSteering.route(
            transcript: "Opening Safari now for your request",
            transcriptRevision: 2, currentRevision: 2, isFinal: true, micAllowed: true, echoFilter: &echo, now: 1.0
        )
        #expect(echoed == .ignoredEchoOrNoise)

        // Genuine "Stop" cuts through playback
        let stop = KumoroVoiceSteering.route(
            transcript: "Stop",
            transcriptRevision: 2, currentRevision: 2, isFinal: true, micAllowed: true, echoFilter: &echo, now: 1.1
        )
        #expect(stop == .stop)

        // "use Chrome" steers browser
        echo.ended(now: 2.0)
        let browser = KumoroVoiceSteering.route(
            transcript: "use Chrome",
            transcriptRevision: 2, currentRevision: 2, isFinal: true, micAllowed: true, echoFilter: &echo, now: 3.0
        )
        #expect(browser == .switchBrowser("com.google.Chrome"))

        // Late transcript from old revision is ignored
        let stale = KumoroVoiceSteering.route(
            transcript: "delete everything",
            transcriptRevision: 1, currentRevision: 2, isFinal: true, micAllowed: true, echoFilter: &echo, now: 3.1
        )
        #expect(stale == .ignoredStaleTranscript)

        // Mic denial falls back to typing cleanly
        let denied = KumoroVoiceSteering.route(
            transcript: "open Finder",
            transcriptRevision: 2, currentRevision: 2, isFinal: true, micAllowed: false, echoFilter: &echo, now: 3.2
        )
        if case .fallbackToTyping = denied {} else { Issue.record("Expected typed fallback on mic denial") }
    }
}
