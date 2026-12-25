import CoreGraphics
import Testing
@testable import Kumoro

/// Live Stickman Hook run (22 Dec): the macOS "bypass the private window picker" prompt sat over Chrome and the model
/// sent `c e67` on its Allow button. The gate paused for a yes; granting screen access must never be Kumoro's step.
@Suite struct KumoroSystemPromptTests {
    // Recognized text from that run, split across lines the way the look listed it.
    static let promptLines = ["Stickman Hook", "\"Kumoro\" is requesting to bypass", "Quick play", "the system private window",
                              "picker and directly access your", "screen and audio.", "This will allow Kumoro to record your",
                              "screen and system audio, including", "Allow", "Open System Settings"]

    @Test func recognizesMacOSPermissionPrompts() {
        #expect(KumoroGate.showsSystemPrompt(Self.promptLines))
        #expect(KumoroGate.showsSystemPrompt(["“Kumoro” would like to control this computer using accessibility features.", "Deny", "Open System Settings"]))
        #expect(KumoroGate.showsSystemPrompt(["\"Terminal\" would like to access", "files in your Documents folder.", "Don’t Allow", "Allow"]))
        #expect(!KumoroGate.showsSystemPrompt(["Cookie settings", "Allow all", "Reject"]), "an ordinary page")
        #expect(!KumoroGate.showsSystemPrompt(["Stickman Hook", "Quick play", "Level 4"]))
    }

    @Test func blocksAnsweringThePromptEvenWhenAsked() {
        var c = KumoroGate.Context(label: "Allow", role: "", app: "Google Chrome")
        c.systemPrompt = true
        for label in ["Allow", "Open System Settings", "Don’t Allow", "OK", "Always Allow"] {
            c.label = label
            for step in [KumoroStep.click(.element("e67"), button: "left", count: 1), .press(.point(CGPoint(x: 813, y: 378)), seconds: 0.3)] {
                for p in [KumoroPermission.pauseOnRisk, .askEveryTime] {
                    #expect(KumoroGate.check(step, c, permission: p) == .block(KumoroGate.systemPromptRefusal), "\(label) \(p)")
                }
            }
        }
        for key in ["return", "enter", "space", "cmd+return"] {
            c.label = ""
            #expect(KumoroGate.check(.key(key), c, permission: .pauseOnRisk) == .block(KumoroGate.systemPromptRefusal), "\(key)")
        }
    }

    @Test func gameplayAndOrdinaryAllowButtonsAreUnchanged() {
        var c = KumoroGate.Context(label: "Quick play", role: "button", app: "Google Chrome")
        c.systemPrompt = true
        // The game itself stays playable while the prompt waits for the owner.
        #expect(KumoroGate.check(.click(.element("e52"), button: "left", count: 1), c, permission: .pauseOnRisk) == .allow)
        #expect(KumoroGate.check(.key("tab"), c, permission: .pauseOnRisk) == .allow)
        // Without a system prompt, an "Allow" button on a web page still pauses for the user, as before.
        let page = KumoroGate.Context(label: "Allow", role: "button", app: "Google Chrome")
        guard case .pause = KumoroGate.check(.click(.element("e9"), button: "left", count: 1), page, permission: .pauseOnRisk) else {
            Issue.record("page Allow should pause"); return
        }
    }
}

/// "safety checks that pause before are sometimes annoying … it should be minimal."
@Suite struct KumoroMinimalPauseTests {
    typealias C = KumoroGate.Context
    func paused(_ step: KumoroStep, _ c: C) -> Bool {
        if case .pause = KumoroGate.check(step, c, permission: .pauseOnRisk) { return true } else { return false }
    }
    let click = KumoroStep.click(.element("e1"), button: "left", count: 1)

    @Test func everydayEditsRunWithoutAsking() {
        let excel = C(label: "Microsoft Excel · Content Area", role: "AXLayoutArea", app: "Microsoft Excel")
        for key in ["delete", "forwarddelete", "cmd+x", "cmd+v", "cmd+w", "cmd+shift+w"] {
            #expect(!paused(.key(key), excel), "\(key)")
        }
        for label in ["Remove filter", "Archive", "Format", "Share", "Reply All"] {
            #expect(!paused(click, C(label: label, app: "Safari")), "\(label)")
        }
    }

    @Test func stepsThatReachPeopleMoneyOrCantBeUndoneStillAsk() {
        for label in ["Send", "Submit order", "Pay now", "Delete account", "Discard draft", "Book now", "Sign out", "Uninstall", "Confirm transfer"] {
            #expect(paused(click, C(label: label, app: "Safari")), "\(label)")
        }
        let mail = C(label: "Mail", role: "", app: "Mail")
        for key in ["cmd+return", "cmd+delete", "cmd+shift+k", "cmd+q"] {
            #expect(paused(.key(key), mail), "\(key)")
        }
        // Ask-every-time still asks for everything, and watch-only still blocks.
        guard case .pause = KumoroGate.check(.key("delete"), mail, permission: .askEveryTime) else { Issue.record("ask every time"); return }
        #expect(KumoroGate.check(.key("delete"), mail, permission: .observeOnly) != .allow)
    }
}
