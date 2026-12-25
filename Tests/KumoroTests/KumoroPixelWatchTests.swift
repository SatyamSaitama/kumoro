import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroPixelWatchTests {
    /// A 960×540 grey picture with optional black rectangles (pixel coordinates, top-left origin).
    func picture(_ marks: [CGRect] = []) -> CGImage {
        let w = 960, h = 540
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0, alpha: 1)
        for r in marks { ctx.fill(CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height)) }
        return ctx.makeImage()!
    }

    func grid(_ marks: [CGRect] = [], at t: TimeInterval) -> KumoroPixelWatch.Grid {
        KumoroFrame.reading(picture(marks)) { KumoroPixelWatch.grid($0, at: t) }!
    }

    let all = (x: 0..<96, y: 0..<54)

    @Test func gridMatchesTheSurfaceShape() {
        let g = grid(at: 0)
        #expect(g.cols == 96 && g.rows == 54 && g.cells.count == 96 * 54)
    }

    @Test func aBlinkingCaretIsNotAChange() {
        let a = grid(at: 0), b = grid([CGRect(x: 301, y: 200, width: 2, height: 16)], at: 0.5)
        #expect(!KumoroPixelWatch.differs(a, b, x: all.x, y: all.y))
    }

    @Test func newDigitsOrAToggledSwitchAreAChange() {
        let a = grid(at: 0)
        let digits = grid([CGRect(x: 700, y: 40, width: 14, height: 26), CGRect(x: 720, y: 40, width: 14, height: 26)], at: 0.1)
        #expect(KumoroPixelWatch.differs(a, digits, x: all.x, y: all.y))
        let knob = grid([CGRect(x: 400, y: 300, width: 12, height: 12)], at: 0.1)   // one cell, big change
        #expect(KumoroPixelWatch.differs(a, knob, x: all.x, y: all.y))
    }

    @Test func onlyTheTargetWindowCounts() throws {
        let area = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let window = CGRect(x: 0, y: 0, width: 960, height: 540)   // top-left quarter
        let cells = try #require(KumoroPixelWatch.cells(window, area: area, cols: 96, rows: 54))
        #expect(cells.x == 0..<48 && cells.y == 0..<27)
        let a = grid(at: 0), elsewhere = grid([CGRect(x: 800, y: 400, width: 60, height: 60)], at: 0.1)
        #expect(!KumoroPixelWatch.differs(a, elsewhere, x: cells.x, y: cells.y))
        #expect(KumoroPixelWatch.cells(CGRect(x: 3000, y: 0, width: 10, height: 10), area: area, cols: 96, rows: 54) == nil)
    }

    @Test func verdictsAfterAnAction() throws {
        let w = KumoroPixelWatch()
        let area = CGRect(x: 0, y: 0, width: 960, height: 540)
        #expect(w.mark(region: area, now: 1) == nil)   // no feed
        w.start(area: area)
        w.add(grid(at: 0.2))
        let m = try #require(w.mark(region: area, now: 1))
        #expect(!m.busy)
        #expect(w.verdict(m, now: 1.05) == .unknown)    // too soon to say
        #expect(w.verdict(m, now: 1.4) == .unchanged)   // no new frame: the screen didn't change
        w.add(grid([CGRect(x: 100, y: 100, width: 40, height: 40)], at: 1.06))
        #expect(w.verdict(m, now: 1.07) == .changed)
        w.stop()
        #expect(!w.active)
    }

    @Test func aRegionAlreadyChangingProvesNothing() throws {
        let w = KumoroPixelWatch()
        let area = CGRect(x: 0, y: 0, width: 960, height: 540)
        w.start(area: area)
        w.add(grid(at: 0.80))
        w.add(grid([CGRect(x: 100, y: 100, width: 60, height: 60)], at: 0.90))   // a video frame
        w.add(grid([CGRect(x: 200, y: 100, width: 60, height: 60)], at: 0.95))
        let m = try #require(w.mark(region: area, now: 1))
        #expect(m.busy)
        w.add(grid([CGRect(x: 300, y: 100, width: 60, height: 60)], at: 1.05))
        #expect(w.verdict(m, now: 1.5) == .unknown)
    }

    @Test func thePreviousStepsSettledChangeIsNotBusy() throws {
        let w = KumoroPixelWatch()
        let area = CGRect(x: 0, y: 0, width: 960, height: 540)
        w.start(area: area)
        w.add(grid(at: 0.60))
        w.add(grid([CGRect(x: 700, y: 40, width: 30, height: 26)], at: 0.70))   // last press updated the display
        let m = try #require(w.mark(region: area, now: 1.0))                    // next press, 0.3 s later
        #expect(!m.busy)
        let fresh = try #require(w.mark(region: area, now: 0.75))               // still settling
        #expect(fresh.busy)
    }
}
