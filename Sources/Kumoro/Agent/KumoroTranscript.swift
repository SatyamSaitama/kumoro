import AppKit
import Foundation

/// Opt-in, local-only record of exactly what each control turn sent the model and what came back
/// (-kumoro.debug.transcript YES). It holds screen text and pictures, so it's off by default and never leaves the Mac.
/// Each run gets a folder in ~/Library/Application Support/Kumoro/Transcripts with one JSON file (and picture) per turn.
@MainActor
enum KumoroTranscript {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "kumoro.debug.transcript") }

    private static var count = 0

    private static func runFolder() -> URL? { KumoroWire.folder }

    /// Records one turn. `started` and `finished` are clock seconds; `first` is when the first word arrived.
    static func record(_ planner: KumoroPlanning, turn: KumoroTurn, reply: String?, error: String?,
                       started: TimeInterval, finished: TimeInterval, first: TimeInterval?) {
        guard enabled, let dir = runFolder() else { return }
        count += 1
        let name = String(format: "turn-%03d", count)
        var fields: [String: Any] = [
            "turn": count,
            "time": KumoroWire.stamp(),
            "planner": String(describing: type(of: planner)),
            "goal": turn.goal,
            "user_text": KumoroPrompt.text(turn),
            "seconds": finished - started,
        ]
        let mirror = Mirror(reflecting: planner)
        for child in mirror.children {
            if child.label == "system", let s = child.value as? String { fields["system"] = s }
            if child.label == "model" { fields["model"] = String(describing: child.value) }
        }
        if let claude = planner as? ClaudeHeadlessPlanner, let m = claude.resolvedModel { fields["model_resolved"] = m }
        if let first { fields["first_word_seconds"] = first - started }
        if let reply { fields["reply"] = reply }
        if let error { fields["error"] = error }
        if let pic = turn.picture, (try? pic.write(to: dir.appendingPathComponent(name + ".jpg"))) != nil {
            fields["picture"] = name + ".jpg"
            if let size = turn.pictureSize { fields["picture_size"] = [size.width, size.height] }
        }
        if let motion = turn.motion, (try? motion.write(to: dir.appendingPathComponent(name + "-motion.jpg"))) != nil {
            fields["motion_picture"] = name + "-motion.jpg"
        }
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent(name + ".json"))
        }
    }

    /// A rule run's outcome, so the transcript shows what the local loop did between model turns.
    static func note(_ text: String) {
        guard enabled, let dir = runFolder() else { return }
        count += 1
        let fields: [String: Any] = ["turn": count, "time": KumoroWire.stamp(), "local_result": text]
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent(String(format: "turn-%03d.json", count)))
        }
    }
}

/// The raw side of the transcript, safe from any thread: every line to and from the model process, every key down
/// and up and every click the app posts, in order, with uptime timestamps, appended to wire.jsonl in the run folder.
/// Pictures are replaced by their size (they're saved as files by the turn record). Only when the transcript is on.
final class KumoroWire: @unchecked Sendable {
    static let shared = KumoroWire()
    private let lock = NSLock()
    private var handle: FileHandle?
    private var url: URL?
    let enabled = UserDefaults.standard.bool(forKey: "kumoro.debug.transcript")

    /// Wall-clock time with milliseconds, to line rows up with the app's log.
    static func stamp() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date())
    }

    static var folder: URL? { shared.lock.withLock { shared.makeFolder() } }

    private func makeFolder() -> URL? {
        if let url { return url }
        guard enabled else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Kumoro/Transcripts/\(stamp)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let file = dir.appendingPathComponent("wire.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        handle = try? FileHandle(forWritingTo: file)
        url = dir
        return dir
    }

    static func add(_ kind: String, _ fields: [String: Any] = [:]) {
        let s = shared
        guard s.enabled else { return }
        var row = fields
        row["kind"] = kind
        row["t"] = ProcessInfo.processInfo.systemUptime
        row["wall"] = KumoroWire.stamp()
        guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        s.lock.withLock {
            _ = s.makeFolder()
            s.handle?.write(data + Data("\n".utf8))
        }
    }

    /// Saves a frame as a small JPEG (half size) in the run folder.
    static func save(_ image: CGImage, as name: String) {
        guard shared.enabled, let dir = folder else { return }
        let w = image.width / 2, h = image.height / 2
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: small)
        if let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) {
            try? data.write(to: dir.appendingPathComponent(name))
        }
    }

    /// A message line for the model with any base64 pictures swapped for their size, otherwise exact.
    static func strippingPictures(_ line: Data) -> Any {
        guard var o = try? JSONSerialization.jsonObject(with: line) else { return String(decoding: line, as: UTF8.self) }
        func walk(_ v: Any) -> Any {
            if var d = v as? [String: Any] {
                if d["type"] as? String == "base64", let data = d["data"] as? String {
                    d["data"] = "<\(data.count * 3 / 4) bytes of \(d["media_type"] as? String ?? "image"), saved as a file>"
                    return d
                }
                for (k, x) in d { d[k] = walk(x) }
                return d
            }
            if let a = v as? [Any] { return a.map(walk) }
            return v
        }
        o = walk(o)
        return o
    }
}
