import Foundation
import Testing
@testable import Kumoro

@MainActor @Suite(.serialized) struct KumoroEverydayTests {
    @Test func timerRequestIsLocalAndRings() async {
        let center = KumoroTimerCenter.shared
        center.cancelAll()
        var rang: [String] = []
        let saved = center.ring
        center.ring = { rang.append($0) }
        defer { center.ring = saved; center.cancelAll() }

        let p = FakePlanner([])
        let a = RecordingActor()
        let s = await makeSession(p, actor: a)
        let asked = Date()
        s.submit("Set a timer for one minute")
        await waitUntil(3) { s.reply != nil }
        #expect(s.reply?.contains("Timer set for 1 minute") == true)
        #expect(p.turns.isEmpty && p.goals.isEmpty, "no model call")
        #expect(a.ran.isEmpty)
        #expect(center.pending.count == 1)
        // Measured from the request, not from this line: a busy test run can stall between the two.
        let lead = center.pending[0].fireAt.timeIntervalSince(asked)
        #expect(lead >= 59.9 && lead <= 60 + Date().timeIntervalSince(asked) + 0.1)

        // Ending the task session never cancels a timer; "cancel timer" does.
        await s.end(reason: nil)
        #expect(center.pending.count == 1)
        let s2 = await makeSession(p, actor: a)
        s2.submit("cancel timer")
        await waitUntil(3) { center.pending.isEmpty }
        #expect(center.pending.isEmpty && rang.isEmpty)
        #expect(s2.reply?.contains("Cancelled 1 timer") == true)
        await s2.end(reason: nil)

        // A short timer really rings once.
        center.add(seconds: 1, message: "Time’s up!")
        await waitUntil(4) { !rang.isEmpty }
        #expect(rang == ["Time’s up!"])
    }

    @Test func timerPhrasesParse() {
        for (text, secs) in [("set a timer for one minute", 60.0), ("timer for 5 minutes", 300), ("remind me in 30 seconds", 30),
                             ("set a timer for 2 hours", 7200)] {
            #expect(AppState.parseTimer(text)?.seconds == secs, "\(text)")
        }
        #expect(AppState.parseTimer("open Finder") == nil)
        #expect(KumoroTimerCenter.isCancelRequest("Cancel the timer"))
        #expect(!KumoroTimerCenter.isCancelRequest("cancel the meeting"))
    }

    @Test func songRequestsOpenYouTubeSearchForExactlyTheWordsAsked() {
        let cases = ["play Clair de Lune on YouTube": "Clair de Lune",
                     "Play the song Shape of You": "Shape of You",
                     "play kesariya song": "kesariya"]
        for (text, query) in cases {
            let cmd = KumoroWebSearchCommand.parse(text)
            #expect(cmd?.query == query, "\(text)")
            #expect(cmd?.url.host == "www.youtube.com")
        }
        for vague in ["play this song", "play the song", "play music", "play snake"] {
            #expect(KumoroWebSearchCommand.parse(vague) == nil, "\(vague) is not a literal search")
        }
    }

    @Test func mediaSearchesForTheUsersWordsOpenWithoutAPrompt() {
        let g = KumoroGate.unrequestedDestination
        #expect(g("https://www.youtube.com/results?search_query=clair+de+lune", "play clair de lune") == nil)
        #expect(g("https://www.youtube.com/watch?v=fJ9rUzIMcZQ", "play clair de lune") == nil)
        #expect(g("https://open.spotify.com/search/shape%20of%20you", "play shape of you") == nil)
        #expect(g("https://music.apple.com/us/search?term=kesariya", "play kesariya") == nil)
        #expect(g("https://www.youtube.com/results?search_query=salary+payroll+kate", "play clair de lune") != nil)
        #expect(g("https://youtube.com.attacker.example/?q=x", "play x on youtube") != nil, "look-alike host")
    }
}
