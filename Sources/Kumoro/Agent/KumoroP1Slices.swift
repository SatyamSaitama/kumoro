import Foundation

// MARK: - G1.1: Task checkpoint & queue

struct KumoroCheckpointStep: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    var sensitive: Bool = false
    var valueSummary: String? = nil
}

struct KumoroTaskCheckpoint: Codable, Equatable, Sendable {
    private(set) var revision: Int = 0
    private(set) var verifiedStepIDs: [String] = []
    private(set) var pendingProofStepID: String? = nil
    private(set) var parameters: [String: String] = [:] // e.g., ["currency": "INR"]
    private(set) var sensitiveKeys: Set<String> = []
    private(set) var queued: [KumoroQueuedTask] = []
    private(set) var paused = false
    private(set) var stopped = false
    private(set) var requiresReselection = false

    mutating func markVerified(_ step: KumoroCheckpointStep) {
        if !verifiedStepIDs.contains(step.id) {
            verifiedStepIDs.append(step.id)
        }
        if pendingProofStepID == step.id {
            pendingProofStepID = nil
        }
        revision &+= 1
    }

    mutating func markPendingProof(stepID: String) {
        pendingProofStepID = stepID
        revision &+= 1
    }

    mutating func updateParameter(_ key: String, value: String, sensitive: Bool = false) {
        parameters[key] = value
        if sensitive { sensitiveKeys.insert(key) }
        revision &+= 1
    }

    mutating func enqueue(_ text: String, sensitive: Bool = false) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        queued.append(KumoroQueuedTask(text: clean, sensitive: sensitive))
    }

    mutating func removeQueued(id: UUID) {
        queued.removeAll { $0.id == id }
    }

    mutating func reorderQueued(from: Int, to: Int) {
        guard queued.indices.contains(from), (0...queued.count).contains(to) else { return }
        let item = queued.remove(at: from)
        let dest = min(queued.count, max(0, to > from ? to - 1 : to))
        queued.insert(item, at: dest)
    }

    /// Privacy pause purges sensitive parameters and queued payloads and demands re-selection before resuming.
    mutating func pause(purgeSensitive: Bool = true) {
        paused = true
        if purgeSensitive {
            let hadSensitive = !sensitiveKeys.isEmpty || queued.contains(where: \.sensitive)
            for key in sensitiveKeys { parameters.removeValue(forKey: key) }
            sensitiveKeys.removeAll()
            queued.removeAll(where: \.sensitive)
            if hadSensitive { requiresReselection = true }
        }
        revision &+= 1
    }

    mutating func stop() {
        stopped = true
        paused = false
        revision &+= 1
    }

    mutating func resumeQueue() {
        guard !stopped, !requiresReselection else { return }
        paused = false
    }

    mutating func acknowledgeReselection() {
        requiresReselection = false
    }

    /// Resumes strictly with unverified steps so rows are NEVER duplicated.
    /// Blocked when stopped or when purged sensitive context still needs re-selection.
    mutating func remainingSteps(from planned: [KumoroCheckpointStep]) -> [KumoroCheckpointStep]? {
        guard !stopped, !requiresReselection else { return nil }
        paused = false
        let done = Set(verifiedStepIDs)
        return planned.filter { !done.contains($0.id) }
    }

    /// Only Stop prevents automatic dequeue.
    mutating func dequeueNextIfAllowed() -> KumoroQueuedTask? {
        guard !stopped, !paused, !requiresReselection, !queued.isEmpty else { return nil }
        return queued.removeFirst()
    }

    func summary(totalPlanned: Int) -> String {
        let state = stopped ? "Stopped" : paused ? "Paused" : "Active"
        let currencyNote = parameters["currency"].map { " · currency \($0)" } ?? ""
        let pendingNote = pendingProofStepID.map { " · awaiting proof (\($0))" } ?? ""
        return "\(state): Completed \(verifiedStepIDs.count) of \(totalPlanned) steps\(currencyNote)\(pendingNote) · \(queued.count) queued."
    }
}

// MARK: - G1.2: Browser choice & recovery

struct KumoroBrowserTab: Equatable, Sendable {
    let browserBundleID: String
    let windowID: UInt32
    let tabID: String
    let title: String
    let url: String
    let loaded: Bool
    let visibleError: String?
}

struct KumoroBrowserChoice: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case bound(KumoroBrowserTab)
        case askDuplicateTab(question: String, tabs: [KumoroBrowserTab])
        case connectionError(message: String, canRetry: Bool, restartService: Bool) // restartService is always false
        case loadingPending(KumoroBrowserTab)
        case notFound(String)
    }

    /// Detects mid-task browser switches such as "Chrome instead" / "use Safari".
    static func requestedBrowserOverride(in text: String) -> String? {
        let norm = KumoroControlMatcher.normalize(text)
        if norm.contains("chrome instead") || norm.contains("use chrome") || norm.contains("in chrome") || norm.contains("open chrome") {
            return "com.google.Chrome"
        }
        if norm.contains("safari instead") || norm.contains("use safari") || norm.contains("in safari") || norm.contains("open safari") {
            return "com.apple.Safari"
        }
        return nil
    }

    static func resolve(
        browserBundleID: String,
        targetURLPrefix: String,
        tabs: [KumoroBrowserTab]
    ) -> Outcome {
        let inBrowser = tabs.filter { $0.browserBundleID == browserBundleID }
        let matching = inBrowser.filter { $0.url.lowercased().hasPrefix(targetURLPrefix.lowercased()) }
        if matching.isEmpty {
            return .notFound("No tab matching \(targetURLPrefix) found in \(browserBundleID).")
        }
        if matching.count > 1 {
            return .askDuplicateTab(
                question: "Found \(matching.count) tabs for \(targetURLPrefix). Which tab should I use?",
                tabs: matching
            )
        }
        let tab = matching[0]
        if let err = tab.visibleError, !err.isEmpty {
            // Report connection failure and offer retry — NEVER restart a service.
            return .connectionError(message: err, canRetry: true, restartService: false)
        }
        if !tab.loaded {
            return .loadingPending(tab)
        }
        return .bound(tab)
    }
}

// MARK: - G1.3: Receipt to draft (high-res field review, ambiguity, totals, zero submit)

struct KumoroReceiptField: Equatable, Identifiable, Sendable {
    let id: String // e.g., "merchant", "date", "subtotal", "tax", "total"
    let sourceRegion: CGRect // normalized high-res crop region
    let rawText: String
    let normalizedValue: String
    let confidence: Double
    let ambiguous: Bool
    var uncertain: Bool { confidence < 0.85 || ambiguous }
    var filledInDraft: Bool = false
    var skippedByUser: Bool = false
}

struct KumoroReceiptDraft: Equatable, Sendable {
    let localeIdentifier: String
    let currencyCode: String
    private(set) var fields: [KumoroReceiptField]
    private(set) var submitted = false // Always separate from drafting!

    var missingRequiredFields: [String] {
        let required = ["merchant", "date", "total"]
        return required.filter { req in
            !(fields.first { $0.id == req }?.filledInDraft ?? false)
        }
    }

    var uncertainFields: [KumoroReceiptField] {
        fields.filter(\.uncertain)
    }

    /// Detects locale-ambiguous slash dates like "04/05/2026" where both parts are <= 12.
    static func isAmbiguousDate(_ raw: String) -> Bool {
        let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: "/")
        guard parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]) else { return false }
        return (1...12).contains(a) && (1...12).contains(b) && a != b
    }

    /// Validates subtotal + tax == total within 0.01 rounding tolerance.
    func totalsValid() -> Bool {
        func numeric(_ id: String) -> Double? {
            guard let raw = fields.first(where: { $0.id == id })?.normalizedValue else { return nil }
            let cleaned = raw.filter { $0.isNumber || $0 == "." || $0 == "-" }
            return Double(cleaned)
        }
        guard let subtotal = numeric("subtotal"), let total = numeric("total") else { return false }
        let tax = numeric("tax") ?? 0
        return abs((subtotal + tax) - total) <= 0.01
    }

    mutating func fillField(id: String) -> Bool {
        guard let idx = fields.firstIndex(where: { $0.id == id }), !fields[idx].skippedByUser else { return false }
        fields[idx].filledInDraft = true
        return true
    }

    /// User Skip preserves already-filled edits and never submits.
    mutating func skipField(id: String) {
        guard let idx = fields.firstIndex(where: { $0.id == id }) else { return }
        fields[idx].skippedByUser = true
    }

    func draftSummary() -> String {
        let filled = fields.filter(\.filledInDraft).count
        let missing = missingRequiredFields.joined(separator: ", ")
        let submitNote = submitted ? "Submitted." : "Nothing submitted."
        if missing.isEmpty {
            return "\(filled) of \(fields.count) fields filled. \(submitNote)"
        }
        return "\(filled) of \(fields.count) fields filled. Missing: \(missing). \(submitNote)"
    }
}

extension KumoroReceiptDraft {
    /// Use the original clean capture, never the numbered planner preview.
    /// Recognition is a suggestion. No inferred value authorizes a write.
    static func review(_ lines: [ScreenElement], locale: Locale = .current) -> Self {
        let labels = ["merchant", "date", "city", "subtotal", "tax", "total"]
        let fields = labels.compactMap { label -> KumoroReceiptField? in
            let matches = lines.filter {
                let word = $0.text.lowercased().prefix(while: { $0.isLetter })
                return word == label
            }
            guard matches.count == 1, let line = matches.first else { return nil }
            var region = line.rect
            var value = String(line.text.dropFirst(label.count)).trimmingCharacters(in: CharacterSet(charactersIn: ": \t"))
            if value.isEmpty {
                let neighbors = lines.filter { $0.rect.minX >= line.rect.maxX && abs($0.rect.midY - line.rect.midY) < line.rect.height / 2 }
                guard neighbors.count == 1, let cell = neighbors.first else { return nil }
                value = cell.text
                region = region.union(cell.rect)
            }
            guard !value.isEmpty, !KumoroGate.looksLikeSecret(value) else { return nil }
            let amount = ["subtotal", "tax", "total"].contains(label)
            var normalized = value
            if amount {
                let formatter = NumberFormatter()
                formatter.locale = locale
                formatter.numberStyle = .decimal
                let raw = value.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "$€£₹¥")))
                guard !raw.isEmpty, raw.allSatisfy({ $0.isNumber || ".,-   ".contains($0) }),
                      let number = formatter.number(from: raw) else { return nil }
                normalized = number.stringValue
            }
            return .init(id: label, sourceRegion: region, rawText: value, normalizedValue: normalized,
                         confidence: 0, ambiguous: label == "date" && isAmbiguousDate(value))
        }
        return Self(localeIdentifier: locale.identifier, currencyCode: locale.currency?.identifier ?? "", fields: fields)
    }
}
