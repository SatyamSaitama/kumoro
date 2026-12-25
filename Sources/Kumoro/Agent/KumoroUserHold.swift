import Foundation

/// When the user grabs the mouse or keyboard mid-task, Kumoro pauses instead of stopping: it waits until they have
/// been still for a moment, takes a fresh look, and carries on. Pure timing state, so it can be tested without input.
struct KumoroUserHold: Equatable {
    enum Input: Equatable { case pointer, keys }

    /// Choices offered in Settings. 0 keeps the old behaviour: any input stops the task.
    static let choices: [Double] = [1, 2, 4, 0]
    static let defaultResume: Double = 2
    /// Typing usually comes in bursts with short gaps, so it gets a little longer.
    static let keysExtra: TimeInterval = 0.5
    /// A user who keeps working this long has taken the task over.
    static let giveUpAfter: TimeInterval = 120

    var resumeAfter: TimeInterval
    /// When this pause began (nil: not paused).
    private(set) var since: TimeInterval?
    private(set) var last: TimeInterval = -.infinity
    private(set) var lastKind: Input = .pointer
    /// Input arrived after the last look: the plan in hand may be out of date.
    private(set) var stale = false
    /// The typing box is open over a running task: it waits however long that takes.
    private(set) var pinned = false

    init(resumeAfter: TimeInterval = Self.defaultResume) { self.resumeAfter = resumeAfter }

    var pauses: Bool { resumeAfter > 0 }
    var paused: Bool { since != nil }
    /// Something must happen before the next look or input: wait, then look again.
    var needsCheck: Bool { since != nil || stale }

    mutating func input(_ kind: Input, at now: TimeInterval) {
        if since == nil { since = now }
        last = now
        lastKind = kind
        stale = true
    }

    /// When Kumoro may carry on, if nothing else happens.
    var quietAt: TimeInterval { last + resumeAfter + (lastKind == .keys ? Self.keysExtra : 0) }

    func holding(at now: TimeInterval) -> Bool { since != nil && (pinned || now < quietAt) }

    /// Opening the typing box holds the task; closing it lets the usual countdown run.
    mutating func pin(_ on: Bool, at now: TimeInterval) {
        guard pinned != on else { return }
        if on || since != nil { input(.pointer, at: now) }
        pinned = on
    }
    func expired(at now: TimeInterval) -> Bool { since.map { now - $0 >= Self.giveUpAfter } ?? false }

    /// The user went quiet: the pause is over, but the next step still needs a fresh look.
    mutating func resumed() { since = nil }
    /// A fresh look was taken (or the stale plan was dropped).
    mutating func looked() { stale = false }
    mutating func reset() { self = KumoroUserHold(resumeAfter: resumeAfter) }

    static func title(_ seconds: Double) -> String {
        seconds <= 0 ? "Stop the task" : "Pause, then carry on after \(Int(seconds)) s"
    }
}
