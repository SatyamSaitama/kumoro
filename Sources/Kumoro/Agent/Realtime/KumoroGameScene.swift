import CoreGraphics
import Foundation

/// A small map rebuilt from the current playfield. The model supplies the roles
/// of the colors and the movement rules once. No game names or screen positions
/// are hard-coded into the controller.
final class KumoroGameScene: KumoroRealtimeSkill {
    enum Paint: Equatable {
        case named(KumoroGameSignals.Color)
        case rgb(Int, Int, Int)

        init(_ value: Any?, _ name: String) throws {
            guard let text = value as? String else { throw KumoroParseError.badField(name) }
            if let color = KumoroGameSignals.Color(rawValue: text.lowercased()) {
                self = .named(color)
            } else if text.utf8.count == 7, text.first == "#",
                      text.dropFirst().allSatisfy({ $0.isHexDigit }), let hex = Int(text.dropFirst(), radix: 16) {
                self = .rgb(hex >> 16, (hex >> 8) & 255, hex & 255)
            } else { throw KumoroParseError.badField(name) }
        }

        @inline(__always) func matches(_ r: Int, _ g: Int, _ b: Int) -> Bool {
            switch self {
            case .named(let color): return color.matches(r, g, b)
            // Close in each channel and in hue: grey #555555 must not match a muted green like #3a7a3a.
            case .rgb(let x, let y, let z):
                return max(abs(x-r), abs(y-g), abs(z-b)) <= 38 && abs((x-y) - (r-g)) <= 24 && abs((y-z) - (g-b)) <= 24
            }
        }
    }

    struct Palette: Equatable {
        let avatar: Paint
        let target: Paint?
        let wall: Paint?

        init(_ fields: [String: Any], kind: KumoroGamePlan.Kind) throws {
            avatar = try Paint(fields["avatar"], "avatar")
            target = try fields["target"].map { try Paint($0, "target") }
            wall = try fields["wall"].map { try Paint($0, "wall") }
            let terrain = kind == .glide || kind == .hurdle
            guard kind.scene, (target == nil) == terrain, !terrain || wall != nil,
                  kind == .navigate || terrain || wall == nil,
                  avatar != target, avatar != wall, wall != target else {
                throw KumoroParseError.badField("avatar, target or wall")
            }
        }
    }

    private let kind: KumoroGamePlan.Kind
    private let colors: Palette
    private let controls: String
    private var player: CGPoint
    private var previousAt: TimeInterval?
    private var previousTarget: CGPoint?
    private var lastJump = -Double.infinity
    private var lastEdge: (x: Int, time: TimeInterval)?
    private var scrollSpeed = 0.0
    private var lastMove: (point: CGPoint, time: TimeInterval)?
    private var started: TimeInterval?
    private var seenAt: TimeInterval?
    private var moves = 0
    private var heading = 0
    private let w = 128, h = 80
    private enum Cell { case empty, avatar, target, wall }
    private var cells = [Cell](repeating: .empty, count: 128 * 80)
    private var frontier = [Int]()
    private var firstStep = [Int](repeating: 0, count: 128 * 80)
    private var prefix = [Int](repeating: 0, count: 129 * 81)
    var name: String { "2D " + kind.rawValue }
    var summary: String { "\(moves) keys sent" }

    init(kind: KumoroGamePlan.Kind, player: CGPoint, colors: Palette, controls: String) {
        self.kind = kind
        self.colors = colors
        self.controls = controls
        self.player = CGPoint(x: player.x * CGFloat(w), y: player.y * CGFloat(h))
        frontier.reserveCapacity(w*h)
    }

    func didPress(_ key: Character) { moves += 1 }
    func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval) {}

    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
        if started == nil { started = now }
        if let started, now - started > 30 { return [.finish("Check the playfield and progress.")] }
        guard frame.width >= 32, frame.height >= 24 else { return [.steer(nil)] }
        sample(frame)
        guard let body = locatePlayer() else { return lost(now) }
        let point = CGPoint(x: body.midX, y: body.midY)
        let elapsed = now - (previousAt ?? now)
        let dt = (0.004...0.15).contains(elapsed) ? elapsed : 0
        let dy = dt > 0 ? (point.y - player.y) / dt : 0
        previousAt = now
        player = point
        let key: Character?
        switch kind {
        case .navigate:
            guard let direction = path(from: body) else { return lost(now) }
            heading = direction
            key = movement(direction)
        case .alignX, .alignY:
            guard let target = targetCenter() else { return lost(now) }
            let horizontal = kind == .alignX
            let value = horizontal ? target.x : target.y
            let old = previousTarget.map { horizontal ? $0.x : $0.y } ?? value
            previousTarget = target
            let lead = dt > 0 ? min(5, max(-5, (value-old) * 0.05 / dt)) : 0
            let delta = value + lead - (horizontal ? point.x : point.y)
            let tolerance = max(1.2, (horizontal ? body.width : body.height) * 0.24)
            key = abs(delta) <= tolerance ? nil : movement((delta > 0 ? 1 : -1) * (horizontal ? 1 : w))
        case .glide, .hurdle:
            seenAt = now
            return terrain(body, dy: dy, now: now)
        default: return [.finish("Unknown movement rules.")]
        }
        seenAt = now
        if key == nil {
            lastMove = nil
        } else if let old = lastMove, hypot(point.x-old.point.x, point.y-old.point.y) < 1 {
            if now - old.time > 0.55 { return [.finish("The player stopped responding. Check the controls.")] }
        } else { lastMove = (point, now) }
        return [.steer(key)]
    }

    private func lost(_ now: TimeInterval) -> [KumoroRealtimeAction] {
        previousTarget = nil
        previousAt = nil
        lastMove = nil
        lastEdge = nil
        if let seenAt, moves > 0, now - seenAt > 0.45 {
            return [.finish("Lost the player, goal or route. Check the new screen.")]
        }
        return [.steer(nil)]
    }

    private func movement(_ d: Int) -> Character? {
        let letters = controls == "wasd"
        if d == -1 { return letters ? "a" : "←" }
        if d == 1 { return letters ? "d" : "→" }
        if d == -w { return letters ? "w" : "↑" }
        if d == w { return letters ? "s" : "↓" }
        return nil
    }

    private func sample(_ frame: KumoroFrame) {
        for y in 0..<h {
            let row = (2*y+1) * frame.height / (2*h)
            let line = frame.base.advanced(by: row * frame.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<w {
                let i = (2*x+1) * frame.width / (2*w) * 4
                let r = Int(line[i + (frame.bgra ? 2 : 0)]), g = Int(line[i+1]), b = Int(line[i + (frame.bgra ? 0 : 2)])
                if colors.avatar.matches(r,g,b) { cells[y*w+x] = .avatar }
                else if colors.target?.matches(r,g,b) == true { cells[y*w+x] = .target }
                else if colors.wall?.matches(r,g,b) == true { cells[y*w+x] = .wall }
                else { cells[y*w+x] = .empty }
            }
        }
    }

    /// Flood-fill just the player's color and track the closest plausible sprite.
    private func locatePlayer() -> CGRect? {
        var nearest: CGRect?
        var best = previousAt == nil ? 0.30 : 0.16
        for i in cells.indices where cells[i] == .avatar {
            frontier.removeAll(keepingCapacity: true)
            frontier.append(i)
            cells[i] = .empty
            var x0 = w, x1 = 0, y0 = h, y1 = 0, head = 0
            while head < frontier.count {
                let p = frontier[head]
                head += 1
                let x = p % w, y = p / w
                x0 = min(x0,x); x1 = max(x1,x)
                y0 = min(y0,y); y1 = max(y1,y)
                for n in [p-1,p+1,p-w,p+w] where cells.indices.contains(n) && cells[n] == .avatar && abs(n % w - x) <= 1 {
                    cells[n] = .empty
                    frontier.append(n)
                }
            }
            guard head >= 3, x1-x0 < w/3, y1-y0 < h/3 else { continue }
            let box = CGRect(x: x0, y: y0, width: x1-x0+1, height: y1-y0+1)
            let distance = hypot((box.midX-player.x)/CGFloat(w), (box.midY-player.y)/CGFloat(h))
            if distance < best { nearest = box; best = distance }
        }
        return nearest
    }

    private func targetCenter() -> CGPoint? {
        var x = 0, y = 0, n = 0
        for i in cells.indices where cells[i] == .target {
            x += i % w
            y += i / w
            n += 1
        }
        guard n >= 2, n < w*h/10 else { return nil }
        return CGPoint(x: Double(x)/Double(n)+0.5, y: Double(y)/Double(n)+0.5)
    }

    /// Breadth-first search for the nearest reachable target. The summed area
    /// table tests clearance for the entire sprite at each candidate center.
    private func path(from body: CGRect) -> Int? {
        let stride = w+1
        for y in 0..<h {
            var count = 0
            for x in 0..<w {
                if cells[y*w+x] == .wall { count += 1 }
                prefix[(y+1)*stride+x+1] = prefix[y*stride+x+1] + count
                firstStep[y*w+x] = 0
            }
        }
        let rw = Int(body.width)/2, rh = Int(body.height)/2
        let right = Int(body.width)-rw, bottom = Int(body.height)-rh
        let start = Int(body.midY)*w+Int(body.midX)
        frontier.removeAll(keepingCapacity: true)
        frontier.append(start)
        firstStep[start] = Int.max
        var head = 0
        var order = [1,-1,w,-w]
        if let i = order.firstIndex(of: heading) { order.swapAt(0,i) }
        while head < frontier.count {
            let p = frontier[head]
            head += 1
            for d in order {
                let n = p+d
                guard cells.indices.contains(n), firstStep[n] == 0, abs(n % w - p % w) <= 1 else { continue }
                let x = n % w, y = n / w
                let a = x-rw, b = x+right, c = y-rh, e = y+bottom
                guard a >= 0, c >= 0, b <= w, e <= h,
                      prefix[e*stride+b] + prefix[c*stride+a] == prefix[c*stride+b] + prefix[e*stride+a] else { continue }
                firstStep[n] = p == start ? d : firstStep[p]
                if cells[n] == .target { return firstStep[n] }
                frontier.append(n)
            }
        }
        return nil
    }

    private func terrain(_ body: CGRect, dy: Double, now: TimeInterval) -> [KumoroRealtimeAction] {
        let key: Character = controls == "space" ? " " : controls == "up" ? "↑" : "w"
        let front = Int(body.maxX), feet = Int(body.maxY)
        guard front < w-2, feet < h-2 else { return [] }
        if kind == .glide {
            // Find an opening between a pair of approaching barriers. When
            // clear, stay near mid-height. Account for current falling speed.
            var goal = Double(h) * 0.5
            for x in front..<min(w,front+48) {
                var ceiling = 0, floor = h
                while ceiling < h && cells[ceiling*w+x] == .wall { ceiling += 1 }
                while floor > ceiling && cells[(floor-1)*w+x] == .wall { floor -= 1 }
                if ceiling > 2, floor < h-2, floor-ceiling > Int(body.height)+1 {
                    goal = Double(ceiling+floor)*0.5
                    break
                }
            }
            if now-lastJump > 0.15, dy >= -8, body.midY + min(9,dy*0.10) > goal+1 {
                lastJump = now
                return [.press(key, hold: 0.04)]
            }
            return []
        }
        func support(_ x: Int) -> Bool { (feet...feet+2).contains { cells[$0*w+x] == .wall } }
        guard support(Int(body.midX)), abs(dy) < 12, now-lastJump > 0.32 else { lastEdge = nil; return [] }
        for x in front..<min(w-1,front+55) {
            let gap = !support(x) && !support(x+1)
            let obstacle = cells[max(0,feet-2)*w+x] == .wall && cells[max(0,feet-2)*w+x+1] == .wall
            if !gap && !obstacle { continue }
            if let edge = lastEdge {
                let dt = now-edge.time
                if dt >= 0.05 {
                    let speed = Double(edge.x-x)/dt
                    if dt < 0.2, (5...260).contains(speed) { scrollSpeed = speed }
                    lastEdge = (x,now)
                }
            } else { lastEdge = (x,now) }
            let lead = max(3, min(28,(scrollSpeed > 0 ? scrollSpeed : 45) * (gap ? 0.085 : 0.16)))
            if Double(x-front) <= lead {
                lastJump = now
                lastEdge = nil
                return [.press(key, hold: gap ? 0.23 : 0.16)]
            }
            return []
        }
        lastEdge = nil
        return []
    }
}
