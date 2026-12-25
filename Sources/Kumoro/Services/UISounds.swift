import AppKit
import AVFoundation
import Foundation

/// Small, soft interface sounds, synthesized once at launch (no bundled audio files).
/// Each is a short in-memory WAV played through a prepared AVAudioPlayer, always off the main thread.
@MainActor
enum UISound: CaseIterable {
    case listenStart   // one soft drop sliding up when push-to-talk opens the mic
    case listenEnd     // the same drop sliding down, when you let go
    case whoosh        // airy swell as the cursor flies off to point at something
    case land          // light touch on glass when it arrives
    case blink         // tiny tick when a result arrives (the eye blinks with it)
    case message       // two light, high notes when a message drops out of the notch
    case needsYou      // two clear rising notes left open: Kumoro is waiting on your yes or no
    case ready         // two very soft low notes rising: voice came up after a wait (instead of listenStart)
    case done          // one warm, settled note: a task you may have looked away from finished
    case problem       // two low notes sinking a little: a task stopped or failed

    func play() {
        // A trackpad tick when the mic opens and closes, even with sounds off (felt only with a finger on the trackpad).
        if self == .listenStart || self == .listenEnd { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        preview()
    }

    /// Audition a cue without the physical microphone toggle's haptic.
    func preview() {
        let app = AppState.shared
        guard app.settings.uiSounds, app.call == nil, !app.persistenceDisabled else { return }
        SoundOutput.shared.play(self)
    }

    /// Builds every player ahead of time so the first press doesn't pay for synthesis.
    static func warmUp() { SoundOutput.shared.warmUp() }

    /// Every sound is made equally loud, so this alone decides what stands out: needsYou most, the rest well under it.
    nonisolated var volume: Float {
        switch self {
        case .needsYou: 0.28
        case .listenStart: 0.25
        case .whoosh, .problem: 0.24   // low or airy, so they sound quieter than the number says
        case .listenEnd: 0.22
        case .done: 0.21
        case .ready: 0.18
        case .land, .message: 0.17
        case .blink: 0.1
        }
    }

    nonisolated var samples: [Float] {
        switch self {
        case .listenStart: SoundSynth.listenStart()
        case .listenEnd: SoundSynth.listenEnd()
        case .whoosh: SoundSynth.whoosh()
        case .land: SoundSynth.land()
        case .blink: SoundSynth.blink()
        case .message: SoundSynth.message()
        case .needsYou: SoundSynth.needsYou()
        case .ready: SoundSynth.ready()
        case .done: SoundSynth.done()
        case .problem: SoundSynth.problem()
        }
    }
}

/// Starting playback can block for most of a second while a Bluetooth headset wakes up (0.73 s measured), which froze
/// the whole app when it ran on the main thread. The players live on this queue and are only touched there.
final class SoundOutput: @unchecked Sendable {
    static let shared = SoundOutput()
    /// A sound that couldn't start by now would land on the wrong moment, so it's dropped.
    static let stale: TimeInterval = 0.4

    private let queue = DispatchQueue(label: "kumoro.ui-sounds", qos: .userInitiated)
    private var players: [UISound: AVAudioPlayer] = [:]
    private let start: (@Sendable (UISound) -> Void)?

    /// `start` replaces real playback in tests.
    init(start: (@Sendable (UISound) -> Void)? = nil) { self.start = start }

    func play(_ sound: UISound) {
        let asked = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            guard ProcessInfo.processInfo.systemUptime - asked < Self.stale else { return }
            if let start { return start(sound) }
            guard let player = player(for: sound) else { return }
            player.currentTime = 0
            player.play()
        }
    }

    func warmUp() { queue.async { [self] in UISound.allCases.forEach { _ = player(for: $0) } } }

    /// Waits for everything asked so far (tests).
    func drain() { queue.sync {} }

    private func player(for sound: UISound) -> AVAudioPlayer? {
        if let p = players[sound] { return p }
        guard let p = try? AVAudioPlayer(data: SoundSynth.wav(sound.samples)) else { return nil }
        p.volume = sound.volume
        p.prepareToPlay()
        players[sound] = p
        return p
    }
}
