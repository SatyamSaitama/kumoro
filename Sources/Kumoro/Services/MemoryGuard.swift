import AppKit
import Foundation
import Observation
import UserNotifications

/// Watches macOS memory so local models and agents can't freeze the Mac.
/// Warning: tells you and holds new agent work. Critical: frees memory right away (unloads models, stops agent
/// commands and the voice server) and switches to the light profile for the time being. Once memory has stayed
/// normal for a minute, your own profile comes back and work resumes.
@MainActor @Observable
final class MemoryGuard {
    static let shared = MemoryGuard()

    enum Level: Int, Comparable {
        case normal, warning, critical
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    private(set) var level: Level = .normal
    /// New agent work (queued workers, project tasks) waits while memory is tight.
    var holdsWork: Bool { level != .normal }

    @ObservationIgnored private var source: DispatchSourceMemoryPressure?
    @ObservationIgnored private var poll: Timer?
    @ObservationIgnored private var kernelLevel: Level = .normal
    @ObservationIgnored private var pollLevel: Level = .normal
    @ObservationIgnored private var lastWarned = Date.distantPast
    @ObservationIgnored private var restoreTimer: DispatchWorkItem?
    /// The profile you had before memory ran out; restored when it recovers. Kept across relaunches.
    private var savedProfile: MemoryProfile? {
        get { UserDefaults.standard.string(forKey: "memory.savedProfile").flatMap(MemoryProfile.init(rawValue:)) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "memory.savedProfile") }
    }
    /// How long memory must stay normal before the bigger models come back.
    static let restoreAfter: TimeInterval = 60

    func start() {
        guard source == nil else { return }
        // The kernel's own pressure signal: the same one behind Activity Monitor's graph turning yellow/red.
        let s = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        s.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let src = self.source else { return }
                let e = src.data
                self.kernelLevel = e.contains(.critical) ? .critical : e.contains(.warning) ? .warning : .normal
                self.update()
            }
        }
        source = s
        s.activate()
        // It can fire late (after swapping has started), so also check how much memory is free every few seconds.
        let t = Timer(timeInterval: 5, repeats: true) { _ in
            Task { @MainActor in MemoryGuard.shared.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        poll = t
        sample()
        if level == .normal { scheduleRestore() }
    }

    /// Percent of memory the kernel considers available (0–100), or nil if unknown.
    nonisolated static func availablePercent() -> Int? {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &v, &size, nil, 0) == 0 else { return nil }
        return Int(v)
    }

    private func sample() {
        guard let free = Self.availablePercent() else { return }
        // Hysteresis: only clear once there is clearly room again, so it doesn't flap.
        switch free {
        case ...6: pollLevel = .critical
        case ...12: pollLevel = .warning
        case 20...: pollLevel = .normal
        default: break
        }
        update()
    }

    private func update() {
        let next = max(kernelLevel, pollLevel)
        guard next != level else { return }
        let app = AppState.shared
        let previous = level
        level = next
        app.record("memory.pressure", "\(previous) → \(next) free=\(Self.availablePercent().map(String.init) ?? "?")%")
        restoreTimer?.cancel()
        switch next {
        case .normal:
            app.showBubble("Memory is back to normal.", seconds: 4)
            scheduleRestore()
        case .warning:
            warn()
        case .critical:
            // Don't wait for an answer while the Mac is swapping: free memory and go light right away.
            freeMemory()
            goLight()
            warn()
        }
    }

    private func goLight() {
        let app = AppState.shared
        guard !app.settings.memoryProfile.isLight else { return }
        if savedProfile == nil { savedProfile = app.settings.memoryProfile }
        app.settings.memoryProfile = .light
        app.record("memory.light_temporarily", "was=\(savedProfile?.rawValue ?? "?")")
    }

    /// Brings your profile back once memory has stayed normal for a while (so it doesn't flip back and forth).
    private func scheduleRestore() {
        guard savedProfile != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.level == .normal, let back = self.savedProfile else { return }
                let app = AppState.shared
                self.savedProfile = nil
                // Only undo our own switch: if you picked a profile yourself in the meantime, keep it.
                guard app.settings.memoryProfile == .light else { return }
                app.settings.memoryProfile = back
                app.record("memory.profile_restored", back.rawValue)
                app.showBubble("Memory has recovered, so I’m back to \(back.title).", seconds: 5)
            }
        }
        restoreTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreAfter, execute: work)
    }

    private func warn() {
        let app = AppState.shared
        app.showBubble("Your Mac is running low on memory. New agent work will wait until there's room.", seconds: 8)
        guard Date().timeIntervalSince(lastWarned) > 300 else { return }
        lastWarned = Date()
        app.banner = "Your Mac is running low on memory. New agent work is paused until memory recovers."
        guard AppState.canNotify else { return }
        let content = UNMutableNotificationContent()
        content.title = "Running low on memory"
        content.body = "Local models and agents are using a lot of memory. New agent work is paused until there's room."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "memory.low", content: content, trigger: nil))
    }

    /// Unloads LM Studio models and stops the voice sidecar.
    func freeMemory() {
        let app = AppState.shared
        VoiceServer.shared.stop()
        KumoroParakeet.shared.unload()
        app.showBubble("Freeing memory…", seconds: 4)
        Task {
            let loaded = await ModelPinner.loadedModels()
            for m in loaded { await ModelPinner.unload(m) }
            app.record("memory.freed", "unloaded=\(loaded.count)")
        }
    }
}
