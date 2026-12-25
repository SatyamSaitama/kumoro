import CoreGraphics
import CoreVideo
import Foundation

/// Did an action change what's on screen? A coarse brightness grid of every live frame (about 2 s kept, memory only),
/// compared inside the target window before and after the action. It sees what Accessibility can't (a calculator's
/// display, a toggled switch, a canvas) and answers in one or two frames instead of a fixed wait.
///
/// It only says "changed" for a real change: several cells, or one big one (a blinking caret is neither), and never
/// when the region was already changing before the action (video, animation, a hover still fading in). Then it says
/// nothing and Accessibility decides as before.
final class KumoroPixelWatch: @unchecked Sendable {
    static let shared = KumoroPixelWatch()

    struct Grid: Equatable {
        let at: TimeInterval
        let cols: Int
        let rows: Int
        let cells: [UInt8]
    }

    /// The state just before an action.
    struct Mark: Equatable {
        let region: CGRect
        let baseline: Grid
        let busy: Bool
        let at: TimeInterval
    }

    enum Verdict: Equatable { case changed, unchanged, unknown }

    static let cols = 96
    static let keep: TimeInterval = 2
    /// A cell counts as changed past this brightness difference (0…255).
    static let cellThreshold = 14
    /// Changed: at least this many changed cells, or one cell past `bigChange`.
    static let minCells = 3
    static let bigChange = 70

    private let lock = NSLock()
    private var grids: [Grid] = []
    /// The captured surface in global points (top-left origin); nil when no live feed runs.
    private var area: CGRect?

    func start(area: CGRect) { lock.withLock { self.area = area; grids = [] } }
    func stop() { lock.withLock { area = nil; grids = [] } }
    var active: Bool { lock.withLock { area != nil } }

    func add(_ g: Grid) {
        lock.withLock {
            guard area != nil else { return }
            grids.append(g)
            grids.removeAll { g.at - $0.at > Self.keep }
        }
    }

    /// Mean brightness per cell, sampling every few pixels. Runs on the capture queue.
    static func grid(_ f: KumoroFrame, at t: TimeInterval) -> Grid {
        let cols = Self.cols
        let rows = max(1, Int((Double(cols) * Double(f.height) / Double(max(1, f.width))).rounded()))
        let cw = Double(f.width) / Double(cols), ch = Double(f.height) / Double(rows)
        let step = max(1, Int(min(cw, ch) / 5))
        var cells = [UInt8](repeating: 0, count: cols * rows)
        for r in 0..<rows {
            let y0 = Int(Double(r) * ch), y1 = max(y0 + 1, Int(Double(r + 1) * ch))
            for c in 0..<cols {
                let x0 = Int(Double(c) * cw), x1 = max(x0 + 1, Int(Double(c + 1) * cw))
                var sum = 0, n = 0
                var y = y0 + step / 2
                while y < y1 {
                    var x = x0 + step / 2
                    while x < x1 { sum += f.luma(x, y); n += 1; x += step }
                    y += step
                }
                cells[r * cols + c] = UInt8(clamping: n == 0 ? 0 : sum / n)
            }
        }
        return Grid(at: t, cols: cols, rows: rows, cells: cells)
    }

    static func grid(_ buffer: CVPixelBuffer, at t: TimeInterval) -> Grid? {
        KumoroFrame.reading(buffer) { grid($0, at: t) }
    }

    /// The cells covering `region` (global points) on a surface at `area`.
    static func cells(_ region: CGRect, area: CGRect, cols: Int, rows: Int) -> (x: Range<Int>, y: Range<Int>)? {
        let r = region.intersection(area)
        guard !r.isNull, r.width > 0, r.height > 0, area.width > 0, area.height > 0 else { return nil }
        let x0 = Int(((r.minX - area.minX) / area.width * Double(cols)).rounded(.down))
        let x1 = Int(((r.maxX - area.minX) / area.width * Double(cols)).rounded(.up))
        let y0 = Int(((r.minY - area.minY) / area.height * Double(rows)).rounded(.down))
        let y1 = Int(((r.maxY - area.minY) / area.height * Double(rows)).rounded(.up))
        return (max(0, x0)..<min(cols, max(x0 + 1, x1)), max(0, y0)..<min(rows, max(y0 + 1, y1)))
    }

    /// Whether `b` differs from `a` inside the cells: several changed cells, or one big change.
    static func differs(_ a: Grid, _ b: Grid, x: Range<Int>, y: Range<Int>) -> Bool {
        guard a.cols == b.cols, a.rows == b.rows else { return true }
        var count = 0
        for r in y {
            for c in x {
                let d = abs(Int(a.cells[r * a.cols + c]) - Int(b.cells[r * b.cols + c]))
                if d >= bigChange { return true }
                if d >= cellThreshold { count += 1; if count >= minCells { return true } }
            }
        }
        return false
    }

    /// Takes the state of `region` just before acting. Nil without a live feed.
    func mark(region: CGRect, now: TimeInterval) -> Mark? {
        lock.withLock {
            guard let area, let baseline = grids.last,
                  let cells = Self.cells(region, area: area, cols: baseline.cols, rows: baseline.rows) else { return nil }
            return Mark(region: region, baseline: baseline, busy: Self.busy(grids, cells: cells, now: now), at: now)
        }
    }

    /// Still changing just before the action (video, an animation, a hover fading in): a change afterwards would prove
    /// nothing. One change that has since settled (the previous step's own result) is not busy; movement is: two or more
    /// changing frames in the last 0.4 s, or a change in the last 0.12 s.
    static func busy(_ grids: [Grid], cells: (x: Range<Int>, y: Range<Int>), now: TimeInterval) -> Bool {
        let recent = grids.filter { now - $0.at <= 0.4 }
        let changes = zip(recent, recent.dropFirst()).filter { differs($0.0, $0.1, x: cells.x, y: cells.y) }.map(\.1.at)
        return changes.count >= 2 || changes.contains { now - $0 <= 0.12 }
    }

    /// Changed since the mark? Unknown while the region was busy, without a feed, or before any new frame. A live
    /// feed sends frames only when something on screen changes, so no new frame since the action means unchanged
    /// (`settled` is how long to wait for one).
    func verdict(_ m: Mark, now: TimeInterval, settled: TimeInterval = 0.25) -> Verdict {
        lock.withLock {
            guard !m.busy, let area, let cells = Self.cells(m.region, area: area, cols: m.baseline.cols, rows: m.baseline.rows) else { return .unknown }
            let after = grids.filter { $0.at > m.at + 0.008 }
            if after.contains(where: { Self.differs(m.baseline, $0, x: cells.x, y: cells.y) }) { return .changed }
            return now - m.at >= settled ? .unchanged : .unknown
        }
    }

    /// A batch needs a persistent final change, never just a transient button highlight.
    func settledChange(_ mark: Mark, now: TimeInterval, quiet: TimeInterval = 0.06) -> Bool {
        lock.withLock {
            guard !mark.busy, let area, let latest = grids.last, latest.at > mark.at + 0.008,
                  latest.cols == mark.baseline.cols, latest.rows == mark.baseline.rows,
                  let range = Self.cells(mark.region, area: area, cols: latest.cols, rows: latest.rows),
                  Self.differs(mark.baseline, latest, x: range.x, y: range.y) else { return false }
            var stableSince = latest.at
            for grid in grids.reversed() {
                if grid.at <= mark.at || Self.differs(grid, latest, x: range.x, y: range.y) { break }
                stableSince = grid.at
            }
            return now - stableSince >= quiet
        }
    }
}
