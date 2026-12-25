import Foundation

/// The sound, if any, that marks the end of a task. Asked once, when a task's run closes.
/// It's for someone who has looked away, so silence is the default, and it never claims more than was checked.
enum KumoroFinishCue {
    /// Quicker than this and you're still looking at the answer. Time spent waiting for your approval doesn't count.
    static let lookedAway: TimeInterval = 2

    /// `failed`: the task left an error on screen. `speaking`: Kumoro is saying the outcome out loud already.
    static func sound(for task: KumoroMetrics.Trace, failed: Bool, speaking: Bool, reply: String? = nil) -> UISound? {
        guard !speaking, let ended = task.ended,
              ended - task.started - Double(task.approvalMs) / 1000 >= lookedAway,
              // A question, speech that wasn't for Kumoro, or your own no: nothing finished and nothing broke.
              !["asked", "ignored"].contains(task.ending), task.outcome != "Declined" else { return nil }
        if failed { return .problem }
        // "The message didn't go through" is an ending too, and must not sound like success.
        if let reply, reply.range(of: #"\b(?:didn.?t (?:work|go|take|send|save|load)|could ?n.?t|could not|was ?n.?t able|unable to|failed|not able to)\b"#,
                                  options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        return task.verified ? .done : nil
    }
}
