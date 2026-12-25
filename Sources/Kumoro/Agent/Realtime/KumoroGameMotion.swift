import CoreGraphics
import Foundation

/// A small, local controller for high-contrast playfields. The planner locates
/// the player once. Subsequent movement and timing come from the live frames.
final class KumoroGameMotion: KumoroRealtimeSkill {
    private let kind: KumoroGamePlan.Kind
    private let controls: String
    private let origin: CGPoint
    private var player: CGPoint
    private var previous: [CGRect] = []
    private var previousAt: TimeInterval?
    private var lastAction = -Double.infinity
    private var lastInputX: Double?
    private var lastResponseCheck = -Double.infinity
    private var unresponsive = 0
    private var moves = 0
    func didPress(_ key: Character) { moves += 1 }
    var name: String { kind.rawValue }
    var summary: String { "\(moves) moves" }

    init(kind: KumoroGamePlan.Kind, player: CGPoint, controls: String) {
        self.kind = kind
        self.controls = controls
        self.origin = player
        self.player = player
    }

    func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval) {}

    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
        let result = update(objects: Self.objects(frame), now: now)
        if kind != .jump && result.isEmpty && now - lastAction > 0.04 { return [.steer(nil)] }
        return result
    }

    func update(objects: [CGRect], now: TimeInterval) -> [KumoroRealtimeAction] {
        defer { previousAt = now }
        guard let index = objects.indices.filter({ abs(objects[$0].midY - origin.y) < 0.09 && abs(objects[$0].midX - player.x) < 0.14 })
            .min(by: { distance(objects[$0], player) < distance(objects[$1], player) }) else {
            previous = []
            return []
        }
        let avatar = objects[index]
        player = CGPoint(x: avatar.midX, y: avatar.midY)
        let candidates = objects.enumerated().compactMap { $0.offset == index ? nil : $0.element }
        defer { previous = candidates }
        guard let previousAt, (0.002...0.16).contains(now - previousAt) else { return [] }
        let dt = now - previousAt
        var closest = Double.infinity
        var steering = 0.0
        for box in candidates {
            let center = CGPoint(x: box.midX, y: box.midY)
            guard let old = previous.min(by: { distance($0, center) < distance($1, center) }),
                  distance(old, center) < 0.12 else { continue }
            let vx = (box.midX - old.midX) / dt, vy = (box.midY - old.midY) / dt
            if kind == .jump {
                guard now - lastAction > 0.50, vx < -0.04, box.maxY >= origin.y - avatar.height,
                      box.minY < avatar.maxY, box.minX > avatar.maxX,
                      box.minX - avatar.maxX < min(0.24, max(0.055, -vx * 0.20)) else { continue }
                let jump: Character = controls == "up" ? "↑" : controls == "w" ? "w" : " "
                lastAction = now
                return [.press(jump, hold: 0.16)]
            }
            guard vy > 0.04, box.midY < player.y else { continue }
            let eta = (avatar.minY - box.maxY) / vy
            guard eta >= 0, eta < closest else { continue }
            let intercept = min(1, max(0, box.midX + vx * min(eta, 0.25)))
            let dx = intercept - player.x
            if kind == .dodge {
                guard eta <= 0.55, abs(dx) < (avatar.width + box.width) / 2 + 0.03 else { continue }
                steering = player.x < 0.16 ? 1 : player.x > 0.84 ? -1 : dx >= 0 ? -1 : 1
            } else {
                steering = abs(dx) > max(0.035, avatar.width * 0.28) ? dx : 0
            }
            closest = eta
        }
        guard steering != 0 else { return [] }
        if now - lastResponseCheck > 0.12 {
            if let x = lastInputX, now - lastAction < 0.12 {
                unresponsive = abs(player.x - x) < 0.006 ? unresponsive + 1 : 0
                if unresponsive >= 3 { return [.finish("The player did not respond to steering.")] }
            } else { unresponsive = 0 }
            lastInputX = player.x
            lastResponseCheck = now
        }
        lastAction = now
        let key: Character = controls == "ad" ? (steering > 0 ? "d" : "a") : (steering > 0 ? "→" : "←")
        return [.steer(key)]
    }

    private func distance(_ box: CGRect, _ p: CGPoint) -> Double { hypot(box.midX - p.x, box.midY - p.y) }

    /// Segment only simple scenes. Busy backgrounds or a missing player yield no keys.
    static func objects(_ frame: KumoroFrame) -> [CGRect] {
        let w = 112, h = 80
        var pixels = [Int](repeating: 0, count: w * h)
        var histogram = [Int](repeating: 0, count: 16)
        for i in pixels.indices {
            let luma = frame.luma((i % w) * frame.width / w, (i / w) * frame.height / h)
            pixels[i] = luma
            histogram[luma / 16] += 1
        }
        guard let bin = histogram.indices.max(by: { histogram[$0] < histogram[$1] }),
              histogram[bin] > pixels.count / 3 else { return [] }
        var mask = pixels.map { abs($0 - (bin * 16 + 8)) > 48 }
        var boxes: [CGRect] = []
        var stack = [Int]()
        for i in mask.indices where mask[i] {
            var x0 = w, x1 = 0, y0 = h, y1 = 0, total = 0
            stack.append(i)
            mask[i] = false
            while let p = stack.popLast() {
                let x = p % w, y = p / w
                x0 = min(x0, x); x1 = max(x1, x)
                y0 = min(y0, y); y1 = max(y1, y)
                total += 1
                for n in [p - 1, p + 1, p - w, p + w] where mask.indices.contains(n) && mask[n] && abs(n % w - x) <= 1 {
                    mask[n] = false
                    stack.append(n)
                }
            }
            guard total >= 3, x1 - x0 < w / 3, y1 - y0 < h / 3 else { continue }
            boxes.append(CGRect(x: Double(x0) / Double(w), y: Double(y0) / Double(h),
                                width: Double(x1 - x0 + 1) / Double(w), height: Double(y1 - y0 + 1) / Double(h)))
            if boxes.count > 48 { return [] }
        }
        return boxes
    }
}
