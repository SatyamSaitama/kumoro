import Foundation

/// Kumoro's interface sounds as samples: one small family of soft glass notes and air, made in code (no audio files).
/// Every note comes from D major pentatonic, which has no semitones, so two sounds that overlap still agree.
enum SoundSynth {
    static let rate = 44_100.0
    /// Any longer and it stops being feedback.
    static let longest = 0.45
    /// RMS of every sound's loudest 100 ms. Shared, so the volumes in `UISound` alone decide what stands out.
    static let loudness: Float = 0.2

    /// The notes in use. D is home: what settles (mic closed, ready, done) ends on it, what's left open ends away from it.
    enum Note: Double, CaseIterable {
        case d4 = 293.66, fs4 = 369.99, a4 = 440, d5 = 587.33, e5 = 659.26, a5 = 880, b5 = 987.77, d6 = 1174.66
    }

    /// One note struck softly.
    struct Drop {
        var note: Note
        /// Slides in from this note.
        var from: Note?
        var at = 0.0
        var attack = 0.012
        /// How fast it dies away: higher is shorter.
        var fall = 12.0
        var level = 1.0
        /// How much of the glassy octaves above to add.
        var glass = 0.16
    }

    // MARK: the family

    /// The mic opened: one drop sliding up, away from home, on a small breath in.
    static func listenStart() -> [Float] {
        even(mix(notes([Drop(note: .a5, from: .d5, fall: 15)], 0.2), air(0.2, swell: 0.7), 0.2))
    }

    /// The mic closed: the same drop sliding back home.
    static func listenEnd() -> [Float] {
        even(mix(notes([Drop(note: .d5, from: .a5, fall: 15)], 0.2), air(0.2, swell: 0.3), 0.2))
    }

    /// The cursor flies off: air only, faintly tuned.
    static func whoosh() -> [Float] { even(air(0.36, swell: 0.45)) }

    /// It arrives: a light touch on glass.
    static func land() -> [Float] {
        even(notes([Drop(note: .d6, attack: 0.007, fall: 20), Drop(note: .a5, attack: 0.007, fall: 20, level: 0.4)], 0.22))
    }

    /// A result is in: barely a tick.
    static func blink() -> [Float] { even(notes([Drop(note: .b5, attack: 0.006, fall: 45)], 0.09)) }

    /// A message: two light drops, high and quick.
    static func message() -> [Float] {
        even(notes([Drop(note: .b5, attack: 0.008, fall: 18, level: 0.85), Drop(note: .d6, at: 0.075, attack: 0.008, fall: 16)], 0.32))
    }

    /// Kumoro is waiting on you: two clear notes that rise and stay open, like a question.
    static func needsYou() -> [Float] {
        even(notes([Drop(note: .e5, fall: 13, level: 0.8, glass: 0.22), Drop(note: .a5, at: 0.12, fall: 11, glass: 0.22)], 0.42))
    }

    /// Voice came up after a wait: two low notes that fade in and rise to home.
    static func ready() -> [Float] {
        even(notes([Drop(note: .a4, attack: 0.03, fall: 11, level: 0.8, glass: 0.08),
                    Drop(note: .d5, at: 0.1, attack: 0.03, fall: 11, glass: 0.08)], 0.4))
    }

    /// A task finished: home, struck once, with the octave and fifth under it for warmth.
    static func done() -> [Float] {
        even(notes([Drop(note: .d5, attack: 0.018, fall: 9, glass: 0.1), Drop(note: .a4, attack: 0.022, fall: 10, level: 0.35, glass: 0),
                    Drop(note: .d4, attack: 0.025, fall: 8, level: 0.45, glass: 0)], 0.44))
    }

    /// A task stopped short: two low notes sinking a little. Muted, so it reads as "have a look", not an alarm.
    static func problem() -> [Float] {
        even(notes([Drop(note: .a4, attack: 0.028, fall: 11, level: 0.9, glass: 0.05),
                    Drop(note: .fs4, at: 0.12, attack: 0.03, fall: 9, glass: 0.05)], 0.43))
    }

    // MARK: building blocks

    /// Each note is a pair of sines three cents apart (warmth without stereo) plus octaves that fade first, as in struck glass.
    static func notes(_ drops: [Drop], _ duration: Double) -> [Float] {
        let n = Int(duration * rate)
        var out = [Float](repeating: 0, count: n)
        for d in drops {
            var phase = 0.0, partner = 0.0
            for i in min(n, Int(d.at * rate))..<n {
                let t = Double(i) / rate - d.at
                var f = d.note.rawValue
                if let from = d.from?.rawValue { f = from * pow(f / from, ease(t / 0.075)) }
                phase += 2 * .pi * f / rate
                partner += 2 * .pi * f * 1.00173 / rate
                var s = sin(phase) + 0.6 * sin(partner) + d.glass * 1.6 * sin(2 * phase) * exp(-t * d.fall)
                // The top octave is what turns harsh on laptop speakers, so high notes go without it.
                if f < 1_000 { s += d.glass * 0.4 * sin(4 * phase) * exp(-t * d.fall * 3) }
                out[i] += Float(s * d.level * ease(t / d.attack) * exp(-t * d.fall))
            }
        }
        return faded(out)
    }

    /// Low-passed noise that swells and fades, the filter opening with it, over a trace of D and A so it sits in key.
    /// `swell` is where it peaks, 0…1.
    static func air(_ duration: Double, swell: Double) -> [Float] {
        let n = Int(duration * rate)
        var out = [Float](repeating: 0, count: n)
        var low = 0.0, low2 = 0.0, rumble = 0.0
        var tuned = [Note.d5, .a5].map { Resonator($0.rawValue) }
        var seed: UInt32 = 0x9E37_79B9
        for i in 0..<n {
            let k = Double(i) / Double(n)
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let white = Double(seed >> 8) / Double(1 << 24) * 2 - 1
            let open = k < swell ? ease(k / swell) : ease((1 - k) / (1 - swell))
            let a = 0.035 + 0.075 * open
            low += a * (white - low)
            low2 += a * (low - low2)
            rumble += 0.02 * (low2 - rumble)
            var s = low2 - rumble
            for j in tuned.indices { s += tuned[j].next(white) * 0.5 }
            out[i] = Float(s * open)
        }
        return faded(out)
    }

    /// A narrow band of noise around one note, like breath across a bottle.
    private struct Resonator {
        let a: Double, b: Double
        var y1 = 0.0, y2 = 0.0

        init(_ hz: Double, sharp: Double = 0.994) {
            a = 2 * sharp * cos(2 * .pi * hz / rate)
            b = sharp * sharp
        }

        mutating func next(_ x: Double) -> Double {
            let y = 0.006 * x + a * y1 - b * y2
            (y2, y1) = (y1, y)
            return y
        }
    }

    /// 0 to 1 with no corners, held outside. Corners are what click.
    private static func ease(_ x: Double) -> Double { 0.5 - 0.5 * cos(.pi * min(1, max(0, x))) }

    /// Lays quieter `b` under `a`, both at the same loudness first so `amount` means the same for every pair.
    private static func mix(_ a: [Float], _ b: [Float], _ amount: Float) -> [Float] {
        zip(even(a), even(b)).map { $0 + $1 * amount }
    }

    /// Brings the last 40% down to exactly nothing.
    private static func faded(_ x: [Float]) -> [Float] {
        let tail = Double(x.count) * 0.4
        return x.enumerated().map { $1 * Float(ease(Double(x.count - 1 - $0) / tail)) }
    }

    /// Scales a sound to the shared `loudness`.
    private static func even(_ x: [Float]) -> [Float] {
        let now = loudest(x)
        return now > 0 ? x.map { $0 * loudness / now } : x
    }

    /// RMS of the loudest 100 ms, about how long the ear listens before judging loudness.
    static func loudest(_ x: [Float]) -> Float {
        let window = Int(0.1 * rate)
        var sum = 0.0, best = 0.0
        for i in x.indices {
            sum += Double(x[i] * x[i])
            if i >= window { sum -= Double(x[i - window] * x[i - window]) }
            best = max(best, sum)
        }
        return Float((best / Double(window)).squareRoot())
    }

    /// Mono 16-bit PCM WAV.
    static func wav(_ samples: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in samples { u16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32_000))) }
        return d
    }
}
