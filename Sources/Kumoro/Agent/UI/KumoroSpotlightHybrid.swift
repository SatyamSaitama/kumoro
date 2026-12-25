import Foundation

// MARK: - Instant Unit, Base, Timestamp & Utility Answers (Zero AI Calls)

struct KumoroInlineAnswer: Equatable, Sendable {
    let label: String
    let value: String
    let detail: String?
}

enum KumoroQuickConverter {
    private enum UnitCategory: Equatable {
        case length, mass, volume, data, time, temperature
    }

    private struct UnitDef {
        let category: UnitCategory
        let symbol: String
        let factorToBase: Double   // ignored for temperature
    }

    private static let units: [String: UnitDef] = {
        var m: [String: UnitDef] = [:]
        func add(_ names: [String], _ cat: UnitCategory, _ symbol: String, _ factor: Double) {
            for n in names { m[n] = UnitDef(category: cat, symbol: symbol, factorToBase: factor) }
        }
        // Length (base: meter)
        add(["mm", "millimeter", "millimeters"], .length, "mm", 0.001)
        add(["cm", "centimeter", "centimeters"], .length, "cm", 0.01)
        add(["m", "meter", "meters", "metre", "metres"], .length, "m", 1.0)
        add(["km", "kilometer", "kilometers", "kilometre", "kilometres"], .length, "km", 1000.0)
        add(["in", "inch", "inches"], .length, "in", 0.0254)
        add(["ft", "foot", "feet"], .length, "ft", 0.3048)
        add(["yd", "yard", "yards"], .length, "yd", 0.9144)
        add(["mi", "mile", "miles"], .length, "mi", 1609.344)
        // Mass (base: gram)
        add(["mg", "milligram", "milligrams"], .mass, "mg", 0.001)
        add(["g", "gram", "grams"], .mass, "g", 1.0)
        add(["kg", "kilogram", "kilograms", "kilo", "kilos"], .mass, "kg", 1000.0)
        add(["oz", "ounce", "ounces"], .mass, "oz", 28.349523125)
        add(["lb", "lbs", "pound", "pounds"], .mass, "lb", 453.59237)
        // Volume (base: milliliter)
        add(["ml", "milliliter", "milliliters"], .volume, "mL", 1.0)
        add(["l", "liter", "liters", "litre", "litres"], .volume, "L", 1000.0)
        add(["cup", "cups"], .volume, "cups", 236.5882365)
        add(["gal", "gallon", "gallons"], .volume, "gal", 3785.411784)
        // Data (base: byte, 1024-based)
        add(["b", "byte", "bytes"], .data, "B", 1.0)
        add(["kb", "kilobyte", "kilobytes"], .data, "KB", 1024.0)
        add(["mb", "megabyte", "megabytes"], .data, "MB", 1024.0 * 1024.0)
        add(["gb", "gigabyte", "gigabytes"], .data, "GB", 1024.0 * 1024.0 * 1024.0)
        add(["tb", "terabyte", "terabytes"], .data, "TB", 1024.0 * 1024.0 * 1024.0 * 1024.0)
        // Time (base: second)
        add(["ms", "millisecond", "milliseconds"], .time, "ms", 0.001)
        add(["s", "sec", "secs", "second", "seconds"], .time, "s", 1.0)
        add(["min", "mins", "minute", "minutes"], .time, "min", 60.0)
        add(["h", "hr", "hrs", "hour", "hours"], .time, "hr", 3600.0)
        add(["d", "day", "days"], .time, "days", 86400.0)
        add(["wk", "week", "weeks"], .time, "weeks", 604800.0)
        // Temperature
        add(["c", "°c", "celsius"], .temperature, "°C", 1.0)
        add(["f", "°f", "fahrenheit"], .temperature, "°F", 1.0)
        add(["k", "kelvin"], .temperature, "K", 1.0)
        return m
    }()

    static func evaluate(_ raw: String, now: Date = Date()) -> KumoroInlineAnswer? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { return nil }
        let lower = trimmed.lowercased()

        // Quick developer/utility commands
        switch lower {
        case "uuid":
            return KumoroInlineAnswer(label: "UUID v4", value: UUID().uuidString, detail: "Press ↵ to copy")
        case "now", "epoch", "timestamp":
            let epoch = Int64(now.timeIntervalSince1970)
            let iso = ISO8601DateFormatter().string(from: now)
            return KumoroInlineAnswer(label: "Unix Timestamp", value: "\(epoch)", detail: iso)
        case "date", "today":
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd · EEE, MMM d, yyyy"
            let value = df.string(from: now)
            return KumoroInlineAnswer(label: "Today", value: value, detail: "Press ↵ to copy")
        default:
            break
        }

        // Unix timestamp decoder: "unix 1700000000" or "epoch 1700000000000"
        if let m = matchRegex(trimmed, pattern: #"(?i)^(?:unix|epoch|ts)\s+(\d{9,13})$"#), let rawNum = Double(m[1]) {
            let seconds = m[1].count >= 12 ? rawNum / 1000.0 : rawNum
            let d = Date(timeIntervalSince1970: seconds)
            let iso = ISO8601DateFormatter().string(from: d)
            let local = DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .medium)
            return KumoroInlineAnswer(label: "Timestamp", value: iso, detail: local)
        }

        // Number base conversions: "255 to hex", "0xff to dec", "42 to bin"
        if let m = matchRegex(lower, pattern: #"^(0x[0-9a-f]+|0b[01]+|\d+)\s+(?:to|in|as)\s+(hex|dec|decimal|bin|binary|oct|octal)$"#) {
            let src = m[1], target = m[2]
            let parsed: Int64?
            if src.hasPrefix("0x") { parsed = Int64(src.dropFirst(2), radix: 16) }
            else if src.hasPrefix("0b") { parsed = Int64(src.dropFirst(2), radix: 2) }
            else { parsed = Int64(src, radix: 10) }
            guard let n = parsed else { return nil }
            switch target {
            case "hex": return KumoroInlineAnswer(label: "Hex", value: "0x" + String(n, radix: 16, uppercase: true), detail: "Decimal \(n)")
            case "dec", "decimal": return KumoroInlineAnswer(label: "Decimal", value: "\(n)", detail: "0x" + String(n, radix: 16, uppercase: true))
            case "bin", "binary": return KumoroInlineAnswer(label: "Binary", value: "0b" + String(n, radix: 2), detail: "Decimal \(n)")
            case "oct", "octal": return KumoroInlineAnswer(label: "Octal", value: "0o" + String(n, radix: 8), detail: "Decimal \(n)")
            default: break
            }
        }

        // Physical / data / time unit conversions: "100 km to mi", "72 f to c", "2.5 gb in mb"
        if let m = matchRegex(lower, pattern: #"^(-?\d[\d,]*(?:\.\d+)?)\s*([°a-z]+)\s+(?:to|in|as)\s+([°a-z]+)$"#) {
            let numStr = m[1].replacingOccurrences(of: ",", with: "")
            guard let val = Double(numStr), val.isFinite,
                  let from = units[m[2]], let to = units[m[3]],
                  from.category == to.category else { return nil }
            let result: Double
            if from.category == .temperature {
                let celsius: Double
                switch from.symbol {
                case "°C": celsius = val
                case "°F": celsius = (val - 32.0) * 5.0 / 9.0
                case "K": celsius = val - 273.15
                default: return nil
                }
                switch to.symbol {
                case "°C": result = celsius
                case "°F": result = celsius * 9.0 / 5.0 + 32.0
                case "K": result = celsius + 273.15
                default: return nil
                }
            } else {
                result = (val * from.factorToBase) / to.factorToBase
            }
            guard result.isFinite else { return nil }
            let formatted = formatNumber(result)
            return KumoroInlineAnswer(
                label: "\(formatNumber(val)) \(from.symbol) → \(to.symbol)",
                value: "\(formatted) \(to.symbol)",
                detail: "Press ↵ to copy"
            )
        }

        return nil
    }

    private static func formatNumber(_ value: Double) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.maximumFractionDigits = abs(value) >= 100 ? 2 : 4
        nf.minimumFractionDigits = 0
        nf.usesGroupingSeparator = true
        return nf.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static func matchRegex(_ s: String, pattern: String) -> [String]? {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { idx in
            let r = m.range(at: idx)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }
}

// MARK: - Raycast-Style Web Search Bangs (g, yt, gh, w, ddg, so)

struct KumoroWebBang: Equatable, Sendable {
    let id: String
    let provider: String
    let query: String
    let url: URL
    let symbol: String
    let isExplicitPrefix: Bool
}

enum KumoroWebBangs {
    private struct Engine {
        let prefix: String
        let name: String
        let symbol: String
        let baseURL: String
        let queryParam: String
    }

    private static let engines: [Engine] = [
        .init(prefix: "g", name: "Google", symbol: "magnifyingglass", baseURL: "https://www.google.com/search", queryParam: "q"),
        .init(prefix: "yt", name: "YouTube", symbol: "play.rectangle", baseURL: "https://www.youtube.com/results", queryParam: "search_query"),
        .init(prefix: "gh", name: "GitHub", symbol: "chevron.left.forwardslash.chevron.right", baseURL: "https://github.com/search", queryParam: "q"),
        .init(prefix: "w", name: "Wikipedia", symbol: "book", baseURL: "https://en.wikipedia.org/w/index.php", queryParam: "search"),
        .init(prefix: "ddg", name: "DuckDuckGo", symbol: "globe", baseURL: "https://duckduckgo.com/", queryParam: "q"),
        .init(prefix: "so", name: "Stack Overflow", symbol: "questionmark.bubble", baseURL: "https://stackoverflow.com/search", queryParam: "q")
    ]

    static func parseExplicit(_ raw: String) -> KumoroWebBang? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !KumoroRaycastValidation.containsSecret(trimmed) else { return nil }
        guard let space = trimmed.firstIndex(where: \.isWhitespace) else { return nil }
        let prefix = trimmed[..<space].lowercased()
        let query = trimmed[trimmed.index(after: space)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let eng = engines.first(where: { $0.prefix == prefix }) else { return nil }
        guard let url = buildURL(eng, query: query) else { return nil }
        return KumoroWebBang(id: "web.\(eng.prefix)", provider: eng.name, query: query, url: url, symbol: eng.symbol, isExplicitPrefix: true)
    }

    static func fallbackGoogle(_ raw: String) -> KumoroWebBang? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, !KumoroRaycastValidation.containsSecret(trimmed) else { return nil }
        guard let eng = engines.first, let url = buildURL(eng, query: trimmed) else { return nil }
        return KumoroWebBang(id: "web.fallback.g", provider: eng.name, query: trimmed, url: url, symbol: eng.symbol, isExplicitPrefix: false)
    }

    private static func buildURL(_ eng: Engine, query: String) -> URL? {
        guard var comps = URLComponents(string: eng.baseURL) else { return nil }
        comps.queryItems = [URLQueryItem(name: eng.queryParam, value: query)]
        return comps.url
    }
}

// MARK: - Safe, Fast Spotlight File Search (mdfind scoped to user folders)

struct KumoroFileEntry: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    let name: String
    let url: URL
    let folderSummary: String
    let isDirectory: Bool
}

enum KumoroFileSearch {
    /// Parses explicit `f <query>` or `file <query>` prefix; returns `(query, isExplicit)`.
    static func parseQuery(_ raw: String) -> (query: String, isExplicit: Bool)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        for prefix in ["f ", "file ", "files "] where lower.hasPrefix(prefix) {
            let q = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return q.count >= 2 ? (q, true) : nil
        }
        guard trimmed.count >= 2, trimmed.count <= 48 else { return nil }
        return (trimmed, false)
    }

    static func defaultRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0, isDirectory: true) }
    }

    /// Queries macOS Spotlight (`mdfind`) strictly within opted-in safe user folders, excluding hidden/secret paths.
    static func search(query rawQuery: String, roots: [URL] = defaultRoots(), limit: Int = 8) -> [KumoroFileEntry] {
        let clean = rawQuery
            .replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2, clean.count <= 60 else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let existingRoots = roots.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existingRoots.isEmpty else { return [] }

        var args: [String] = []
        for r in existingRoots { args += ["-onlyin", r.path] }
        args.append("kMDItemFSName == '*\(clean)*'cd")

        let proc = Process()
        let out = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        proc.arguments = args
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
        } catch {
            return []
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return [] }

        let forbiddenFragments = ["/.ssh/", "/.gnupg/", "/.aws/", "/Library/", ".env"]
        var results: [KumoroFileEntry] = []
        var seen = Set<String>()
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let path = String(line)
            guard !seen.contains(path),
                  !path.contains("/."),
                  !forbiddenFragments.contains(where: { path.contains($0) }) else { continue }
            seen.insert(path)
            let url = URL(fileURLWithPath: path)
            guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  vals.isSymbolicLink != true else { continue }
            let parent = url.deletingLastPathComponent().path
            let summary = parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
            results.append(KumoroFileEntry(
                name: url.lastPathComponent,
                url: url,
                folderSummary: summary,
                isDirectory: vals.isDirectory == true
            ))
            if results.count >= limit { break }
        }
        return results
    }
}
