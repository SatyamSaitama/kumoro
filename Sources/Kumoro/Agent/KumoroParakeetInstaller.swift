import CryptoKit
import Foundation

/// Sets the natural voice up on a Mac that has nothing but Kumoro: a private Python, the exact packages (pinned and
/// checked by SHA-256), Parakeet to hear with and Kokoro to speak with. Stopped halfway, the next run carries on from what's already here.
final class KumoroParakeetInstaller: @unchecked Sendable {
    static let shared = KumoroParakeetInstaller()

    enum Stage: Equatable, Sendable {
        case tools, packages(Double), model(Double), checking, speaking

        var line: String {
            switch self {
            case .tools: "Getting the voice tools"
            case .packages: "Installing the voice engine"
            case .model: "Downloading the listening model"
            case .checking: "Checking that it works"
            case .speaking: "Downloading the speaking voice"
            }
        }
        /// How far the whole install is, by what each part usually takes, so one bar runs from start to end.
        var overall: Double {
            switch self {
            case .tools: 0.02
            case .packages(let part): 0.04 + 0.21 * part
            case .model(let part): 0.25 + 0.58 * part
            case .checking: 0.84
            case .speaking: 0.9
            }
        }
    }

    enum Outcome: Equatable, Sendable { case ready, failed(String), cancelled }

    static let uvURL = URL(string: "https://github.com/astral-sh/uv/releases/download/0.14.0/uv-aarch64-apple-darwin.tar.gz")!
    static let uvSHA = "9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1"
    /// What the pinned model takes on disk, for the percentage.
    static let modelBytes: Double = 2_509_000_000
    /// The packages, downloaded and then installed.
    static let packageBytes: Double = 1_380_000_000
    /// Model, packages, and room to unpack them.
    static let neededBytes: Int64 = 5_000_000_000

    private static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kumoro", isDirectory: true)
    }
    private static var tools: URL { support.appendingPathComponent("parakeet-tools", isDirectory: true) }
    private static var requirements: URL? { Bundle.main.url(forResource: "parakeet-requirements", withExtension: "txt") ?? {
        let dev = KumoroParakeet.script.deletingLastPathComponent().appendingPathComponent("parakeet-requirements.txt")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }() }

    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    /// Quitting stops the download too, so it can't run on unseen or meet its own second copy after a restart.
    func cancel() {
        lock.withLock {
            cancelled = true
            if process?.isRunning == true { process?.terminate() }
        }
    }

    static func matches(_ data: Data, sha256: String) -> Bool {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256
    }

    func install(progress: @escaping @Sendable (Stage) -> Void) async -> Outcome {
        lock.withLock { cancelled = false }
        do {
            // An environment made by hand, or by an earlier run, is used as it is.
            if !FileManager.default.isExecutableFile(atPath: KumoroParakeet.python.path) || KumoroParakeet.python.path.hasPrefix(KumoroParakeet.ownEnvironment.path) {
                try Self.checkSpace()
                progress(.tools)
                let uv = try await Self.uv()
                progress(.packages(0))
                let meter = Self.meter { progress(.packages(min(1, Double(Self.size(of: [Self.tools.appendingPathComponent("cache"), KumoroParakeet.ownEnvironment])) / Self.packageBytes))) }
                defer { meter.cancel() }
                try await makeEnvironment(uv)
            }
            return try await fetchModel(progress)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return lock.withLock { cancelled } ? .cancelled : .failed(error.localizedDescription)
        }
    }

    private struct Problem: LocalizedError { var errorDescription: String? }

    private static func checkSpace() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
              free < neededBytes else { return }
        throw Problem(errorDescription: "The natural voice needs about 5 GB of free space. Free some up, then try again.")
    }

    private static func uv() async throws -> URL {
        let fm = FileManager.default
        let folder = tools.appendingPathComponent(String(uvSHA.prefix(12)), isDirectory: true), uv = folder.appendingPathComponent("uv")
        if fm.isExecutableFile(atPath: uv.path) { return uv }
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(from: uvURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            data = body
        } catch { throw Problem(errorDescription: "The voice tools couldn’t download. Check the internet connection, then try again.") }
        guard matches(data, sha256: uvSHA) else {
            throw Problem(errorDescription: "The voice tools didn’t match what Kumoro expects, so they weren’t used. Try again later.")
        }
        let unpack = tools.appendingPathComponent("unpack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: unpack, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: unpack) }
        let archive = unpack.appendingPathComponent("uv.tar.gz")
        try data.write(to: archive)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", unpack.path, "--strip-components", "1"]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw Problem(errorDescription: "The voice tools couldn’t be unpacked. Try again.") }
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.moveItem(at: unpack.appendingPathComponent("uv"), to: uv)
        return uv
    }

    private func makeEnvironment(_ uv: URL) async throws {
        guard let requirements = Self.requirements else { throw Problem(errorDescription: "This copy of Kumoro is missing a file. Install it again.") }
        // Its own Python, cache and settings: nothing on the Mac is changed, and nothing the user set up for uv applies.
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("UV_") && !$0.key.hasPrefix("PYTHON") && !$0.key.hasPrefix("PIP_") && $0.key != "VIRTUAL_ENV" }
        env["UV_PYTHON_INSTALL_DIR"] = Self.tools.appendingPathComponent("python").path
        env["UV_CACHE_DIR"] = Self.tools.appendingPathComponent("cache").path
        env["UV_NO_CONFIG"] = "1"
        env["UV_NO_PROGRESS"] = "1"
        env["UV_PYTHON_PREFERENCE"] = "only-managed"
        env["UV_PYTHON_INSTALL_BIN"] = "0"
        let folder = KumoroParakeet.ownEnvironment
        if !FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent("bin/python").path) {
            let made = try await run(uv, ["venv", "--clear", "--python", "3.12", folder.path], env)
            guard made.code == 0 else { throw Self.failure(made.detail) }
        }
        let added = try await run(uv, ["pip", "install", "--python", folder.appendingPathComponent("bin/python").path, "--require-hashes", "--no-deps",
                                       "--only-binary", ":all:", "-r", requirements.path], env)
        guard added.code == 0 else { throw Self.failure(added.detail) }
        try? FileManager.default.removeItem(at: Self.tools.appendingPathComponent("cache"))
    }

    private static func failure(_ detail: String?) -> Problem {
        Problem(errorDescription: "The voice engine couldn’t install. Check the internet connection, then try again." + (detail.map { " (\($0.prefix(160)))" } ?? ""))
    }

    private func fetchModel(_ progress: @escaping @Sendable (Stage) -> Void) async throws -> Outcome {
        let look: @Sendable () -> Void = {
            let part = min(1, Double(KumoroParakeet.downloadedBytes()) / Self.modelBytes)
            progress(part >= 0.995 ? .checking : .model(part))
        }
        look()
        let meter = Self.meter(look)
        defer { meter.cancel() }
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_DISABLE_XET"] = "1"
        env["HF_HUB_DOWNLOAD_TIMEOUT"] = "90"
        env["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
        let result = try await run(KumoroParakeet.python, ["-I", KumoroParakeet.script.path, "--install"], env)
        if result.code == 0, FileManager.default.fileExists(atPath: KumoroParakeet.ownEnvironment.path) {
            try Data().write(to: KumoroParakeet.finishedMark)
        }
        if result.code == 0 { KumoroParakeet.forgetFailure() }
        guard result.code == 0 else { return .failed(KumoroParakeet.installProblem(code: result.code, detail: result.detail)) }
        meter.cancel()
        progress(.speaking)
        guard let speaker = Bundle.main.url(forResource: "kokoro_server", withExtension: "py") ?? Optional(KumoroParakeet.script.deletingLastPathComponent().appendingPathComponent("kokoro_server.py")) else { return .ready }
        let voice = try await run(KumoroParakeet.python, ["-I", speaker.path, "--install"], env)
        guard voice.code == 0 else { return .failed("The speaking voice couldn’t download. Check the internet connection, then try again.") }
        if FileManager.default.fileExists(atPath: KumoroParakeet.ownEnvironment.path) { try Data().write(to: KumoroParakeet.speaksMark) }
        return .ready
    }

    private static func meter(_ look: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { look() }
            }
        }
    }

    private static func size(of folders: [URL]) -> Int64 {
        folders.reduce(0) { total, folder in
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
            return total + (files?.reduce(Int64(0)) { $0 + Int64((try? ($1 as? URL)?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } ?? 0)
        }
    }

    private func run(_ tool: URL, _ arguments: [String], _ env: [String: String]) async throws -> (code: Int32, detail: String?) {
        let p = Process(), errors = Pipe()
        p.executableURL = tool
        p.arguments = arguments
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errors
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try p.run()
            process = p
        }
        let data = await Task.detached(priority: .utility) { () -> Data in
            // Drain before waiting so a chatty download can't fill the pipe and stall.
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return data
        }.value
        let stopped = lock.withLock { process = nil; return cancelled }
        if stopped { throw CancellationError() }
        return (p.terminationStatus, KumoroParakeet.lastLine(data))
    }
}
