import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

/// Stop must let go of anything Kumoro is holding at once, and only once.
@Suite(.serialized) struct KumoroStopReleaseTests {
    @MainActor private func recording(_ body: () async -> Void) async -> [CGEventType] {
        var events: [CGEventType] = []
        Pointer.testSink = { t, _ in events.append(t) }
        defer { Pointer.testSink = nil }
        await body()
        return events
    }

    @MainActor @Test func aHeldButtonIsReleasedOnceWhoeverGetsThereFirst() async {
        let events = await recording {
            let owner = Pointer.Press()
            owner.begin(.leftMouseUp, .left, [])
            Pointer.post(.leftMouseDown, .init(x: 10, y: 10))
            owner.release(at: .init(x: 10, y: 10))    // Stop
            owner.release(at: .init(x: 10, y: 10))    // the gesture finishing afterwards
        }
        #expect(events == [.leftMouseDown, .leftMouseUp])
    }

    @MainActor @Test func waitsGiveUpAtOnceWhenStopped() async {
        let t = Task { @MainActor in
            await KumoroInputGuard.waitForKeyboard(-1, limit: 90)
        }
        try? await Task.sleep(for: .milliseconds(30))
        let start = ContinuousClock.now
        t.cancel()
        let waited = await t.value
        #expect(!waited)
        #expect(ContinuousClock.now - start < .seconds(45))   // far under the limit, however busy the test machine is
    }

    @MainActor @Test func openWaitStopsWhenCancelled() async {
        let t = Task { @MainActor in await KumoroExecutor.waitForOpen(from: nil, before: nil) }
        try? await Task.sleep(for: .milliseconds(20))
        let start = ContinuousClock.now
        t.cancel()
        _ = await t.value
        #expect(ContinuousClock.now - start < .milliseconds(200))
    }
}
