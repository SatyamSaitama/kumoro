import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroAccessTests {
    func handle(_ role: String, web: Bool = false, frame: CGRect = CGRect(x: 100, y: 100, width: 80, height: 24)) -> AXHandle {
        AXHandle(element: AXUIElementCreateApplication(getpid()), pid: getpid(), role: role, frame: frame, web: web)
    }

    @Test func nativeControlsArePressedAndFieldsFocused() {
        #expect(KumoroAccess.way(for: handle("AXButton")) == .press)
        #expect(KumoroAccess.way(for: handle("AXCheckBox")) == .press)
        #expect(KumoroAccess.way(for: handle("AXMenuItem")) == .press)
        #expect(KumoroAccess.way(for: handle("AXTextField")) == .focus)
        #expect(KumoroAccess.way(for: handle("AXSearchField")) == .focus)
    }

    @Test func webControlsHaveAXRoutesAndPasswordsAreExcluded() {
        #expect(KumoroAccess.way(for: handle("AXButton", web: true)) == .press)
        #expect(KumoroAccess.way(for: handle("AXTextField", web: true)) == .focus)
        #expect(KumoroAccess.way(for: handle("AXLink", web: true)) == .press)
        #expect(KumoroAccess.way(for: handle("AXPopUpButton", web: true)) == .press)
        #expect(KumoroAccess.way(for: handle("AXMenuItem", web: true)) == .press)
        #expect(KumoroAccess.way(for: handle("AXSecureTextField", web: true)) == nil)
        #expect(KumoroAccess.way(for: handle("AXSecureTextField")) == nil)
        #expect(KumoroAccess.way(for: handle("AXLink")) == nil)
        #expect(KumoroAccess.way(for: handle("AXStaticText")) == nil)
    }

    @Test func aControlThatMovedOrChangedIsNotTrusted() {
        let listed = CGRect(x: 100, y: 100, width: 80, height: 24)
        #expect(KumoroAccess.stale(listed: listed, now: listed, enabled: true) == nil)
        #expect(KumoroAccess.stale(listed: listed, now: listed.offsetBy(dx: 3, dy: 2), enabled: nil) == nil)
        #expect(KumoroAccess.stale(listed: listed, now: listed.offsetBy(dx: 0, dy: 30), enabled: true) == "it moved")
        #expect(KumoroAccess.stale(listed: listed, now: CGRect(x: 60, y: 100, width: 160, height: 24), enabled: true) == "it changed size")
        #expect(KumoroAccess.stale(listed: listed, now: CGRect(x: 90, y: 100, width: 100, height: 24), enabled: true) == nil)
        #expect(KumoroAccess.stale(listed: listed, now: CGRect(x: 80, y: 100, width: 120, height: 24), enabled: true) == "it changed size")
        #expect(KumoroAccess.stale(listed: listed, now: listed, enabled: false) == "it's disabled")
        #expect(KumoroAccess.stale(listed: listed, now: nil, enabled: true) == "it's no longer on screen")
    }

    @Test func handlesSurviveTheMergeIntoNumberedElements() {
        let h = handle("AXButton")
        let text = [ScreenElement(id: 1, text: "Send", rect: CGRect(x: 0.1, y: 0.1, width: 0.05, height: 0.02)),
                    ScreenElement(id: 2, text: "Inbox", rect: CGRect(x: 0.1, y: 0.5, width: 0.05, height: 0.02))]
        let controls = [ScreenControl(role: "button", label: "Send", rect: CGRect(x: 0.09, y: 0.09, width: 0.07, height: 0.04), handle: h)]
        let merged = ScreenControls.merge(text, controls)
        #expect(merged.map(\.text) == ["[button] Send", "Inbox"])
        #expect(merged.first?.handle == h)
        #expect(merged.last?.handle == nil)
    }

    @Test func traceCountsTurnsAndHowStepsWereSent() {
        var t = KumoroMetrics.Trace(started: 0, calls: 0)
        t.turn(lookMs: 200, modelMs: 1500, elements: 90, picture: 250_000)
        t.turn(lookMs: 180, modelMs: 1200, elements: 80, picture: 0)
        t.step("click", way: "accessibility", proof: "confirmed", ms: 40)
        t.step("type", way: "pointer", proof: "text read back", ms: 300)
        t.step("wait", way: "", proof: "no check", ms: 1000)
        #expect(t.turns == 2 && t.modelMs == 2700 && t.lookMs == 380 && t.elements == 170)
        #expect(t.ways == ["accessibility": 1, "pointer": 1, "wait": 1])
        #expect(t.proofs["confirmed"] == 1 && t.stepMs == 1340)
    }
}
