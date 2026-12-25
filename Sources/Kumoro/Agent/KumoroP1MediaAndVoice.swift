import AppKit
import CoreGraphics
import Foundation

// MARK: - G2.1: Independent screenshot file + clipboard results (scaled multi-display safe)

struct KumoroScreenshotOutcome: Equatable, Sendable {
    var fileSaved: Bool
    var fileURL: URL?
    var fileError: String?
    var clipboardCopied: Bool
    var clipboardSkippedReason: String?
    var decodedWidth: Int
    var decodedHeight: Int

    var isPartialSuccess: Bool { fileSaved != clipboardCopied }

    var summary: String {
        switch (fileSaved, clipboardCopied) {
        case (true, true):
            return "Saved (\(decodedWidth)×\(decodedHeight)) and copied to clipboard."
        case (true, false):
            return "Saved (\(decodedWidth)×\(decodedHeight)); clipboard skipped (\(clipboardSkippedReason ?? "unchanged"))."
        case (false, true):
            return "Copied (\(decodedWidth)×\(decodedHeight)) to clipboard; save failed (\(fileError ?? "permission denied"))."
        case (false, false):
            return "Capture failed: \(fileError ?? clipboardSkippedReason ?? "unavailable")."
        }
    }
}

enum KumoroRegionCapture {
    /// Crops a region directly from a clean CGImage on a scaled display, encodes PNG, verifies decoded dimensions,
    /// saves to disk if allowed, and copies to clipboard ONLY if clipboard changeCount did not advance.
    static func saveAndCopy(
        image: CGImage,
        regionInPoints: CGRect,
        displaySizeInPoints: CGSize,
        displayScale: CGFloat,
        destinationURL: URL?,
        saveWriter: (Data, URL) throws -> Void = { data, url in try data.write(to: url, options: .atomic) },
        clipboardChangeCount: () -> Int,
        expectedChangeCount: Int,
        clipboardWriter: (Data) -> Bool
    ) -> KumoroScreenshotOutcome {
        let sx = displaySizeInPoints.width > 0 ? CGFloat(image.width) / displaySizeInPoints.width : displayScale
        let sy = displaySizeInPoints.height > 0 ? CGFloat(image.height) / displaySizeInPoints.height : displayScale
        let pixelRect = CGRect(
            x: (regionInPoints.minX * sx).rounded(),
            y: (regionInPoints.minY * sy).rounded(),
            width: (regionInPoints.width * sx).rounded(),
            height: (regionInPoints.height * sy).rounded()
        ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))

        guard !pixelRect.isEmpty,
              let cropped = image.cropping(to: pixelRect),
              let png = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]),
              let decoded = NSBitmapImageRep(data: png)?.cgImage else {
            return KumoroScreenshotOutcome(
                fileSaved: false, fileURL: nil, fileError: "Invalid crop region",
                clipboardCopied: false, clipboardSkippedReason: "Invalid crop region",
                decodedWidth: 0, decodedHeight: 0
            )
        }

        var fileSaved = false
        var fileError: String?
        if let destinationURL {
            do {
                try saveWriter(png, destinationURL)
                fileSaved = true
            } catch {
                fileError = error.localizedDescription
            }
        } else {
            fileError = "No destination path"
        }

        var clipboardCopied = false
        var clipboardSkippedReason: String?
        if clipboardChangeCount() != expectedChangeCount {
            clipboardSkippedReason = "Clipboard changed by user"
        } else if clipboardWriter(png) {
            clipboardCopied = true
        } else {
            clipboardSkippedReason = "Clipboard write failed"
        }

        return KumoroScreenshotOutcome(
            fileSaved: fileSaved,
            fileURL: fileSaved ? destinationURL : nil,
            fileError: fileError,
            clipboardCopied: clipboardCopied,
            clipboardSkippedReason: clipboardSkippedReason,
            decodedWidth: decoded.width,
            decodedHeight: decoded.height
        )
    }
}

// MARK: - G2.2: Explain-this-screen ink annotations & safe Activity Monitor explanation

struct KumoroScreenAnnotation: Identifiable, Equatable, Sendable {
    let id: UUID
    var rect: CGRect
    var pinnedLabel: String?
    let sourceWindowID: CGWindowID
    let sourceFrame: CGRect
    var vanished: Bool = false

    func displayLabel(currentWindowID: CGWindowID, currentFrame: CGRect) -> String? {
        if vanished || currentWindowID != sourceWindowID || !KumoroWindowPick.close(currentFrame, sourceFrame) {
            return (pinnedLabel.map { "\($0) — " } ?? "") + "Previous location only"
        }
        return pinnedLabel
    }
}

struct KumoroInkAnnotationStore: Equatable, Sendable {
    private(set) var annotations: [KumoroScreenAnnotation] = []

    @discardableResult
    mutating func add(rect: CGRect, label: String?, windowID: CGWindowID, sourceFrame: CGRect) -> UUID {
        let id = UUID()
        annotations.append(.init(id: id, rect: rect, pinnedLabel: label, sourceWindowID: windowID, sourceFrame: sourceFrame))
        return id
    }

    mutating func move(id: UUID, to newRect: CGRect) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        annotations[idx].rect = newRect
    }

    mutating func setPinnedLabel(id: UUID, label: String?) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        annotations[idx].pinnedLabel = label
    }

    mutating func markVanished(id: UUID) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        annotations[idx].vanished = true
    }

    mutating func erase(id: UUID) {
        annotations.removeAll { $0.id == id }
    }

    mutating func clear() {
        annotations.removeAll()
    }

    /// Invalidates any annotation whose source window moved or changed identity.
    mutating func invalidateStale(currentWindowID: CGWindowID, currentFrame: CGRect) {
        for idx in annotations.indices {
            if annotations[idx].sourceWindowID != currentWindowID || !KumoroWindowPick.close(annotations[idx].sourceFrame, currentFrame) {
                annotations[idx].vanished = true
            }
        }
    }

    /// Explains Activity Monitor memory numbers accurately WITHOUT summing swap into physical RAM
    /// and without terminating or modifying any process.
    struct MemoryExplanation: Equatable, Sendable {
        let summary: String
        let physicalUsedGB: Double
        let swapUsedGB: Double
        let terminatedProcesses: Int // Always 0
    }

    static func explainMemory(physicalTotalGB: Double, physicalUsedGB: Double, swapUsedGB: Double) -> MemoryExplanation {
        let used = max(0, min(physicalTotalGB, physicalUsedGB))
        let swap = max(0, swapUsedGB)
        let pct = physicalTotalGB > 0 ? Int(((used / physicalTotalGB) * 100).rounded()) : 0
        let summary = String(
            format: "Physical memory used: %.1f of %.1f GB (%d%%). Swap used on disk: %.1f GB (separate from RAM; not added to physical memory). No processes were stopped.",
            used, physicalTotalGB, pct, swap
        )
        return MemoryExplanation(summary: summary, physicalUsedGB: used, swapUsedGB: swap, terminatedProcesses: 0)
    }
}

// MARK: - G2.3: Voice steering & late transcript rejection

enum KumoroVoiceSteering {
    enum Action: Equatable, Sendable {
        case stop
        case switchBrowser(String)
        case command(String)
        case ignoredEchoOrNoise
        case ignoredStaleTranscript
        case fallbackToTyping(reason: String)
    }

    static func route(
        transcript: String,
        transcriptRevision: Int,
        currentRevision: Int,
        isFinal: Bool,
        micAllowed: Bool,
        echoFilter: inout KumoroEchoFilter,
        now: TimeInterval
    ) -> Action {
        guard micAllowed else {
            return .fallbackToTyping(reason: "Microphone permission denied. Type your request instead.")
        }
        guard transcriptRevision == currentRevision else {
            return .ignoredStaleTranscript
        }
        let clean = echoFilter.userText(transcript, final: isFinal, now: now).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            return .ignoredEchoOrNoise
        }
        if KumoroSpokenCommand.isStop(clean) {
            return .stop
        }
        if let browser = KumoroBrowserChoice.requestedBrowserOverride(in: clean) {
            return .switchBrowser(browser)
        }
        if !isFinal {
            return .ignoredEchoOrNoise
        }
        if KumoroSession.fillers.contains(KumoroGate.normalized(clean)) {
            return .ignoredEchoOrNoise
        }
        return .command(clean)
    }
}
