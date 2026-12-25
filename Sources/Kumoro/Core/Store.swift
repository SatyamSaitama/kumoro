import Foundation
import OSLog
import Security

enum Log {
    // Operational logging only: event names, counts and hosts. Never prompt, audio or screen content.
    static let app = Logger(subsystem: "dev.kumoro", category: "app")
    static let store = Logger(subsystem: "dev.kumoro", category: "store")
    static let model = Logger(subsystem: "dev.kumoro", category: "model")
}

/// JSON files in ~/Library/Application Support/Kumoro, owner-only permissions.
final class Store {
    let dir: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("Kumoro", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    func url(_ name: String) -> URL { dir.appendingPathComponent(name + ".json") }

    func data(_ name: String) -> Data? { try? Data(contentsOf: url(name)) }

    func load<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        guard let d = data(name) else { return nil }
        return try Store.decoder.decode(T.self, from: d)
    }

    func save<T: Encodable>(_ value: T, _ name: String) {
        do {
            let d = try Store.encoder.encode(value)
            try d.write(to: url(name), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(name).path)
        } catch {
            Log.store.error("save failed file=\(name, privacy: .public)")
        }
    }

    func remove(_ name: String) { try? FileManager.default.removeItem(at: url(name)) }

    /// Moves an unreadable file aside so the user's data isn't overwritten by defaults.
    func quarantine(_ name: String) {
        let dest = dir.appendingPathComponent("\(name).invalid-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url(name), to: dest)
    }

    func export(to folder: URL, names: [String]) throws {
        for n in names where FileManager.default.fileExists(atPath: url(n).path) {
            let dest = folder.appendingPathComponent(n + ".json")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url(n), to: dest)
        }
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// API keys for providers: one file per provider that only your macOS account can read (0600, in the same 0700 private
/// folder as your instructions), never in settings.json, logs, chat history or exports. No keychain, so no password
/// prompt on every request after each rebuild.
enum ProviderKeys {
    nonisolated(unsafe) private static var cache: [UUID: String] = [:]
    private static let lock = NSLock()

    static var folder: URL { PrivateInstructions.folder.appendingPathComponent("keys", isDirectory: true) }
    private static func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".key") }

    static func get(_ id: UUID) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let k = cache[id] { return k }
        if let k = try? String(contentsOf: file(id), encoding: .utf8), !k.isEmpty { cache[id] = k; return k }
        return nil
    }

    static func set(_ secret: String, for id: UUID) {
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { delete(id); return }
        lock.lock(); defer { lock.unlock() }
        if write(key, id) { cache[id] = key }
    }

    static func delete(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        cache[id] = nil
        try? FileManager.default.removeItem(at: file(id))
    }

    private static func write(_ key: String, _ id: UUID) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: PrivateInstructions.folder.path)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try Data(key.utf8).write(to: file(id), options: [.atomic])
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(id).path)
            var url = PrivateInstructions.folder
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

}

/// Your own instructions for the model: a plain text file only your macOS account can read (0600, in a 0700 folder),
/// outside the project, never in settings.json, logs, chat history or exports. No keychain, so no password prompts.
///
enum PrivateInstructions {
    nonisolated(unsafe) static var folder: URL = {
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kumoro/private", isDirectory: true)
    }()
    static var file: URL { folder.appendingPathComponent("instructions.txt") }


    static func load() -> String {
        if let text = try? String(contentsOf: file, encoding: .utf8) { return text }
        return ""
    }

    @discardableResult
    static func save(_ text: String) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            try Data(trimmed.utf8).write(to: file, options: [.atomic])
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            // Keep it out of Time Machine / iCloud-style backups of the app folder.
            var url = folder
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

}
