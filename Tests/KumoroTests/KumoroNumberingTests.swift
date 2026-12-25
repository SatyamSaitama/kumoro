import ApplicationServices
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroNumberingTests {
    private let view = KumoroViewport(frame: CGRect(x: 0, y: 0, width: 1000, height: 1000), pictureSize: CGSize(width: 1000, height: 1000))

    /// `y` in points; `h` makes it a control with its own identity.
    private func thing(_ text: String, y: CGFloat, h: Int? = nil) -> ScreenElement {
        let rect = CGRect(x: 0.1, y: y / 1000 - 0.01, width: 0.2, height: 0.02)
        let handle = h.map { AXHandle(element: AXUIElementCreateApplication(pid_t(920_000 + $0)), pid: 1, role: "AXButton", frame: .zero, web: true) }
        return ScreenElement(id: 0, text: text, rect: rect, handle: handle)
    }
    private func show(_ n: inout KumoroNumbering, _ list: [ScreenElement], app: String = "Safari") -> [Int] {
        let numbered = n.number(list, in: view, app: app)
        let look = KumoroLook(viewport: view, elements: numbered.map { .init(id: "e\($0.id)", text: $0.text, rect: $0.rect, role: "", handle: $0.handle) },
                               jpeg: nil, app: app, window: "", url: nil)
        n.commit(look)
        return numbered.map(\.id)
    }

    /// The Calculator run: one stray bit of text appeared and every key moved up by one.
    @Test func strayTextDoesNotShiftTheRest() {
        var n = KumoroNumbering()
        #expect(show(&n, [thing("7", y: 100, h: 1), thing("8", y: 200, h: 2), thing("9", y: 300)]) == [1, 2, 3])
        #expect(show(&n, [thing("AC", y: 50), thing("7", y: 100, h: 1), thing("8", y: 200, h: 2), thing("9", y: 300)]) == [4, 1, 2, 3])
        #expect(show(&n, [thing("7", y: 100, h: 1), thing("8", y: 200, h: 2), thing("9", y: 300)]) == [1, 2, 3])
    }

    @Test func aNumberIsNeverReusedInATask() {
        var n = KumoroNumbering()
        _ = show(&n, [thing("A", y: 100), thing("B", y: 200), thing("C", y: 300)])
        _ = show(&n, [thing("A", y: 100), thing("C", y: 300)])
        #expect(show(&n, [thing("A", y: 100), thing("B", y: 200), thing("C", y: 300)]) == [1, 4, 3])
    }

    @Test func readingDoesNotAdvanceAnything() {
        var n = KumoroNumbering()
        let list = [thing("A", y: 100), thing("Pro", y: 200, h: 1), thing("Pro", y: 220, h: 2), thing("0", y: 400), thing("0", y: 500)]
        let first = show(&n, list)
        #expect(n.number(list, in: view, app: "Safari").map(\.id) == first)
        _ = n.number([thing("Other", y: 100)], in: view, app: "Safari")
        #expect(n.number(list, in: view, app: "Safari").map(\.id) == first)
    }

    @Test func aControlKeepsItsNumberWhenItMovesOrIsRenamedInPlace() {
        var n = KumoroNumbering()
        _ = show(&n, [thing("Play", y: 100, h: 1), thing("Next", y: 200, h: 2)])
        #expect(show(&n, [thing("Next", y: 100, h: 2), thing("Pause", y: 103, h: 1)]) == [2, 1])
        // The same row showing something else, somewhere else, is a new thing.
        #expect(show(&n, [thing("Stop", y: 700, h: 1)]) == [3])
    }

    @Test func twinsNeverSwapNumbers() {
        var n = KumoroNumbering()
        _ = show(&n, [thing("Pro", y: 160, h: 1), thing("Pro", y: 180, h: 2)])
        #expect(show(&n, [thing("Pro", y: 160, h: 2), thing("Pro", y: 180, h: 1)]) == [2, 1])
        // Without identity: in place they keep their numbers; after a scroll by one row both are new.
        var m = KumoroNumbering()
        let rows = [thing("Mugs", y: 80), thing("Add", y: 100), thing("Bowls", y: 120), thing("Add", y: 140)]
        #expect(show(&m, rows) == [1, 2, 3, 4])
        #expect(show(&m, rows) == [1, 2, 3, 4])
        let scrolled = show(&m, [thing("Bowls", y: 80), thing("Add", y: 100), thing("Cups", y: 120), thing("Add", y: 140)])
        #expect(Set(scrolled).isDisjoint(with: [2, 4]))
    }

    @Test func scrollAreasAndAppChanges() {
        var n = KumoroNumbering()
        _ = show(&n, [thing("[scroll area] List — at the top", y: 500), thing("[button] close", y: 20)])
        #expect(show(&n, [thing("[scroll area] List — 45% down", y: 500), thing("[button] close", y: 20)]) == [1, 2])
        #expect(show(&n, [thing("[button] close", y: 20)], app: "Notes") == [3])
    }

    @Test func numbersAreAlwaysUnique() {
        var n = KumoroNumbering(), rng = SeededRNG(state: 7)
        let names = ["OK", "Pro", "0", "0", "Add", "[scroll area] — 5% down"]
        for _ in 0..<60 {
            let list = (0..<14).map { _ in
                thing(names.randomElement(using: &rng)!, y: CGFloat(Int.random(in: 1...40, using: &rng) * 12), h: Bool.random(using: &rng) ? Int.random(in: 1...9, using: &rng) : nil)
            }
            let ids = show(&n, list)
            #expect(Set(ids).count == ids.count)
        }
    }
}
