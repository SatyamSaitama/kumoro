import Foundation

/// Lets several large local models share a Mac that can only hold one of them at a time.
/// Requests for the resident model run freely; a request for another large model waits until the resident one
/// drains, then LM Studio swaps. Requests are batched per model so a team doesn't thrash between them, and
/// interactive requests (talking to the companion) jump the queue.
actor ModelLanes {
    static let shared = ModelLanes()

    /// Set on work that nobody is waiting on live (background agents), so interactive requests go first.
    @TaskLocal static var background = false

    struct Lane: Equatable { var model: String; var context: Int; var parallel: Int; var keepsLight: Bool }

    private var lanes: [String: Lane] = [:]
    private var light: (model: String, context: Int, parallel: Int)?
    private var current: String?
    private var inFlight = 0
    private var heldSince = Date()
    private var lastRelease = Date.distantPast
    private var switching = false
    private var waiters: [(model: String, interactive: Bool, since: Date, c: CheckedContinuation<String, Never>)] = []
    private var ticker: Task<Void, Never>?
    /// Performs a swap; replaced in tests.
    private var loader: @Sendable (Lane, String?, (model: String, context: Int, parallel: Int)?) async -> Void = { lane, prev, light in
        await ModelPinner.swap(to: lane, from: prev, light: light)
    }
    func setLoader(_ l: @escaping @Sendable (Lane, String?, (model: String, context: Int, parallel: Int)?) async -> Void) { loader = l }

    /// Keep a model at least this long once loaded, unless someone is waiting live.
    private let minHold: TimeInterval = 45
    /// After this, stop admitting more work for the resident model while another is waiting.
    private let maxHold: TimeInterval = 150

    var isActive: Bool { lanes.count > 1 }
    var resident: String? { current }

    /// `heavy` models can't be loaded together; `light` stays loaded next to lanes with `keepsLight`.
    func configure(heavy: [Lane], light: (String, Int, Int)?, resident: String?) {
        lanes = Dictionary(heavy.map { ($0.model, $0) }, uniquingKeysWith: { a, _ in a })
        self.light = light.map { (model: $0.0, context: $0.1, parallel: $0.2) }
        if current == nil || lanes[current ?? ""] == nil { current = resident.flatMap { lanes[$0] != nil ? $0 : nil } }
    }

    /// Waits until `model` may run and returns the model to actually call (the light model's requests are
    /// served by the resident large model when the light one had to be unloaded to make room).
    func acquire(_ model: String) async -> String {
        guard isActive else { return model }
        var wanted = model
        if let light, model == light.model {
            guard let cur = current, let lane = lanes[cur], !lane.keepsLight else { return model }
            wanted = cur   // stand-in while the light model is unloaded
            _ = light
        }
        guard lanes[wanted] != nil else { return model }
        let interactive = !Self.background
        if canAdmit(wanted, interactive: interactive) { inFlight += 1; return wanted }
        let got = await withCheckedContinuation { c in
            waiters.append((wanted, interactive, Date(), c))
            pump()
        }
        return got
    }

    func release(_ model: String) {
        guard isActive, lanes[model] != nil else { return }
        inFlight = max(0, inFlight - 1)
        lastRelease = Date()
        pump()
    }

    private func canAdmit(_ model: String, interactive: Bool) -> Bool {
        guard !switching else { return false }
        if current == nil { return false }   // first use: let pump load it
        guard current == model else { return false }
        let othersWaiting = waiters.contains { $0.model != model }
        if !othersWaiting { return true }
        if interactive { return true }
        // Someone live is waiting for another model: drain instead of starting more background work.
        if waiters.contains(where: { $0.model != model && $0.interactive }) { return false }
        return Date().timeIntervalSince(heldSince) < maxHold
    }

    private func pump() {
        guard !switching else { return }
        // Admit everything that can run on the resident model.
        var still: [(model: String, interactive: Bool, since: Date, c: CheckedContinuation<String, Never>)] = []
        for w in waiters {
            if canAdmit(w.model, interactive: w.interactive) { inFlight += 1; w.c.resume(returning: w.model) }
            else { still.append(w) }
        }
        waiters = still
        guard let next = nextModel() else { return }
        let idle = inFlight == 0
        let urgent = waiters.contains { $0.model == next && $0.interactive }
        let heldLongEnough = Date().timeIntervalSince(heldSince) >= minHold || Date().timeIntervalSince(lastRelease) >= 4
        if current == nil || (idle && (urgent || heldLongEnough)) {
            switchTo(next)
        } else if ticker == nil {
            // Re-check shortly (hold timers expire without any request finishing).
            ticker = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                await self?.tick()
            }
        }
    }

    private func tick() { ticker = nil; pump() }

    private func nextModel() -> String? {
        let others = waiters.filter { $0.model != current }
        return (others.first { $0.interactive } ?? others.min { $0.since < $1.since })?.model
    }

    private func switchTo(_ model: String) {
        guard let lane = lanes[model] else { return }
        switching = true
        let previous = current
        let light = self.light
        let loader = self.loader
        Task.detached {
            await loader(lane, previous, light)
            await self.finishSwitch(model)
        }
    }

    private func finishSwitch(_ model: String) {
        current = model
        heldSince = Date()
        switching = false
        pump()
    }
}
