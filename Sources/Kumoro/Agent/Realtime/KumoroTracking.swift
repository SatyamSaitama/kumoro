import CoreGraphics
import Foundation

/// Live-loop perception for anything that moves on screen (see `KumoroLive`): find an object by color, measure how
/// far the view scrolls, count life icons. All positions are relative to the frame (0…1, top-left origin).

/// A patch of one color, found on a coarse grid (a few hundred µs per frame at 1 pixel per point).
struct KumoroBlob: Equatable {
    var center: CGPoint
    var box: CGRect
    /// Grid cells covered (a size measure).
    var cells: Int

    /// Patches of `paint` inside `zone`, biggest first, sampling every `step` pixels.
    static func find(_ frame: KumoroFrame, paint: KumoroGameScene.Paint, zone: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                     step: Int = 4, minCells: Int = 3) -> [KumoroBlob] {
        let x0 = Int(zone.minX * Double(frame.width)), x1 = Int(zone.maxX * Double(frame.width))
        let y0 = Int(zone.minY * Double(frame.height)), y1 = Int(zone.maxY * Double(frame.height))
        let gw = max(1, (x1 - x0) / step), gh = max(1, (y1 - y0) / step)
        var on = [Bool](repeating: false, count: gw * gh)
        for gy in 0..<gh {
            for gx in 0..<gw {
                let (r, g, b) = frame.rgb(x0 + gx * step, y0 + gy * step)
                on[gy * gw + gx] = paint.matches(r, g, b)
            }
        }
        var seen = [Bool](repeating: false, count: gw * gh)
        var blobs: [KumoroBlob] = []
        var stack: [Int] = []
        for start in 0..<(gw * gh) where on[start] && !seen[start] {
            seen[start] = true
            stack.append(start)
            var n = 0, sx = 0, sy = 0, minX = gw, maxX = 0, minY = gh, maxY = 0
            while let i = stack.popLast() {
                let x = i % gw, y = i / gw
                n += 1; sx += x; sy += y
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < gw, ny < gh else { continue }
                    let j = ny * gw + nx
                    if on[j] && !seen[j] { seen[j] = true; stack.append(j) }
                }
            }
            guard n >= minCells else { continue }
            func fx(_ g: Double) -> Double { (Double(x0) + g * Double(step)) / Double(frame.width) }
            func fy(_ g: Double) -> Double { (Double(y0) + g * Double(step)) / Double(frame.height) }
            blobs.append(KumoroBlob(center: CGPoint(x: fx(Double(sx) / Double(n)), y: fy(Double(sy) / Double(n))),
                                     box: CGRect(x: fx(Double(minX)), y: fy(Double(minY)),
                                                 width: fx(Double(maxX + 1)) - fx(Double(minX)), height: fy(Double(maxY + 1)) - fy(Double(minY))),
                                     cells: n))
        }
        return blobs.sorted { $0.cells > $1.cells }
    }
}

/// How far the view scrolled between frames, from the brightness profile of a band of columns: a side-scroller's
/// camera follows the player, so the scroll (not the player's place on screen) is how far it went.
struct KumoroScrollMeter {
    var band: ClosedRange<Double> = 0.3...0.95
    var columns = 160
    /// Largest shift looked for per frame, in columns (at 55 fps that's well above a fast game's scroll).
    var maxShift = 10
    private var previous: [Double]?
    /// Total scroll in screen widths: positive when the view moved right (the background moved left).
    private(set) var total = 0.0
    /// Frames whose change was too big to match: a cut, a respawn, a menu.
    private(set) var cuts = 0

    /// Mean brightness change of the last frame (0…255), to spot cuts.
    private(set) var change = 0.0

    mutating func add(_ frame: KumoroFrame) {
        let now = frame.columnProfile(x0: 0, x1: 1, y0: band.lowerBound, y1: band.upperBound, columns: columns)
        defer { previous = now }
        guard let prev = previous else { return }
        var best = (shift: 0, cost: Double.infinity)
        for s in -maxShift...maxShift {
            var sum = 0.0, n = 0
            for i in max(0, -s)..<min(columns, columns - s) { sum += abs(prev[i + s] - now[i]); n += 1 }
            let cost = sum / Double(max(1, n))
            if cost < best.cost { best = (s, cost) }
        }
        change = zip(prev, now).map { abs($0 - $1) }.reduce(0, +) / Double(columns)
        if best.cost > 18 { cuts += 1; return }
        total += Double(best.shift) / Double(columns)
    }
}

/// What a watched plan saw: progress, lives, the player, and screen text (level titles, "complete").
struct KumoroPlayWatch {
    let paint: KumoroGameScene.Paint
    /// The top band where life icons and titles sit (not the player's area).
    var hud = CGRect(x: 0, y: 0, width: 1, height: 0.13)
    var scroll = KumoroScrollMeter()
    private(set) var player: KumoroBlob?
    private(set) var startPlayer: KumoroBlob?
    private(set) var lostSince: TimeInterval?
    private(set) var lives: Int?
    private(set) var startLives: Int?
    private var livesSeen: [Int] = []

    init(paint: KumoroGameScene.Paint) { self.paint = paint }

    enum Event: Equatable { case lifeLost, playerGone }

    /// One frame; returns what ended the plan early, if anything.
    mutating func add(_ frame: KumoroFrame, now: TimeInterval) -> Event? {
        scroll.add(frame)
        let field = CGRect(x: 0, y: hud.maxY, width: 1, height: 1 - hud.maxY)
        let step = max(3, frame.width / 240)
        let found = KumoroBlob.find(frame, paint: paint, zone: field, step: step, minCells: 4).first
        if let found {
            player = found
            if startPlayer == nil { startPlayer = found }
            lostSince = nil
        } else if player != nil, lostSince == nil { lostSince = now }
        // Life icons: same-color patches in the top band, smoothed over a few frames (they can flash).
        let icons = Self.lifeIcons(KumoroBlob.find(frame, paint: paint, zone: hud, step: max(3, frame.width / 320), minCells: 3))
        livesSeen.append(icons)
        if livesSeen.count > Self.steadyFrames { livesSeen.removeFirst() }
        if livesSeen.count == Self.steadyFrames, Set(livesSeen).count == 1, icons >= 0 {
            if startLives == nil, icons > 0 { startLives = icons }
            if let l = lives, icons == l - 1, startLives != nil { lives = icons; return .lifeLost }
            lives = icons
        }
        if let lostSince, now - lostSince > 0.6 { return .playerGone }
        motion.add(frame)
        return nil
    }

    /// A life count only reads a row of alike icons (2-6 of about one size); anything else (score digits, a
    /// position badge, a minimap) reads as -1, unknown, and never counts as a loss.
    static func lifeIcons(_ blobs: [KumoroBlob]) -> Int {
        guard !blobs.isEmpty else { return 0 }
        guard blobs.count <= 6 else { return -1 }
        let sizes = blobs.map(\.cells), rows = blobs.map(\.center.y)
        guard let small = sizes.min(), let big = sizes.max(), big <= small * 2 + 2,
              let top = rows.min(), let bottom = rows.max(), bottom - top < 0.04 else { return -1 }
        return blobs.count
    }

    /// About half a second of frames.
    static let steadyFrames = 24
    var motion = KumoroMotionMeter()

    /// How far the player went: the view's scroll plus its own move across the screen, in screen widths.
    var progress: Double {
        scroll.total + Double((player?.center.x ?? 0) - (startPlayer?.center.x ?? 0))
    }
}

/// How much the picture changes from frame to frame (any direction: a forward racer, a 3D view, a zoom), as the
/// share of samples (0.2 s apart) where a coarse grid moved. Scrolling measures only sideways travel; this catches the rest.
struct KumoroMotionMeter {
    private var last: [UInt8] = []
    private(set) var frames = 0
    private(set) var moving = 0

    private var tick = 0

    /// Compares every 10th frame (about 0.2 s apart): between back-to-back frames at 55 fps even a moving view barely changes.
    mutating func add(_ frame: KumoroFrame) {
        tick += 1
        guard tick % 10 == 1 else { return }
        var grid: [UInt8] = []
        grid.reserveCapacity(48 * 27)
        for gy in 0..<27 {
            let y = (gy * 2 + 1) * frame.height / 54
            for gx in 0..<48 {
                let (r, g, b) = frame.rgb((gx * 2 + 1) * frame.width / 96, y)
                grid.append(UInt8((r + g + b) / 3))
            }
        }
        if last.count == grid.count {
            frames += 1
            var changed = 0
            for i in grid.indices where abs(Int(grid[i]) - Int(last[i])) > 12 { changed += 1 }
            if changed * 50 > grid.count { moving += 1 }   // over 2% of the grid moved
        }
        last = grid
    }

    /// Share of frames with motion, 0...1 (nil before two frames).
    var share: Double? { frames == 0 ? nil : Double(moving) / Double(frames) }
}
