import CoreGraphics
import Testing
@testable import Kumoro

/// with multiple monitors the control should jump to the monitor Kumoro is watching.
@Suite struct KumoroFollowMonitorTests {
    // A laptop at the origin and a 1080p monitor to its left (Quartz global points).
    let displays: [(id: CGDirectDisplayID, bounds: CGRect)] = [(1, CGRect(x: 0, y: 0, width: 1512, height: 982)),
                                                               (2, CGRect(x: -1920, y: -98, width: 1920, height: 1080))]

    @Test func theOrbStaysWithTheDrawingNotTheWindowBeingRead() {
        let sheet = CGRect(x: 200, y: 250, width: 900, height: 600), mac = CGRect(x: 0, y: 0, width: 1512, height: 982), other = CGRect(x: 1600, y: 0, width: 1200, height: 900)
        #expect(KumoroSession.stage(paper: sheet, camera: nil, reading: other, acted: true) == sheet)
        #expect(KumoroSession.stage(paper: nil, camera: mac, reading: other, acted: true) == mac)
        #expect(KumoroSession.stage(paper: nil, camera: nil, reading: other, acted: false) == nil)     // only looking: it stays with you
        #expect(KumoroSession.stage(paper: nil, camera: nil, reading: other, acted: true) == other)    // working there: it goes there
    }

    @Test func picksTheMonitorHoldingMostOfTheWindow() {
        #expect(KumoroControlController.display(for: CGRect(x: 100, y: 100, width: 800, height: 600), among: displays) == 1)
        #expect(KumoroControlController.display(for: CGRect(x: -1500, y: 50, width: 900, height: 700), among: displays) == 2)
        // Straddling the edge: mostly on the external monitor.
        #expect(KumoroControlController.display(for: CGRect(x: -700, y: 0, width: 900, height: 500), among: displays) == 2)
    }

    @Test func offscreenOrEmptyAreasDontMoveIt() {
        #expect(KumoroControlController.display(for: CGRect(x: 5000, y: 5000, width: 100, height: 100), among: displays) == nil)
        #expect(KumoroControlController.display(for: .zero, among: displays) == nil)
    }
}
