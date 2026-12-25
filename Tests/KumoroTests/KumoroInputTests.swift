import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroInputGuardTests {
    let lock = KumoroInputLock(pid: 10, app: "Safari", window: 5)
    func state(pid: pid_t? = 10, app: String = "Safari", window: CGWindowID? = 5, focus: Int = 1,
               role: String = "AXTextField", label: String = "Search", blocked: Bool = false) -> KumoroInputState {
        KumoroInputState(pid: pid, app: app, window: window, focus: focus, focusRole: role, focusLabel: label, blocked: blocked)
    }

    @Test func sameAppAndWindowMaySend() {
        #expect(KumoroInputGuard.problem(lock, state()) == nil)
    }

    @Test func anotherAppStopsInput() {
        #expect(KumoroInputGuard.problem(lock, state(pid: 11, app: "TextEdit")) == "The active app changed to TextEdit.")
    }

    @Test func aDialogOrOtherWindowStopsInput() {
        #expect(KumoroInputGuard.problem(lock, state(window: 6))?.contains("window or dialog") == true)
        #expect(KumoroInputGuard.problem(lock, state(window: nil))?.contains("closed") == true)
    }

    @Test func privacyStopsInput() {
        #expect(KumoroInputGuard.problem(lock, state(blocked: true))?.contains("private") == true)
    }

    @Test func typingStopsWhenFocusMovesToAnotherControl() {
        var typing = lock
        typing.focus = 1; typing.focusRole = "AXTextField"; typing.focusLabel = "Search"
        #expect(KumoroInputGuard.problem(typing, state()) == nil)
        #expect(KumoroInputGuard.problem(typing, state(focus: 2, role: "AXButton", label: "Delete"))?.contains("“Delete”") == true)
        // The page rebuilt the same field: same role and name in the same window.
        #expect(KumoroInputGuard.problem(typing, state(focus: 3)) == nil)
    }

    @Test func clicksCheckNothingNewSlidUnderThePointer() {
        let page = KumoroWindowUnder(window: 5, pid: 10, owner: "Safari", layer: 0)
        #expect(KumoroWindowUnder.problem(before: page, now: page) == nil)
        #expect(KumoroWindowUnder.problem(before: page, now: .init(window: 9, pid: 10, owner: "Safari", layer: 101))?.contains("new Safari window or menu") == true)
        #expect(KumoroWindowUnder.problem(before: page, now: .init(window: 3, pid: 44, owner: "Notification Center", layer: 23)) == "Notification Center appeared under the pointer.")
        #expect(KumoroWindowUnder.problem(before: page, now: nil) != nil)
    }

    @Test func windowUnderSkipsKumoroAndInvisibleWindows() {
        func w(_ id: Int, _ pid: Int, _ rect: CGRect, alpha: Double = 1) -> [String: Any] {
            [kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: NSNumber(value: pid),
             kCGWindowOwnerName as String: "App\(pid)", kCGWindowLayer as String: NSNumber(value: 0),
             kCGWindowAlpha as String: NSNumber(value: alpha),
             kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary]
        }
        let r = CGRect(x: 0, y: 0, width: 400, height: 300)
        var server = w(4, 70, r)
        server[kCGWindowOwnerName as String] = "Window Server"
        let list = [w(1, 99, r), w(2, 50, r, alpha: 0), server, w(3, 60, r)]
        #expect(KumoroWindowUnder.at(CGPoint(x: 10, y: 10), in: list, excluding: 99)?.window == 3)
        #expect(KumoroWindowUnder.at(CGPoint(x: 900, y: 10), in: list, excluding: 99) == nil)
    }

    /// A lingering notification lies unseen over the whole display. It once blocked 102 clicks in one run.
    @Test func anEmptyOverlayDoesNotCoverTheWindowBelow() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        func window(_ id: Int, _ pid: Int, layer: Int, _ rect: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: NSNumber(value: pid),
             kCGWindowOwnerName as String: "App\(pid)", kCGWindowLayer as String: NSNumber(value: layer),
             kCGWindowAlpha as String: NSNumber(value: 1), kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary]
        }
        let list = [window(1, 810, layer: 23, display), window(2, 20, layer: 0, display)]
        func under(_ takes: Bool) -> CGWindowID? {
            KumoroWindowUnder.at(CGPoint(x: 60, y: 270), in: list, excluding: 99, displays: [display], takes: { _ in takes })?.window
        }
        #expect(under(false) == 2)   // empty here: the page is what's under the pointer
        #expect(under(true) == 1)    // the banner itself really covers it
        // An ordinary window, or a small panel, always counts, whatever the hit test says.
        let panel = [window(3, 30, layer: 5, CGRect(x: 0, y: 200, width: 300, height: 200)), window(4, 40, layer: 0, display)]
        #expect(KumoroWindowUnder.at(CGPoint(x: 60, y: 270), in: panel, excluding: 99, displays: [display], takes: { _ in false })?.window == 3)
        #expect(KumoroWindowUnder.at(CGPoint(x: 60, y: 270), in: [panel[1]], excluding: 99, displays: [display], takes: { _ in false })?.window == 4)
    }
}

@Suite struct KumoroProofTests {
    @Test func clickExpectationsFollowTheControl() {
        #expect(KumoroProof.expectation(clicking: "text field") == .textFocus)
        #expect(KumoroProof.expectation(clicking: "search field") == .textFocus)
        #expect(KumoroProof.expectation(clicking: "button") == .anyChange)
        #expect(KumoroProof.expectation(clicking: "link") == .anyChange)
        #expect(KumoroProof.expectation(clicking: "") == .anyChange)
        #expect(KumoroProof.expectation(clicking: "dropdown") == .anyChange)
    }

    @Test func keyExpectations() {
        #expect(KumoroProof.expectation(keys: "cmd+l") == .textFocus)
        #expect(KumoroProof.expectation(keys: "cmd+t") == .newSurface)
        #expect(KumoroProof.expectation(keys: "return") == .anyChange)
    }

    @Test func typedTextIsFoundDespiteFormatting() {
        #expect(KumoroProof.shows("Don't stop", in: "Hello. Don’t stop", replaced: false))
        #expect(KumoroProof.shows("hello world", in: "hello world", replaced: true))
        #expect(!KumoroProof.shows("hello world", in: "hello world and more", replaced: true))
        #expect(!KumoroProof.shows("abc", in: "xyz", replaced: false))
        #expect(KumoroProof.shows("!!", in: "", replaced: false))   // nothing comparable
    }

    @Test func aChangedFocusedControlCountsAsTextFocus() {
        let before = KumoroEvidence(window: 1, title: "t", windows: 1, focusRole: "AXTextField", focusLabel: "Name", focus: 1)
        var after = before
        after.focus = 2   // a second field with the same role and name
        #expect(KumoroEvidence.satisfied(.textFocus, before: before, after: after))
        #expect(!KumoroEvidence.satisfied(.textFocus, before: before, after: before))
    }
}
