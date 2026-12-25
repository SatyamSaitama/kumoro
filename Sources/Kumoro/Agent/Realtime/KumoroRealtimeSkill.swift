import CoreGraphics
import Foundation

/// What a real-time skill asks for after a frame.
enum KumoroRealtimeAction: Equatable {
    case press(Character, hold: TimeInterval)
    /// Keep one direction down while successive frames agree. Nil releases it.
    case steer(Character?)
    /// Read the text in this relative region (off the frame path); the answer comes back through `read(_:)`.
    case read(CGRect)
    case finish(String)
    /// Keep a key down for as long as this keeps coming (renewed every frame), released `for` seconds after the last.
    case keep(Character, for: TimeInterval)
    case release(Character)
    /// Click at a point given as a fraction of the captured area (0...1 each way).
    case click(CGPoint)
}

/// A game or task the real-time engine drives frame by frame: it sees every frame (keep it to a few ms) and answers
/// with key presses. Text recognition is slow (15–30 ms), so it's asked for and delivered separately.
protocol KumoroRealtimeSkill: AnyObject {
    var name: String { get }
    func didPress(_ key: Character)
    func tick(now: TimeInterval) -> [KumoroRealtimeAction]
    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction]
    /// Lines of text read from the region last asked for (with their boxes, relative to that region, top-left origin).
    func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval)
    /// The same, with the region that was read (fractions of the frame), for skills that read several regions.
    func read(_ lines: [(text: String, box: CGRect)], in region: CGRect, now: TimeInterval)
    /// What the skill measured on its last frame (sensor readings, decisions), for the opt-in transcript only.
    var trace: [String: Any]? { get }
    /// One line for the log and the caption ("41 jumps, 2 falls").
    var summary: String { get }
    /// How old a reading may be when it arrives (by default a fast game's: 0.3 s).
    var readTolerance: TimeInterval { get }
    /// Timed notes for the log (no screen text): what happened when, to find slow starts and misses.
    var events: [String] { get }
}

extension KumoroRealtimeSkill {
    func didPress(_ key: Character) {}
    func tick(now: TimeInterval) -> [KumoroRealtimeAction] { [] }
    var readTolerance: TimeInterval { 0.3 }
    var events: [String] { [] }
    var trace: [String: Any]? { nil }
    func read(_ lines: [(text: String, box: CGRect)], in region: CGRect, now: TimeInterval) { read(lines, now: now) }
}
