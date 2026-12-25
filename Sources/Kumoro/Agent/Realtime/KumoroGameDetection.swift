import CoreGraphics
import Foundation
import Vision

extension KumoroGameFinder {
    typealias Line = (text: String, rect: CGRect)
    enum Detection: Equatable {
        case ready(CGRect, KumoroGamePlan.Kind)
        case loading
        case unknown
    }

    /// Browsers expose a focused embedded frame in display points. A short letterbox
    /// above and below a 16:9 canvas is part of the frame, outside the canvas.
    static func embeddedCanvas(_ rect: CGRect, in visible: CGRect) -> CGRect? {
        guard rect.width >= 180, rect.height >= 100, (1.60...1.82).contains(rect.width/rect.height) else { return nil }
        let h = rect.width * 9 / 16
        let canvas = CGRect(x: rect.minX, y: rect.midY - h/2, width: rect.width, height: h)
        let crop = canvas.intersection(visible)
        guard !crop.isNull, crop.width >= rect.width - 2, crop.minY <= canvas.minY + 2, crop.height >= h * 0.82 else { return nil }
        return crop
    }

    static func lines(in shot: CGImage, bounds: CGRect) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: shot).perform([request])
        return (request.results ?? []).compactMap { o in
            guard let text = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox
            return (text, CGRect(x: bounds.minX + b.minX * bounds.width, y: bounds.minY + (1 - b.maxY) * bounds.height,
                                 width: b.width * bounds.width, height: b.height * bounds.height))
        }
    }

    /// Find the horizontal black inset above a letterboxed canvas. Use both edges
    /// instead of deriving the entire image scale from a few pixels of OCR error.
    /// The lower margin may be obscured by a browser footer or cut off the screen.
    static func letterbox(_ frame: KumoroFrame, bounds: CGRect, anchor: CGRect?) -> CGRect? {
        let sx = bounds.width / CGFloat(frame.width), sy = bounds.height / CGFloat(frame.height)
        let minimum = max(160, Int(180 / sx), frame.width / 4)
        guard frame.width >= minimum, frame.height > 12 else { return nil }
        var best: CGRect?
        for y in stride(from: 2, to: frame.height - 8, by: 3) {
            var x = 0
            while x < frame.width {
                guard frame.luma(x,y) < 10 else { x += 4; continue }
                let start = x
                while x < frame.width && frame.luma(x,y) < 10 { x += 4 }
                guard x - start >= minimum else { continue }
                let w = CGFloat(x-start) * sx, h = w * 9 / 16
                let left = bounds.minX + CGFloat(start) * sx
                let top = bounds.minY + CGFloat(y) * sy + w * 0.012
                let field = CGRect(x: left, y: top, width: w, height: h)
                guard field.width > (best?.width ?? 0), top + h * 0.82 <= bounds.maxY else { continue }
                if let anchor {
                    guard abs(field.midX - anchor.midX) < w * 0.14,
                          abs(top + h * 0.315 - anchor.midY) < h * 0.065 else { continue }
                }
                let check = max(0, y - 5)
                let edge = (1...9).filter { i in
                    let col = start + i * (x-start)/10
                    return frame.luma(col, check) > 65 && frame.luma(col, y+3) < 15
                }
                guard edge.count >= 8 else { continue }
                best = field.intersection(bounds)
            }
        }
        return best
    }

    /// Chooses a behavior from what the screen shows (or the kind the model or a profile supplied), never a title.
    static func detect(_ shot: CGImage, lines: [Line], bounds: CGRect, kind: KumoroGamePlan.Kind) -> Detection {
        let jump = lines.first { KumoroTypingRunner.promptLetter($0.text) != nil && $0.text.lowercased().contains("jum") }
        let loading = lines.first { line in
            let s = line.text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            return ["wait", "please wait", "loading", "get ready", "watch out", "ready"].contains(s)
        }
        if jump != nil || kind == .typingRunner {
            if let field = KumoroFrame.reading(shot, { letterbox($0, bounds: bounds, anchor: (jump ?? loading)?.rect) }).flatMap({ $0 }) {
                // This starts a read-only observation. A jump still requires a fresh
                // matching letter, ground support and an approaching obstacle.
                return .ready(field, .typingRunner)
            }
            if let jump, let field = playfield(prompt: jump.rect, display: bounds) { return .ready(field, .typingRunner) }
            if kind == .typingRunner || loading != nil { return .loading }
        }
        if loading != nil { return .loading }
        let cues = lines.filter { KumoroGameText.cue($0.text) != nil && $0.rect.height >= 12 }
        if kind == .auto, cues.count == 1, let cue = cues.first?.rect {
            return .ready(cue.insetBy(dx: -max(100, cue.width), dy: -cue.height * 1.4).intersection(bounds), .cues)
        }
        return .unknown
    }

    /// A transition can briefly go entirely dark. Keep the loading budget once
    /// seen. Ordinary unknown games get one more frame before model calibration.
    static func acquire(sample: () async throws -> Detection, pause: () async throws -> Void,
                        allowed: () async -> Bool) async throws -> Detection {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        var loading = false
        for i in 0..<24 {
            try Task.checkCancellation()
            guard await allowed() else { throw CancellationError() }
            let result = try await sample()
            try Task.checkCancellation()
            guard await allowed() else { throw CancellationError() }
            switch result {
            case .ready: return result
            case .loading: loading = true
            case .unknown: if !loading && i > 0 { return .unknown }
            }
            if ContinuousClock.now >= deadline { break }
            try await pause()
        }
        return loading ? .loading : .unknown
    }
}
