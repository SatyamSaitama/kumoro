import CoreGraphics
import Testing
@testable import Kumoro

@Suite struct InkBezierTests {
    @Test func pointsOnACurveMatchTheFormula() {
        let p = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 40), CGPoint(x: 60, y: -20), CGPoint(x: 90, y: 30)]
        for t in [CGFloat(0), 0.25, 0.5, 1] {
            let u = 1 - t, w = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t]
            let x = zip(w, p).reduce(CGFloat(0)) { $0 + $1.0 * $1.1.x }, y = zip(w, p).reduce(CGFloat(0)) { $0 + $1.0 * $1.1.y }
            let q = Gestures.bezier(p, t)
            #expect(abs(q.x - x) < 0.0001 && abs(q.y - y) < 0.0001)
        }
    }
}
