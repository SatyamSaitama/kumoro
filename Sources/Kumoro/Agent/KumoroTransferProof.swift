import Foundation

/// Structured reason explaining why the deterministic transfer route declined a request.
enum KumoroTransferDeclineReason: String, Error, Equatable, Sendable {
    case notTransferPhrase = "not_transfer_phrase"
    case missingSourceLabel = "missing_source_label"
    case missingFile = "missing_file"
    case missingField = "missing_field"
    case missingPage = "missing_page"
    case missingBrowser = "missing_browser"
    case ambiguousContext = "ambiguous_context"
    case secretFieldOrValue = "secret_field_or_value"
    case multilineValue = "multiline_value"
    case compoundInstruction = "compound_instruction"
}

/// Authorized context snapshot used only to resolve omitted transfer details when unique.
struct KumoroTransferContext: Equatable, Sendable {
    var openTextEditFiles: [String] = []
    var activeBrowsers: [String] = [] // bundle IDs: com.google.Chrome, com.apple.Safari
    var activePageTitles: [String: [String]] = [:] // bundle ID -> visible page titles
    var activeFields: [String: [String]] = [:] // page title -> field labels
}

enum KumoroTransferResolution: Equatable, Sendable {
    case resolved(KumoroTransferCommand)
    case ask(question: String, reason: KumoroTransferDeclineReason)
    case declined(KumoroTransferDeclineReason)
}

/// Independent receipt bound strictly to a randomized value and a single run token.
struct KumoroReceipt: Equatable, Codable, Sendable {
    var runToken: String
    var value: String
    var requestID: Int
    var acceptedAt: TimeInterval
}

/// In-process synthetic server ledger for deterministic X01 / X20 transfer proof tests.
/// Tracks request count, enforces single-submit visibility, and simulates delayed/dropped/duplicate/stale receipts.
final class KumoroMockReceiptServer {
    enum Mode: Equatable {
        case immediate
        case delayed(seconds: TimeInterval)
        case dropped
        case duplicateLooking
        case stalePreviousRun(oldToken: String, oldValue: String)
        case connectionError
    }

    private(set) var requestCount = 0
    private(set) var requests: [(runToken: String, value: String, at: TimeInterval)] = []
    var mode: Mode = .immediate
    private var delivered: [KumoroReceipt] = []

    func submit(runToken: String, value: String, at now: TimeInterval) -> Result<KumoroReceipt?, Error> {
        requestCount += 1
        requests.append((runToken, value, now))
        switch mode {
        case .connectionError:
            return .failure(NSError(domain: "KumoroMockReceiptServer", code: 503,
                                    userInfo: [NSLocalizedDescriptionKey: "Connection failed"]))
        case .dropped:
            return .success(nil)
        case .immediate:
            let r = KumoroReceipt(runToken: runToken, value: value, requestID: requestCount, acceptedAt: now)
            delivered.append(r)
            return .success(r)
        case .delayed(let seconds):
            let r = KumoroReceipt(runToken: runToken, value: value, requestID: requestCount, acceptedAt: now + seconds)
            delivered.append(r)
            return .success(nil) // Not ready yet; poll `receipt(at:)` later
        case .duplicateLooking:
            let r = KumoroReceipt(runToken: runToken, value: value, requestID: requestCount, acceptedAt: now)
            delivered.append(r)
            delivered.append(r) // Same requestID appears twice on wire
            return .success(r)
        case .stalePreviousRun(let oldToken, let oldValue):
            let stale = KumoroReceipt(runToken: oldToken, value: oldValue, requestID: 0, acceptedAt: now - 60)
            delivered.append(stale)
            return .success(stale)
        }
    }

    func availableReceipts(at now: TimeInterval) -> [KumoroReceipt] {
        delivered.filter { $0.acceptedAt <= now }
    }
}

/// Explicit transfer proof state machine:
/// `sourceRead -> destinationBound -> valueReadBack -> optionalAuthorizedSubmit -> independentReceipt`
struct KumoroTransferProof: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case sourceRead(value: String, sourceID: String)
        case destinationBound(value: String, sourceID: String, windowID: UInt32, pageID: String, fieldID: String)
        case valueReadBack(value: String, sourceID: String, windowID: UInt32, pageID: String, fieldID: String)
        case awaitingSubmitApproval(value: String, sourceID: String, windowID: UInt32, pageID: String, fieldID: String)
        case submitAttempted(value: String, runToken: String, windowID: UInt32, pageID: String)
        case verified(receipt: KumoroReceipt?)
        case needsCheckResult(reason: String)
        case aborted(reason: String)
    }

    struct Identity: Equatable, Sendable {
        var sourceID: String
        var windowID: UInt32
        var pageID: String
        var fieldID: String
    }

    private(set) var phase: Phase = .idle
    let runToken: String
    private(set) var submitDispatchCount = 0
    private var submittedValue: String?

    init(runToken: String) {
        self.runToken = runToken
    }

    var canReplaySubmit: Bool { false } // Never replay an uncertain submit.

    mutating func recordSourceRead(value: String, sourceID: String) -> Bool {
        guard !value.isEmpty, !value.contains(where: \.isNewline), !KumoroGate.looksLikeSecret(value) else {
            phase = .aborted(reason: "Rejected empty, multiline, or sensitive source value.")
            return false
        }
        phase = .sourceRead(value: value, sourceID: sourceID)
        return true
    }

    mutating func bindDestination(identity: Identity) -> Bool {
        guard case .sourceRead(let value, let sourceID) = phase, identity.sourceID == sourceID else {
            phase = .aborted(reason: "Source changed before destination binding.")
            return false
        }
        phase = .destinationBound(value: value, sourceID: sourceID, windowID: identity.windowID,
                                  pageID: identity.pageID, fieldID: identity.fieldID)
        return true
    }

    mutating func confirmReadBack(observedValue: String, current: Identity) -> Bool {
        guard case .destinationBound(let value, let sourceID, let win, let page, let field) = phase else {
            phase = .aborted(reason: "Invalid transfer state for read-back.")
            return false
        }
        guard current.sourceID == sourceID, current.windowID == win, current.pageID == page, current.fieldID == field else {
            phase = .aborted(reason: "Target identity drifted before dispatch.")
            return false
        }
        guard observedValue == value else {
            phase = .aborted(reason: "Read-back value did not match transferred value.")
            return false
        }
        phase = .valueReadBack(value: value, sourceID: sourceID, windowID: win, pageID: page, fieldID: field)
        return true
    }

    mutating func completeWithoutSubmit() -> Bool {
        guard case .valueReadBack = phase else {
            phase = .aborted(reason: "Cannot complete fill without verified read-back.")
            return false
        }
        phase = .verified(receipt: nil)
        return true
    }

    mutating func requestSubmitApproval(current: Identity) -> Bool {
        guard case .valueReadBack(let value, let sourceID, let win, let page, let field) = phase else {
            phase = .aborted(reason: "Cannot submit before verified read-back.")
            return false
        }
        guard current.sourceID == sourceID, current.windowID == win, current.pageID == page, current.fieldID == field else {
            phase = .aborted(reason: "Target drifted before approval.")
            return false
        }
        phase = .awaitingSubmitApproval(value: value, sourceID: sourceID, windowID: win, pageID: page, fieldID: field)
        return true
    }

    /// Aborts on target drift before dispatch. Never permits a second submit dispatch.
    mutating func markSubmitDispatched(current: Identity) -> Bool {
        guard submitDispatchCount == 0 else {
            return false // Blocked without overwriting state or replaying submit.
        }
        guard case .awaitingSubmitApproval(let value, let sourceID, let win, let page, let field) = phase else {
            phase = .aborted(reason: "Submit requires explicit approval after read-back.")
            return false
        }
        guard current.sourceID == sourceID, current.windowID == win, current.pageID == page, current.fieldID == field else {
            phase = .aborted(reason: "Target identity drifted before submit dispatch.")
            return false
        }
        submitDispatchCount = 1
        submittedValue = value
        phase = .submitAttempted(value: value, runToken: runToken, windowID: win, pageID: page)
        return true
    }

    /// Validates independent receipts strictly against `runToken` and the randomized value.
    /// Callable both immediately after submit and later from "Check result" without replaying.
    /// Missing, stale, wrong-value, or connection-error outcomes NEVER become `.verified`.
    mutating func evaluateReceipts(_ receipts: [KumoroReceipt], connectionFailed: Bool = false) -> Bool {
        guard let value = submittedValue else { return false }
        switch phase {
        case .submitAttempted, .needsCheckResult: break
        default: return false
        }
        let token = runToken
        if connectionFailed {
            phase = .needsCheckResult(reason: "Connection error after submit attempt. Check result before retrying.")
            return false
        }
        let matching = receipts.filter { $0.runToken == token && $0.value == value }
        guard !matching.isEmpty else {
            phase = .needsCheckResult(reason: "Receipt missing or from another run. Check result.")
            return false
        }
        let uniqueRequestIDs = Set(matching.map(\.requestID))
        guard uniqueRequestIDs.count == 1, let receipt = matching.first else {
            phase = .needsCheckResult(reason: "Multiple distinct submissions detected. Check result.")
            return false
        }
        phase = .verified(receipt: receipt)
        return true
    }
}

/// Filter recovery helper for re-rendered fields, late empty results, and duplicate-typing avoidance.
enum KumoroFilterRecovery {
    struct State: Equatable, Sendable {
        var pageID: String
        var expectedQuery: String
        var inputValue: String?
        var renderedRowIDs: [String]
        var fieldReplaced: Bool
    }

    enum Action: Equatable, Sendable {
        case alreadyFiltered(rows: [String])
        case typeQuery
        case reResolveFieldInSamePage
        case waitForRows
        case stopPageChanged
    }

    static func decide(originalPageID: String, current: State, expectedRows: [String]) -> Action {
        guard current.pageID == originalPageID else { return .stopPageChanged }
        if current.fieldReplaced { return .reResolveFieldInSamePage }
        if !expectedRows.isEmpty && current.renderedRowIDs == expectedRows && current.inputValue == current.expectedQuery {
            return .alreadyFiltered(rows: current.renderedRowIDs)
        }
        if current.inputValue == current.expectedQuery {
            return .waitForRows // Late empty result: wait/poll rather than re-typing blindly.
        }
        return .typeQuery
    }
}

/// Matches tabs, sort controls, and menu items preferring exact match over similar labels,
/// supporting diacritic/case-folding and localized aliases, and skipping pre-existing desired state.
enum KumoroControlMatcher {
    struct Candidate: Equatable, Sendable {
        let id: String
        let label: String
        let selected: Bool
    }

    enum Match: Equatable, Sendable {
        case alreadySatisfied(Candidate)
        case select(Candidate)
        case ambiguous([Candidate])
        case notFound
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func match(target: String, aliases: [String] = [], in candidates: [Candidate]) -> Match {
        let needles = Set(([target] + aliases).map(normalize).filter { !$0.isEmpty })
        let exact = candidates.filter { needles.contains(normalize($0.label)) }
        if exact.count == 1 {
            return exact[0].selected ? .alreadySatisfied(exact[0]) : .select(exact[0])
        }
        if exact.count > 1 { return .ambiguous(exact) }

        let partial = candidates.filter { c in
            let norm = normalize(c.label)
            return needles.contains { norm.contains($0) }
        }
        if partial.count == 1 {
            return partial[0].selected ? .alreadySatisfied(partial[0]) : .select(partial[0])
        }
        if partial.count > 1 { return .ambiguous(partial) }
        return .notFound
    }
}

extension KumoroTransferProof {
    /// Only recognize an explicit positive result tied to both the value and
    /// the original page context. A title echo or an error isn't a receipt.
    static func matchesConfirmation(previous: String, current: String, value: String) -> Bool {
        guard previous != current, !previous.isEmpty, !value.isEmpty,
              !previous.contains(value), !value.contains(where: \.isNewline) else { return false }
        let tokens = previous.split(separator: " ", maxSplits: 1)
        guard let subject = tokens.first else { return false }
        let suffix = tokens.count == 2 ? " " + tokens[1] : ""
        return ["found", "confirmed", "submitted", "accepted"].contains {
            current == "\(subject) \($0) \(value)\(suffix)"
        }
    }
}
