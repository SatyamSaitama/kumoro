import CoreGraphics
import Testing
@testable import Kumoro

/// Live Excel run: letters posted to the app were overtaken by Return sent on the system stream
/// ("INVOICE" → "INVO" in A1, "…ICE" in A2). Unreadable fields now type on the ordered system stream.
@Suite struct KumoroTypingOrderTests {
    @Test func unreadableFieldsTypeOnTheOrderedStream() {
        #expect(KumoroExecutor.initialDelivery(pid: 501, fieldReadable: false) == .system)
        #expect(KumoroExecutor.initialDelivery(pid: nil, fieldReadable: true) == .system)
        // A readable field keeps app delivery: the probe reads it back and falls back when letters go missing.
        #expect(KumoroExecutor.initialDelivery(pid: 501, fieldReadable: true) == .app(501))
    }

    @Test func routineStepsAreNotQuestions() {
        // Laptops run asked "Should I open each of these five models' pages…?" before doing the obvious.
        #expect(KumoroPrompt.system.contains("Never ask permission for a routine next step toward the goal"))
    }
}

/// Live Excel run: "Keyboard focus moved to a textarea. Stopped after 4 of 7 characters." The first key opened the
/// cell editor (grid "layoutarea" → AXTextArea) and the guard stopped typing at "INVO".
@Suite struct KumoroTypeToEditTests {
    let grid = KumoroInputLock(pid: 77, app: "Microsoft Excel", window: 3, focus: 100, focusRole: "AXLayoutArea", focusLabel: "content area")
    func state(_ role: String, focus: Int = 200, window: CGWindowID? = 3, pid: pid_t = 77) -> KumoroInputState {
        KumoroInputState(pid: pid, app: "Microsoft Excel", window: window, focus: focus, focusRole: role, focusLabel: "", blocked: false)
    }

    @Test func aGridCellOpeningItsEditorIsPartOfTheTyping() {
        let editor = state("AXTextArea")
        #expect(KumoroInputGuard.problem(grid, editor) != nil, "the plain guard still sees a move")
        #expect(KumoroInputGuard.entersEditor(grid, editor))
        // Tab or Return closes the editor: back on the grid passes the plain guard, and the next cell's editor
        // (a new element) is allowed too. Second live run stopped at "focus moved to “Content Area”".
        #expect(KumoroInputGuard.problem(grid, state("AXLayoutArea", focus: 100)) == nil)
        #expect(KumoroInputGuard.entersEditor(grid, state("AXTextArea", focus: 201)))
    }

    @Test func otherMovesStillStopTyping() {
        #expect(!KumoroInputGuard.entersEditor(grid, state("AXSecureTextField")), "never a password field")
        #expect(!KumoroInputGuard.entersEditor(grid, state("AXTextArea", window: 4)), "another window")
        #expect(!KumoroInputGuard.entersEditor(grid, state("AXTextArea", pid: 78)), "another app")
        #expect(!KumoroInputGuard.entersEditor(grid, state("AXButton")), "not an editor")
        let field = KumoroInputLock(pid: 77, app: "Safari", window: 3, focus: 5, focusRole: "AXTextField", focusLabel: "City")
        #expect(!KumoroInputGuard.entersEditor(field, state("AXTextArea")), "text field to another text field is a real move")
        #expect(!KumoroInputGuard.entersEditor(field, state("AXWebArea")), "a web form field to the page body is a real move")
    }

    @Test func aCellEditorClosingBackToTheGridIsPartOfTheTyping() {
        // Third live run: the look saw [textfield] (an open cell editor) and focus settled on “Content Area” mid-word.
        let editor = KumoroInputLock(pid: 77, app: "Microsoft Excel", window: 3, focus: 9, focusRole: "AXTextField", focusLabel: "")
        #expect(KumoroInputGuard.entersEditor(editor, state("AXLayoutArea", focus: 100)))
        #expect(!KumoroInputGuard.entersEditor(editor, state("AXLayoutArea", focus: 100, window: 4)))
    }

    @Test func excelsUnreadableEditorWindowAndEditorSwapsArePartOfTheTyping() {
        // Live: "typing stopped after 4 of 13 characters: The Microsoft Excel window closed or can’t be read." and
        // "stopped after 8 of 44 characters: Keyboard focus moved to a textarea."
        let grid = KumoroInputLock(pid: 77, app: "Microsoft Excel", window: 3, focus: 1, focusRole: "AXLayoutArea", focusLabel: "Content Area")
        #expect(KumoroInputGuard.entersEditor(grid, state("AXTextArea", focus: 9, window: nil)))
        #expect(!KumoroInputGuard.entersEditor(grid, state("AXButton", focus: 9, window: nil)), "an unreadable window with no editor still stops")
        let bar = KumoroInputLock(pid: 77, app: "Microsoft Excel", window: 3, focus: 9, focusRole: "AXTextField", focusLabel: "")
        #expect(KumoroInputGuard.entersEditor(bar, state("AXTextArea", focus: 10)))
        let named = KumoroInputLock(pid: 77, app: "Safari", window: 3, focus: 5, focusRole: "AXTextField", focusLabel: "City")
        #expect(!KumoroInputGuard.entersEditor(named, state("AXTextField", focus: 6)), "a named field to another field is a real move")
    }
}

/// Live Excel run: "typing stopped after 4 of 98 characters: The Microsoft Excel window closed or can’t be read."
@Suite struct KumoroTypingSettleTests {
    @MainActor @Test func aMomentarilyUnreadableWindowIsLookedAtAgain() async {
        var answers: [String?] = ["The Microsoft Excel window closed or can’t be read.", nil]
        let settled = await KumoroExecutor.settledProblem({ answers.isEmpty ? nil : answers.removeFirst() }, pause: {})
        #expect(settled == nil)
    }

    @MainActor @Test func aWindowThatStaysGoneStillStopsTyping() async {
        var looks = 0
        let gone = await KumoroExecutor.settledProblem({ looks += 1; return "The Microsoft Excel window closed or can’t be read." }, pause: {})
        #expect(gone != nil && looks == 4)
        var other = 0
        let moved = await KumoroExecutor.settledProblem({ other += 1; return "The active app changed to Mail." }, pause: {})
        #expect(moved == "The active app changed to Mail." && other == 1, "other problems stop at once")
    }
}
