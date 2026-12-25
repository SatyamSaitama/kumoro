import Foundation
import Testing
@testable import Kumoro

/// Draws as you speak: talking through a flow chart, it's drawn while you talk.
@Suite(.serialized) struct KumoroSketchAlongTests {
    @MainActor @Test func speechIsHandedOverMidSentenceAndOnlyOnce() {
        let a = KumoroSketchAlong(request: "draw our signup flow as I explain it")
        #expect(a.take() == "draw our signup flow as I explain it")
        a.hear(partial: "first the user lands")                       // too few new words yet
        #expect(a.take() == nil)
        a.hear(partial: "first the user lands on the signup page")
        #expect(a.take() == "first the user lands on the signup page")
        a.hear(partial: "first the user lands on the signup page and enters")
        #expect(a.take() == nil)
        a.hear(final: "first the user lands on the signup page and enters an email")
        #expect(a.take() == "and enters an email")
        a.hear(final: "then we send a code")                          // next utterance starts fresh
        a.hear(final: "if the code is right they're in")
        #expect(a.take() == "then we send a code if the code is right they're in")
        a.finish()
        #expect(a.isDone)
    }

    @MainActor @Test func theDiagramGrowsAndACorrectionReplacesIt() {
        let a = KumoroSketchAlong(request: "flowchart")
        a.add(#"<svg viewBox="0 0 1000 700"><rect x="10" y="10" width="100" height="50"/></svg>"#)
        a.add(#"<svg viewBox="0 0 1000 700"><path d="M60 60 L60 120"/></svg>"#)
        #expect(a.svg.contains("<rect") && a.svg.contains("<path"))
        a.replace(#"<svg viewBox="0 0 1000 700"><circle cx="50" cy="50" r="20"/></svg>"#)
        #expect(a.svg.contains("<circle") && !a.svg.contains("<rect"))
        #expect(KumoroSketchAlong.replaces("REPLACE\nSAY: made it a decision\n<svg>…</svg>"))
        #expect(!KumoroSketchAlong.replaces("SAY: added email step\n<svg>…</svg>"))
    }

    @MainActor @Test func aLiveDrawingFollowsTheSpeechUntilYouSayDone() async {
        let box = ##"<svg viewBox="0 0 1000 700"><rect x="400" y="40" width="200" height="70" stroke="#1971c2"/><text x="420" y="85" font-size="22">Landing page</text></svg>"##
        let step = ##"<svg viewBox="0 0 1000 700"><path d="M500 110 L500 170" stroke="#1e1e1e"/><rect x="400" y="170" width="200" height="70" stroke="#1971c2"/><text x="420" y="215" font-size="22">Enter email</text></svg>"##
        let p = FakePlanner(["m live", "SAY: Title\n" + box, "SAY: Added email step\n" + step])
        let s = await makeSession(p, actor: RecordingActor())
        s.makePlanner = { _ in p }
        s.mode = .auto
        s.submit("draw a flowchart of our signup as I explain it")
        await waitUntil { s.sketchAlong != nil && p.turns.count >= 2 }
        #expect(p.turns[1].rawPrompt?.contains("sketching live") == true)
        s.heardFinal("first they land on the page and type their email")
        await waitUntil { p.turns.count >= 3 }
        #expect(p.turns[2].rawPrompt?.contains("NEW words just said: \"first they land on the page and type their email\"") == true)
        #expect(p.turns[2].rawPrompt?.contains("Landing page") == true, "the artist sees what's already drawn")
        s.heardFinal("that's it")
        await waitUntil { s.goal == nil }
        #expect(s.sketchAlong == nil && s.ink.paper != nil)
        #expect(s.ink.sketch.filter { $0.text != nil }.count == 2)
        #expect(s.reply == "Drew it as you talked.")
        #expect(p.turns.count == 3, "“that's it” finishes without another call")
        await s.end(reason: nil)
    }
}
