import Foundation
import CoreGraphics

/// Only the most recent detached buffer is eligible for planning. A frame that
/// predates an input, scope switch or app change must never supply click targets.
struct KumoroFeedFrame {
    let image: CGImage
    let at: TimeInterval
    let scope: KumoroScope
    let pid: pid_t
    let exclusions: Set<String>

    func usable(_ requested: KumoroScope, pid: pid_t?, exclusions: Set<String>,
                after: TimeInterval, now: TimeInterval) -> Bool {
        scope == requested && self.pid == pid && self.exclusions == exclusions &&
        at > after && (0...0.18).contains(now - at)
    }
}

/// Match small, textured patches in consecutive luminance maps. This describes
/// motion only, without guessing which object moved or using it as a click target.
struct KumoroMotion {
    struct Trace {
        var at: TimeInterval
        var area: String
        var direction: String
        var count: Int
    }
    private var last: Trace?
    private var confirmed: Trace?
    var confirmedAt: TimeInterval? { confirmed?.at }

    mutating func observe(_ a: [UInt8], _ b: [UInt8], cols: Int, rows: Int, at t: TimeInterval) {
        guard a.count == b.count, a.count == cols * rows, cols >= 9, rows >= 9 else { return }
        // Vote for translations of up to three cells. Reject flat patches,
        // stationary content, ties and poor matches (including scene cuts).
        var votes = [Int](repeating: 0, count: 49)
        var xs = votes, ys = votes
        for y in stride(from: 4, to: rows-4, by: 2) {
            for x in stride(from: 4, to: cols-4, by: 2) {
                let p = y*cols+x
                guard abs(Int(a[p])-Int(b[p])) > 14 else { continue }
                let offsets = [-cols-1,-cols,-cols+1,-1,0,1,cols-1,cols,cols+1]
                guard offsets.contains(where: { abs(Int(a[p])-Int(a[p+$0])) > 32 }) else { continue }
                var best = 181, second = 181, index = -1
                for dy in -3...3 {
                    for dx in -3...3 {
                        let q = p+dy*cols+dx
                        var error = 0
                        for k in offsets {
                            error += abs(Int(a[p+k])-Int(b[q+k]))
                            if error >= second { break }
                        }
                        if error < best {
                            second = best
                            best = error
                            index = (dy+3)*7+dx+3
                        } else if error < second { second = error }
                    }
                }
                guard index >= 0, index != 24, best < 135, second-best >= 25 else { continue }
                votes[index] += 1
                xs[index] += x
                ys[index] += y
            }
        }
        guard let i = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[i] >= 3,
              votes[i]*2 > votes.reduce(0,+) else { last = nil; return }
        let dx = i%7-3, dy = i/7-3
        let direction = abs(dx) > abs(dy) ? (dx > 0 ? "right" : "left") : (dy > 0 ? "down" : "up")
        let area = KumoroMemory.area(CGRect(x: Double(xs[i])/Double(votes[i]*cols),
                                             y: Double(ys[i])/Double(votes[i]*rows), width: 0, height: 0))
        let repeated = last.map { $0.direction == direction && (0...0.28).contains(t-$0.at) } ?? false
        let trace = Trace(at: t, area: area, direction: direction, count: repeated ? (last?.count ?? 0)+1 : 1)
        last = trace
        if trace.count >= 2 { confirmed = trace }
    }

    func description(now: TimeInterval) -> String? {
        guard let m = confirmed, (0...2).contains(now-m.at) else { return nil }
        return String(format: "%.1f s ago", now-m.at) + " near " + m.area + " visual motion " + m.direction
    }
}

/// The response may already have arrived while the executor was checking its effect.
enum KumoroResponse {
    static func settled(since action: TimeInterval, change: TimeInterval?, now: TimeInterval) -> Bool {
        guard let change, change > action else { return false }
        return now - change >= 0.09
    }
}
