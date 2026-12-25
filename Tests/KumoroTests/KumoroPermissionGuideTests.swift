import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

struct KumoroPermissionGuideLayoutTests {
    typealias Layout = KumoroPermissionGuideLayout
    /// A 1440×900 laptop with a menu bar and a Dock.
    let laptop = CGRect(x: 0, y: 70, width: 1440, height: 805)

    private func window(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 720, height: 640) }

    /// Touching edges is fine; sharing any area isn't.
    private func clear(_ a: CGRect, _ b: CGRect) -> Bool {
        a.maxX <= b.minX || b.maxX <= a.minX || a.maxY <= b.minY || b.maxY <= a.minY
    }

    @Test func windowListBoundsBecomeAppKitBounds() {
        #expect(Layout.appKit(CGRect(x: 100, y: 50, width: 720, height: 640), primaryHeight: 900) == CGRect(x: 100, y: 210, width: 720, height: 640))
        // A display above and to the left of the main one has negative window-list coordinates.
        #expect(Layout.appKit(CGRect(x: -1900, y: -300, width: 700, height: 600), primaryHeight: 900) == CGRect(x: -1900, y: 600, width: 700, height: 600))
    }

    @Test func sitsOnTheListSideWhenThereIsRoom() {
        #expect(Layout.place(beside: window(360, 150), screens: [laptop])
                == .init(frame: CGRect(x: 1092, y: 428, width: 248, height: 212), side: .right))
    }

    @Test func movesToTheOtherSideAtTheScreenEdge() {
        let spot = Layout.place(beside: window(700, 150), screens: [laptop])
        #expect(spot?.side == .left)
        #expect(spot?.frame.maxX == 688)
    }

    @Test func keepsItsSideUntilItNoLongerFits() {
        #expect(Layout.place(beside: window(360, 150), screens: [laptop], keeping: .left)?.side == .left)
        #expect(Layout.place(beside: window(100, 150), screens: [laptop], keeping: .left)?.side == .right)
        #expect(Layout.place(beside: window(360, 150), screens: [laptop], keeping: .sidebar)?.side == .right)
    }

    @Test func staysOnScreenWhenTheWindowHangsOffTheBottom() {
        #expect(Layout.place(beside: window(360, -400), screens: [laptop])?.frame.minY == 78)
    }

    @Test func usesTheSpaceBelowOrAboveOnANarrowScreen() {
        let portrait = CGRect(x: 0, y: 0, width: 900, height: 1600)
        #expect(Layout.place(beside: window(90, 900), screens: [portrait])
                == .init(frame: CGRect(x: 426, y: 676, width: 248, height: 212), side: .below))
        #expect(Layout.place(beside: window(90, 20), screens: [portrait])?.side == .above)
    }

    @Test func onASmallScreenItCoversOnlyTheSidebar() {
        let settings = CGRect(x: 152, y: 10, width: 720, height: 620)
        let spot = Layout.place(beside: settings, screens: [CGRect(x: 0, y: 0, width: 1024, height: 640)])
        #expect(spot?.side == .sidebar)
        #expect(spot.map { clear($0.frame, Layout.list(in: settings)) } == true)
    }

    @Test func showsNothingRatherThanCoverTheList() {
        let screen = CGRect(x: 0, y: 0, width: 740, height: 660)
        #expect(Layout.place(beside: screen, screens: [screen]) == nil)
        #expect(Layout.place(beside: window(0, 0), screens: []) == nil)
    }

    @Test func prefersTheWindowsOwnDisplayAndThenAnother() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 875), right = CGRect(x: 1440, y: 0, width: 1920, height: 1055)
        // Against the shared edge: the left side of the same display, not the display next door.
        let sameDisplay = Layout.place(beside: window(720, 100), screens: [main, right])
        #expect(sameDisplay?.side == .left)
        #expect(sameDisplay.map { main.contains($0.frame) } == true)
        // Filling its display: the one next door.
        let nextDoor = Layout.place(beside: main, screens: [main, right])
        #expect(nextDoor?.side == .right)
        #expect(nextDoor.map { right.contains($0.frame) } == true)
        // Wherever the window is, its own display wins over the order displays are listed in.
        #expect(Layout.place(beside: window(1500, 200), screens: [main, right]).map { right.contains($0.frame) } == true)
    }

    @Test func neverCoversTheListAnywhereOnThreeDisplays() {
        let screens = [laptop, CGRect(x: -1920, y: -200, width: 1920, height: 1055), CGRect(x: 0, y: 900, width: 1512, height: 944)]
        var bad: [CGRect] = []
        for x in stride(from: CGFloat(-1900), through: 900, by: 37) {
            for y in stride(from: CGFloat(-150), through: 1300, by: 41) {
                let settings = window(x, y)
                guard let spot = Layout.place(beside: settings, screens: screens),
                      screens.contains(where: { $0.contains(spot.frame) }),
                      clear(spot.frame, Layout.list(in: settings)) else { bad.append(settings); continue }
            }
        }
        #expect(bad.isEmpty)
    }

    @Test func theArrowPointsBackAtTheWindow() {
        #expect(Layout.Side.right.arrow == "arrow.left")
        #expect(Layout.Side.left.arrow == "arrow.right")
        #expect(Layout.Side.below.arrow == "arrow.up")
        #expect(Layout.Side.above.arrow == "arrow.down")
        #expect(Layout.Side.sidebar.arrow == "arrow.right")
    }

    @Test func findsTheMainWindowAmongSheetsMenusAndOtherApps() {
        func entry(_ pid: pid_t, _ r: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: r.dictionaryRepresentation as NSDictionary]
        }
        let main = CGRect(x: 200, y: 100, width: 720, height: 640)
        let list = [entry(42, CGRect(x: 0, y: 0, width: 1440, height: 25), layer: 25),
                    entry(42, CGRect(x: 350, y: 200, width: 420, height: 310)),
                    entry(42, main),
                    entry(42, CGRect(x: 0, y: 0, width: 1400, height: 800), alpha: 0),
                    entry(7, CGRect(x: 0, y: 0, width: 1440, height: 875))]
        #expect(Layout.settingsWindow(in: list, pid: 42) == main)
        #expect(Layout.settingsWindow(in: list, pid: 99) == nil)
        #expect(Layout.settingsWindow(in: [entry(42, CGRect(x: 0, y: 0, width: 260, height: 120))], pid: 42) == nil)
    }
}

struct KumoroPermissionGuideFlowTests {
    typealias Flow = KumoroPermissionGuideFlow
    private let away = Flow.Look(window: true, frontmost: false)
    private let closed = Flow.Look(window: false, frontmost: false)

    private func guiding() -> Flow {
        var flow = Flow(at: 0)
        flow.update(.init(), at: 0)
        return flow
    }

    @Test func waitsForSystemSettingsToBeInFront() {
        var flow = Flow(at: 0)
        flow.update(closed, at: 1)
        #expect(flow.stage == .waiting)
        flow.update(away, at: 2)
        #expect(flow.stage == .waiting)
        flow.update(.init(), at: 3)
        #expect(flow.stage == .guiding)
    }

    @Test func givesUpWhenSystemSettingsNeverOpens() {
        var flow = Flow(at: 0)
        flow.update(closed, at: 90)
        #expect(flow.stage == .waiting)
        flow.update(closed, at: 91)
        #expect(flow.stage == .finished)
        flow.update(.init(), at: 92)
        #expect(flow.stage == .finished)
    }

    @Test func hidesWhenTheWindowClosesAndComesBackWithIt() {
        var flow = guiding()
        flow.update(closed, at: 0.5)
        #expect(flow.stage == .guiding)
        flow.update(closed, at: 0.7)
        #expect(flow.stage == .hidden)
        flow.update(.init(), at: 3)
        #expect(flow.stage == .guiding)
    }

    @Test func stepsAsideAfterAWhileInAnotherAppThenEnds() {
        var flow = guiding()
        flow.update(away, at: 4.9)
        #expect(flow.stage == .guiding)
        flow.update(away, at: 5.1)
        #expect(flow.stage == .hidden)
        flow.update(away, at: 125)
        #expect(flow.stage == .hidden)
        flow.update(away, at: 126)
        #expect(flow.stage == .finished)
    }

    @Test func neverHidesInTheMiddleOfADrag() {
        var flow = guiding()
        flow.update(.init(window: false, frontmost: false, dragging: true), at: 30)
        #expect(flow.stage == .guiding)
        flow.update(away, at: 34)
        #expect(flow.stage == .guiding)
        flow.update(away, at: 36)
        #expect(flow.stage == .hidden)
    }

    @Test func confirmsTheGrantBrieflyEvenIfSettingsIsClosed() {
        var flow = guiding()
        flow.update(.init(granted: true), at: 10)
        #expect(flow.stage == .granted)
        flow.update(.init(window: false, frontmost: false, granted: true), at: 15)
        #expect(flow.stage == .granted)
        flow.update(.init(granted: true), at: 16)
        #expect(flow.stage == .finished)
    }

    @Test func aGrantNobodyWasWatchingEndsQuietly() {
        for look in [Flow.Look(window: false, frontmost: false, granted: true), .init(window: true, frontmost: false, granted: true)] {
            var flow = Flow(at: 0)
            flow.update(look, at: 1)
            #expect(flow.stage == .finished)
        }
        // Back from the password sheet: the guide had stepped aside, but they were in the middle of this.
        var flow = guiding()
        flow.update(away, at: 6)
        #expect(flow.stage == .hidden)
        flow.update(.init(window: true, frontmost: false, granted: true), at: 7)
        #expect(flow.stage == .granted)
    }

    @Test func offersReopeningOnlyOnceTheGrantIsOverdue() {
        #expect(!Flow(at: 0).offersReopen(at: 60))
        var flow = guiding()
        #expect(!flow.offersReopen(at: 19))
        #expect(flow.offersReopen(at: 21))
        #expect(!flow.dropped)
        flow.drop(at: 5)
        #expect(flow.dropped)
        #expect(!flow.offersReopen(at: 7))
        #expect(flow.offersReopen(at: 9))
    }
}

struct KumoroPermissionGuideCardTests {
    typealias Card = KumoroPermissionGuideCard

    @Test func guidesOnlyThePanesThatTakeADroppedApp() {
        #expect(Card.subject(.screenRecording) == .screenRecording)
        #expect(Card.subject(.systemAudio) == .screenRecording)
        #expect(Card.subject(.accessibility) == .accessibility)
        #expect(Card.subject(.microphone) == nil)
        #expect(Card.subject(.speechRecognition) == nil)
    }

    @Test func onlyAnAppBundleCanBeDragged() {
        #expect(Card.canDrag(URL(fileURLWithPath: "/Users/me/build out/Kumoro.app", isDirectory: true)))
        #expect(!Card.canDrag(URL(fileURLWithPath: "/Users/me/.build/debug", isDirectory: true)))
        #expect(URL(string: "https://example.com/Kumoro.app").map(Card.canDrag) == false)
    }

    @Test func saysWhichListAndWhatIsLeft() {
        #expect(Card(kind: .screenRecording, twoLists: true).line == "Drag Kumoro into the top list")
        #expect(Card(kind: .screenRecording, twoLists: false).line == "Drag Kumoro into the list")
        #expect(Card(kind: .accessibility, twoLists: true).line == "Drag Kumoro into the list")
        #expect(Card(stale: true).hint.contains("old one"))
        #expect(Card(dropped: true, stale: true).line.contains("switch"))
        #expect(Card(dropped: true, offersReopen: true).hint.contains("Reopen"))
        #expect(Card(granted: true, dropped: true, stale: true).line == "Kumoro is on")
    }

    @Test func reopeningPassesThePathWholeAndNeverAsShellText() {
        let path = "/Users/me/My \"$(odd)\" folder/Kumoro.app"
        let arguments = KumoroReopen.arguments(pid: 123, bundle: path)
        #expect(arguments.last == path)
        #expect(arguments.dropLast().last == "123")
        #expect(arguments.first == "-c")
        #expect(!arguments[1].contains("Kumoro.app"))
    }
}
