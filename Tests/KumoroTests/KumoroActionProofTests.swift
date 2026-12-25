import ApplicationServices
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroActionProofTests {
    @Test func controlsOnlyExposeSafeShortValues() {
        #expect(AXControlState.mayReadValue(role: "AXTextField", subrole: nil, label: "Name"))
        #expect(!AXControlState.mayReadValue(role: "AXTextField", subrole: "AXSecureTextField", label: "Name"))
        #expect(!AXControlState.mayReadValue(role: "AXTextField", subrole: nil, label: "Card number"))
        #expect(!AXControlState.mayReadValue(role: "AXSecureTextField", subrole: nil, label: "Name"))
        #expect(!AXControlState.mayReadValue(role: "AXTextArea", subrole: nil, label: "Document"))
        #expect(AXControlState.displayValue("Ada 512") == "Ada 512")
        #expect(AXControlState.displayValue("4111111111111111") == nil)
        #expect(AXControlState.displayValue("A\nB") == nil)
        #expect(AXControlState.displayValue(String(repeating: "X", count: 61)) == nil)
        #expect(AXControlState().summary == "")
        #expect(AXControlState(checked: false, enabled: false).summary == "unchecked, disabled")
        #expect(AXControlState(checked: true, focused: true, value: "Ada").summary == "checked, focused, value=“Ada”")
    }

    @Test func noImplicitReplacementOfExistingValues() {
        func allowed(_ current: String?, replace: Bool = false, role: String = "AXTextField", web: Bool = true) -> Bool {
            KumoroAccess.canSetValue(web: web, role: role, current: current, text: "Ada", replace: replace)
        }
        #expect(allowed(""))
        #expect(!allowed("Existing"))
        #expect(allowed("Existing", replace: true))
        #expect(!allowed(nil, replace: true))
        #expect(!allowed("", role: "AXSecureTextField"))
        #expect(!allowed("", role: "AXComboBox"))
        #expect(!allowed("", web: false))
        #expect(!KumoroAccess.canSetValue(web: true, role: "AXTextField", current: "", text: "a\nb", replace: true))
    }

    @Test func menuFallbackOnlyUsesSupportedAXActions() {
        #expect(KumoroAccess.pressAction(role: "AXButton", actions: []) == nil)
        #expect(KumoroAccess.pressAction(role: "AXButton", actions: ["AXShowMenu"]) == nil)
        #expect(KumoroAccess.pressAction(role: "AXPopUpButton", actions: ["AXShowMenu"]) == "AXShowMenu")
        #expect(KumoroAccess.pressAction(role: "AXMenuItem", actions: ["AXPress"]) == "AXPress")
        #expect(KumoroAccess.pressAction(role: "AXPopUpButton", actions: ["AXShowMenu", "AXPress"]) == "AXPress")
    }

    @Test func calculatorNeedsANewReading() {
        #expect(!KumoroCalculatorBatch.changed(before: [], after: ["8"]))
        #expect(!KumoroCalculatorBatch.changed(before: ["8"], after: []))
        #expect(!KumoroCalculatorBatch.changed(before: ["8", "0"], after: ["8"]))
        #expect(KumoroCalculatorBatch.changed(before: ["8"], after: ["88"]))
    }

    @Test func calculatorProofIgnoresFlashesAndUsesTheLastStableFrame() throws {
        let watch = KumoroPixelWatch()
        let area = CGRect(x: 0, y: 0, width: 200, height: 200)
        let display = CGRect(x: 0, y: 0, width: 200, height: 100)
        watch.start(area: area)
        func frame(_ at: Double, _ top: UInt8, _ bottom: UInt8) -> KumoroPixelWatch.Grid {
            .init(at: at, cols: 2, rows: 2, cells: [top, 0, bottom, 0])
        }
        watch.add(frame(0, 0, 0))
        let mark = try #require(watch.mark(region: display, now: 1))
        watch.add(frame(1.1, 0, 180))
        #expect(!watch.settledChange(mark, now: 1.2))
        watch.add(frame(1.3, 180, 0))
        #expect(!watch.settledChange(mark, now: 1.31))
        watch.add(frame(1.34, 0, 0))
        #expect(!watch.settledChange(mark, now: 1.5))
        watch.add(frame(1.6, 180, 0))
        watch.add(frame(1.67, 180, 180))
        #expect(watch.settledChange(mark, now: 1.68))
        watch.stop()
        #expect(!watch.settledChange(mark, now: 1.7))
    }
}
