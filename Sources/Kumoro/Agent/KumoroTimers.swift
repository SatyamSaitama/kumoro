import AppKit

/// Local timers for Kumoro ("set a timer for 1 minute"): no model, no permissions, independent of the
/// task session so ending a task never cancels a timer. Lives only while Kumoro is running.
@MainActor
final class KumoroTimerCenter {
    static let shared = KumoroTimerCenter()

    struct Pending: Identifiable, Equatable {
        let id: UUID
        let fireAt: Date
        let message: String
    }

    private(set) var pending: [Pending] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Replaced in tests. Default: sound plus a visible alert.
    var ring: (String) -> Void = { message in
        for i in 0..<3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(700 * i)) { NSSound(named: "Glass")?.play() }
        }
        NSApp.requestUserAttention(.criticalRequest)
        let alert = NSAlert()
        alert.messageText = "Kumoro timer"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    var now: () -> Date = Date.init

    static func isCancelRequest(_ text: String) -> Bool {
        let t = KumoroGate.normalized(text).replacingOccurrences(of: "?", with: "")
        return ["cancel timer", "cancel the timer", "cancel my timer", "cancel timers", "cancel all timers",
                "stop the timer", "stop timer", "clear timers", "delete the timer"].contains(t)
    }

    @discardableResult
    func add(seconds: TimeInterval, message: String) -> Pending {
        let item = Pending(id: UUID(), fireAt: now().addingTimeInterval(max(1, seconds)), message: message)
        pending.append(item)
        pending.sort { $0.fireAt < $1.fireAt }
        tasks[item.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, seconds)))
            guard !Task.isCancelled, let self, self.pending.contains(where: { $0.id == item.id }) else { return }
            self.pending.removeAll { $0.id == item.id }
            self.tasks[item.id] = nil
            self.ring(item.message)
        }
        return item
    }

    @discardableResult
    func cancelAll() -> Int {
        let n = pending.count
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        pending.removeAll()
        return n
    }
}
