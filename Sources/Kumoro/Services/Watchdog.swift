import Foundation

/// How the previous run ended, when it didn't end well.
struct LastRunProblem: Equatable {
    enum Kind: Equatable { case crashed, froze }
    var kind: Kind
    /// The crash report macOS wrote, if it wrote one.
    var report: URL?
    /// What it was doing when it froze.
    var during: String?

    var text: String {
        switch kind {
        case .crashed: "Kumoro quit unexpectedly last time. The crash report stays on this Mac."
        case .froze: "Kumoro froze last time\(during.map { " (while \($0))" } ?? "") and had to be closed."
        }
    }
}

/// A marker file that exists only while the app runs. Still there at launch = the last run never quit cleanly;
/// together with a crash report or a freeze marker that's worth a note. A force quit or power cut leaves neither,
/// so it stays quiet. Everything is local.
enum LastRun {
    private struct Info: Codable { var started: Date; var pid: Int32 }

    static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kumoro", isDirectory: true)
    }
    static var marker: URL { dir.appendingPathComponent("running.json") }
    static var hangMarker: URL { dir.appendingPathComponent("hung.txt") }

    /// At launch: what happened to the previous run, then mark this one as running.
    static func begin(reportsIn reportDirs: [URL] = defaultReportDirs) -> LastRunProblem? {
        let fm = FileManager.default
        var problem: LastRunProblem?
        if let d = try? Data(contentsOf: marker), let info = try? JSONDecoder().decode(Info.self, from: d) {
            if let report = crashReport(since: info.started, in: reportDirs) {
                problem = LastRunProblem(kind: .crashed, report: report)
            } else if let during = try? String(contentsOf: hangMarker, encoding: .utf8) {
                problem = LastRunProblem(kind: .froze, during: during.isEmpty ? nil : during)
            }
        }
        try? fm.removeItem(at: hangMarker)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let d = try? JSONEncoder().encode(Info(started: Date(), pid: ProcessInfo.processInfo.processIdentifier)) {
            try? d.write(to: marker, options: .atomic)
        }
        return problem
    }

    /// Clean quit.
    static func end() {
        try? FileManager.default.removeItem(at: marker)
        try? FileManager.default.removeItem(at: hangMarker)
    }

    static func markHung(during: String) { try? during.write(to: hangMarker, atomically: true, encoding: .utf8) }
    static func clearHung() { try? FileManager.default.removeItem(at: hangMarker) }

    static var defaultReportDirs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent("Library/Logs/DiagnosticReports"),
                home.appendingPathComponent("Library/Logs/DiagnosticReports/Retired")]
    }

    /// The newest report for this app written after `since` (macOS names them "Kumoro-2026-09-30-101500.ips").
    static func crashReport(since: Date, in dirs: [URL], name: String = ProcessInfo.processInfo.processName) -> URL? {
        let fm = FileManager.default
        return dirs.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] }
            .filter { ["ips", "crash"].contains($0.pathExtension) && $0.lastPathComponent.hasPrefix(name + "-") }
            .compactMap { u -> (URL, Date)? in
                guard let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d >= since else { return nil }
                return (u, d)
            }
            .max { $0.1 < $1.1 }?.0
    }
}

/// Pings the main thread from a background thread. No answer within 0.5 s is a hang: it's logged with the last thing
/// the app recorded, and a marker is left so a freeze that ends in a force quit is known next launch.
final class HangDetector: @unchecked Sendable {
    static let shared = HangDetector()
    static let threshold = 0.5

    private let lock = NSLock()
    private var activity = "starting up"
    private var running = false

    /// The last thing the app did (every audit event passes through here).
    func note(_ event: String) {
        lock.lock(); activity = event; lock.unlock()
    }

    private var currentActivity: String {
        lock.lock(); defer { lock.unlock() }
        return activity
    }

    func start() {
        lock.lock()
        let already = running
        running = true
        lock.unlock()
        guard !already else { return }
        let t = Thread { [self] in loop() }
        t.name = "kumoro.hang-detector"
        t.qualityOfService = .utility
        t.start()
    }

    private func loop() {
        while true {
            let answered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { answered.signal() }
            // DispatchTime is uptime, so sleeping the Mac isn't mistaken for a hang.
            if answered.wait(timeout: .now() + Self.threshold) == .timedOut {
                let start = DispatchTime.now()
                let during = currentActivity
                Log.app.fault("hang: main thread blocked for over 500 ms during=\(during, privacy: .public)")
                LastRun.markHung(during: during)
                answered.wait()
                LastRun.clearHung()
                let ms = Int(Self.threshold * 1000) + Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { AppState.shared.record("hang", "ms=\(ms) during=\(during)") }
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }
}
