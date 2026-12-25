import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct GesturesTests {
    @Test func movesTakeLongerForLongerDistancesButStayQuick() {
        let nudge = Gestures.moveDuration(from: .zero, to: CGPoint(x: 30, y: 0))
        let sweep = Gestures.moveDuration(from: .zero, to: CGPoint(x: 1200, y: 0))
        #expect(nudge >= 0.13 && nudge <= 0.16)
        #expect(sweep >= 0.40 && sweep <= 0.46)
        #expect(Gestures.moveDuration(from: .zero, to: CGPoint(x: 9000, y: 9000)) <= 0.8)
    }

    @Test func trajectoryLandsExactlyAndBows() {
        let path = Gestures.trajectory(from: .zero, to: CGPoint(x: 0, y: 300), steps: 30)
        #expect(path.last == CGPoint(x: 0, y: 300))
        #expect(path.contains { abs($0.x) > 2 })   // a vertical move still bows sideways
    }

    @Test func resampleSpacesPointsEvenly() {
        let pts = Gestures.resample([.zero, CGPoint(x: 100, y: 0)], spacing: 10)
        #expect(pts.count == 11)
        #expect(pts.last == CGPoint(x: 100, y: 0))
    }

    @Test func smoothingPassesThroughTheGivenPoints() {
        let given = [CGPoint.zero, CGPoint(x: 50, y: 50), CGPoint(x: 100, y: 0)]
        let s = Gestures.smooth(given, perSegment: 8)
        for g in given { #expect(s.contains { hypot($0.x - g.x, $0.y - g.y) < 0.01 }) }
    }

    @Test func shapesStayInsideTheirBox() {
        let box = CGRect(x: 100, y: 100, width: 200, height: 100)
        for name in ["circle", "ellipse", "rectangle", "square", "rounded_rectangle", "triangle", "star", "polygon", "heart",
                     "spiral", "wave", "arrow", "line", "check", "cross", "arc"] {
            let strokes = Gestures.shape(name, in: box)
            #expect(strokes != nil, "\(name)")
            for p in strokes?.flatMap({ $0 }) ?? [] {
                #expect(box.insetBy(dx: -2, dy: -2).contains(p), "\(name) left the box at \(p)")
            }
        }
        #expect(Gestures.shape("dodecahedron", in: box) == nil)
        #expect(Gestures.shape("star", in: box, points: 5)?.first?.count == 11)   // 10 points + closing
    }

    @Test func modifierNames() {
        #expect(Gestures.flags("cmd+shift") == [.maskCommand, .maskShift])
        #expect(Gestures.flags(["option"]) == .maskAlternate)
        #expect(Gestures.flags(nil) == [])
    }
}
