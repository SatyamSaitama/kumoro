import Testing
@testable import Kumoro

/// The page retitled itself ("Verified N") right after the City field was typed, and the
/// strict title check reported "binding lost" on 4 of 4 Chrome runs although the value was right.
@Suite struct KumoroEditBindingTests {
    let before = KumoroAnchor(pid: 42, app: "Google Chrome", window: 7, title: "Field 3", at: 0)

    @Test func aRetitleBeforeTypingStopsTheEdit() {
        let retitled = KumoroAnchor(pid: 42, app: "Google Chrome", window: 7, title: "Inbox (3)", at: 1)
        #expect(!KumoroAnchor.sameEdit(before, now: retitled, dispatched: false), "another tab or page before typing")
        #expect(KumoroAnchor.sameEdit(before, now: before, dispatched: false))
    }

    @Test func aRetitleCausedByTheEditIsTolerated() {
        let retitled = KumoroAnchor(pid: 42, app: "Google Chrome", window: 7, title: "Verified 3", at: 1)
        #expect(KumoroAnchor.sameEdit(before, now: retitled, dispatched: true))
    }

    @Test func anotherWindowOrAppStillStopsItAfterTyping() {
        let otherWindow = KumoroAnchor(pid: 42, app: "Google Chrome", window: 8, title: "Field 3", at: 1)
        let otherApp = KumoroAnchor(pid: 43, app: "Mail", window: 9, title: "Inbox", at: 1)
        #expect(!KumoroAnchor.sameEdit(before, now: otherWindow, dispatched: true))
        #expect(!KumoroAnchor.sameEdit(before, now: otherApp, dispatched: true))
        #expect(!KumoroAnchor.sameEdit(before, now: nil, dispatched: true), "focus unknown")
    }
}
