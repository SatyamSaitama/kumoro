import Foundation

/// Missing counts mean the provider did not report them. Never estimate them from character counts.
struct KumoroTokenUsage: Equatable, Sendable {
    var input: Int?
    var output: Int?
    var cached: Int?

    init(_ data: [String: Any] = [:]) {
        cached = data["cache_read_input_tokens"] as? Int
            ?? (data["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
        if let count = data["input_tokens"] as? Int {
            input = count + (cached ?? 0) + (data["cache_creation_input_tokens"] as? Int ?? 0)
        } else { input = data["prompt_tokens"] as? Int }
        output = data["output_tokens"] as? Int ?? data["completion_tokens"] as? Int
    }
}

struct KumoroTurnTiming: Codable, Equatable {
    var firstMs: Int?
    var writingMs: Int?
    var inputTokens: Int?
    var outputTokens: Int?
    var modelMs: Int
    var cachedTokens: Int?
    // Compatible optional additions (absent in older logs; never store raw text, titles, images, or clipboard).
    var startOffsetMs: Int? = nil
    var firstOffsetMs: Int? = nil
    var endOffsetMs: Int? = nil
    var route: String? = nil
    var retries: Int? = nil
    var bytes: Int? = nil
    var providerCalls: Int? = nil
    /// Why this call was needed (KumoroCallReason).
    var reason: String? = nil

    init(start: TimeInterval, first: TimeInterval?, end: TimeInterval, usage: KumoroTokenUsage,
         acceptedAt: TimeInterval? = nil, route: String? = nil, retries: Int? = nil,
         bytes: Int? = nil, providerCalls: Int? = nil, reason: KumoroCallReason? = nil) {
        self.reason = reason?.rawValue
        modelMs = max(0, Int((end - start) * 1000))
        if let first {
            firstMs = min(modelMs, max(0, Int((first - start) * 1000)))
            writingMs = modelMs - (firstMs ?? 0)
        }
        inputTokens = usage.input
        outputTokens = usage.output
        cachedTokens = usage.cached
        if let acceptedAt {
            startOffsetMs = max(0, Int((start - acceptedAt) * 1000))
            firstOffsetMs = first.map { max(0, Int(($0 - acceptedAt) * 1000)) }
            endOffsetMs = max(0, Int((end - acceptedAt) * 1000))
        }
        self.route = route
        self.retries = retries
        self.bytes = bytes
        self.providerCalls = providerCalls
    }
}

/// Why the model was asked again. Read from what Kumoro is about to tell it, so the log can show which calls
/// brought new information and which only confirmed something. Holds no request or screen content.
enum KumoroCallReason: String, Codable, Sendable {
    /// The request itself.
    case first
    /// It said it was done; this call only checks that.
    case verify
    /// The user added something mid-task.
    case steer
    /// A step or reply failed, was blocked or couldn't be confirmed.
    case recover
    /// Steps ran; it chooses the next ones from the new screen.
    case next
    /// Nothing was done since the last call: it wanted another look.
    case look

    static func classify(first: Bool, steered: Bool, acted: Bool, results: [String]) -> Self {
        if first { return .first }
        if steered { return .steer }
        let trouble = ["FAILED", "BLOCKED", "Your last reply", "Expected result", "Could not", "No targets matched"]
        if results.contains(where: { r in trouble.contains { r.hasPrefix($0) } }) { return .recover }
        if results.contains(where: { $0.hasPrefix("CHECK:") }) { return .verify }
        return acted ? .next : .look
    }
}

/// Monotonic offsets (ms) from accepted request. Missing observations remain nil.
/// Overlapping spans are merged rather than summed as wall time. Contains no user content,
/// window titles, screenshots, or clipboard values.
struct KumoroTaskTimeline: Codable, Equatable, Sendable {
    struct Span: Codable, Equatable, Sendable {
        var startMs: Int
        var endMs: Int
    }

    var runID: String? = nil
    var revision: Int? = nil
    var route: String? = nil
    var routingRejection: String? = nil

    var uiAckMs: Int? = nil
    var routedMs: Int? = nil
    var targetReadyMs: Int? = nil
    var firstDispatchMs: Int? = nil
    var captureAxMs: Int? = nil
    var firstProviderOutputMs: Int? = nil
    var modelEndMs: Int? = nil
    var applyMs: Int? = nil
    var verificationMs: Int? = nil
    var terminalMs: Int? = nil

    var retries: Int? = nil
    var bytes: Int? = nil
    /// Actual provider calls reported by the session/planner. Nil when unknown; never fabricated from turns.
    var providerCalls: Int? = nil
    var localActions: Int? = nil
    var waitMs: Int? = nil
    var approvalMs: Int? = nil
    var activeWallMs: Int? = nil
    var spans: [Span]? = nil

    static func offsetMs(from acceptedAt: TimeInterval, to event: TimeInterval?) -> Int? {
        guard let event else { return nil }
        return max(0, Int(((event - acceptedAt) * 1000).rounded()))
    }

    /// Merges overlapping intervals so concurrent capture/model/setup work is never double-counted as wall time.
    static func mergedWallMs(_ intervals: [Span]) -> Int {
        var valid: [Span] = []
        valid.reserveCapacity(intervals.count)
        for item in intervals {
            let s = max(0, item.startMs)
            let e = max(0, item.endMs)
            if e > s {
                valid.append(Span(startMs: s, endMs: e))
            }
        }
        valid.sort { a, b in
            if a.startMs != b.startMs { return a.startMs < b.startMs }
            return a.endMs < b.endMs
        }
        guard var current = valid.first else { return 0 }
        var total = 0
        for next in valid.dropFirst() {
            if next.startMs <= current.endMs {
                current.endMs = max(current.endMs, next.endMs)
            } else {
                total += current.endMs - current.startMs
                current = next
            }
        }
        return total + (current.endMs - current.startMs)
    }
}

/// Measure before buffering, including when an approval holds up the consumer.
final class KumoroFirstWord: @unchecked Sendable {
    private let lock = NSLock()
    private var at: TimeInterval?
    func observe(_ snapshot: String) {
        lock.withLock {
            if at == nil, snapshot.contains(where: { !$0.isWhitespace }) {
                at = ProcessInfo.processInfo.systemUptime
            }
        }
    }
    var time: TimeInterval? { lock.withLock { at } }
}

/// All checkpoints are relative to the last audible buffer. Approval time is
/// subtracted at the point each event occurs. Missing observations stay nil.
struct KumoroSpeechTiming: Codable {
    var transcriber: String = "apple"
    var glideP95Ms: Double?
    var provider: String
    var device: String
    var cold: Bool
    var route = "local"
    var reason = "unverified"
    var recognitionMs: Int
    var routingMs: Int
    var screenMs: Int?
    var inputMs: Int?
    var effectMs: Int?
    var verificationMs: Int?
    var replyMs: Int?
    var approvalMs = 0
    var completionMs: Int?
    // Optional additions (absent in older rows). Still no words, titles or positions.
    var date: Date? = nil
    var build: String? = nil
    var runID: String? = nil
    /// When the silence was judged long enough. What's left until `recognitionMs` is decoding and delivery.
    var endpointMs: Int? = nil
    /// The pointer first moved, and the first action was really sent. `inputMs` is the earlier of the two.
    var firstMoveMs: Int? = nil
    var dispatchMs: Int? = nil
    /// Why each model call was made, in order.
    var calls: [String]? = nil

    mutating func dispatched(_ ms: Int) {
        if dispatchMs == nil { dispatchMs = ms }
        inputMs = min(inputMs ?? ms, ms)
    }

    mutating func moved(_ ms: Int) {
        firstMoveMs = ms
        inputMs = min(inputMs ?? ms, ms)
    }

    static func elapsed(_ end: TimeInterval, _ now: TimeInterval, approval: Int = 0) -> Int {
        max(0, Int(((now - end) * 1000).rounded()) - approval)
    }
}

/// Attached to the task that owns an input sequence. No positions, key codes
/// or field values are retained. Consecutive glides have independent clocks.
@MainActor final class KumoroInputTiming {
    @TaskLocal static var current: KumoroInputTiming?
    private(set) var first: TimeInterval?
    private var lastMove: TimeInterval?
    private var gaps: [Double] = []

    func beginGlide() { lastMove = nil }

    func post(moving: Bool = false, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if first == nil { first = now }
        if moving, let lastMove, gaps.count < 4096 { gaps.append((now - lastMove) * 1000) }
        lastMove = moving ? now : nil
    }

    var glideP95: Double? {
        guard !gaps.isEmpty else { return nil }
        return gaps.sorted()[Int(ceil(0.95 * Double(gaps.count))) - 1]
    }
}
