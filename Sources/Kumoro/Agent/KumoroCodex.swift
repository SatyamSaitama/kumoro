import Foundation

enum KumoroCodexEffort: String, CaseIterable, Sendable {
    case low, medium, high

    var title: String {
        switch self {
        case .low: "Low · Fast"
        case .medium: "Medium · Balanced"
        case .high: "High · Deep"
        }
    }
}

/// A separate read-only Codex thread per goal. Only Kumoro can execute a proposed step.
final class CodexHeadlessPlanner: KumoroPlanning, @unchecked Sendable {
    private let executable: String?
    private let effort: KumoroCodexEffort
    private let selection: ModelInfo
    var acceptsPictures: Bool { selection.supportsVision != false }
    private let lock = NSLock()
    private let instructions: String

    private final class ThreadState: Sendable {
        let session: CodexSession
        let ready: Task<Bool, Error>

        init(model: String, executable: String, instructions: String) {
            let client = CodexSession()
            session = client
            ready = Task {
                try await client.prepare(instructions: instructions, model: model, executable: executable)
            }
        }

        func close() {
            ready.cancel()
            Task { [session] in await session.close() }
        }
    }

    private var active: ThreadState?
    private var spare: ThreadState?
    private var model: String?

    init(selection: ModelInfo = ModelInfo(id: CodexRunner.defaultModel, supportsVision: nil),
         effort: KumoroCodexEffort = .low, executable: String? = CodexRunner.cli,
         system: String = KumoroPrompt.system) {
        self.instructions = system + "\nNever use tools, run commands or inspect files."
        self.effort = effort
        self.selection = selection
        self.executable = executable
    }

    var resolvedModel: String? { lock.withLock { model } }

    func prewarm() {
        guard let executable else { return }
        lock.withLock {
            if spare == nil { spare = ThreadState(model: selection.id, executable: executable, instructions: instructions) }
        }
    }

    func begin(goal: String) async {
        guard let executable, !Task.isCancelled else { return }
        let previous = lock.withLock {
            let old = active
            active = spare ?? ThreadState(model: selection.id, executable: executable, instructions: instructions)
            spare = nil
            model = nil
            return old
        }
        previous?.close()
    }

    func cancel() {
        let previous = lock.withLock {
            let old = (active, spare)
            active = nil
            spare = nil
            return old
        }
        previous.0?.close()
        previous.1?.close()
    }

    func next(_ turn: KumoroTurn, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        guard let executable else {
            throw GatewayError.runtime("Install the Codex CLI and run `codex login` in Terminal to use Codex in Kumoro.")
        }
        guard let current = lock.withLock({ active }) else { throw CancellationError() }
        let prepared = try await current.ready.value
        try Task.checkCancellation()
        guard lock.withLock({ active === current }) else { throw CancellationError() }
        guard prepared else {
            throw GatewayError.runtime("Kumoro couldn't prepare a read-only session. Check your Codex CLI and login.")
        }
        let request = CodexRunner.Request(
            instructions: instructions,
            prompt: KumoroPrompt.text(turn),
            images: acceptsPictures ? (turn.picture.map { [($0, "jpg")] } ?? []) + (turn.motion.map { [($0, "jpg")] } ?? []) : []
        )
        var reply = ""
        let started = try await current.session.run(request, model: selection.id, executable: executable,
                                            keepThread: true, effort: effort.rawValue) { delta in
            reply += delta
            partial(reply)
        }
        try Task.checkCancellation()
        guard started else {
            throw GatewayError.runtime("Kumoro couldn't start a read-only Codex session. Check your Codex CLI and run `codex login` in Terminal.")
        }
        let resolved = await current.session.resolvedModel
        return try lock.withLock {
            guard current === active else { throw CancellationError() }
            model = resolved
            return reply
        }
    }
}
