import Testing
@testable import Kumoro

@Suite struct WakeFuzzyTests {
    let phrase = "hey clicky"

    @Test func hearsMangledNames() {
        #expect(WakeWordListener.command(after: phrase, in: "Hey Clicky, what time is it") == "what time is it")
        #expect(WakeWordListener.command(after: phrase, in: "hey quickie what time is it") == "what time is it")
        #expect(WakeWordListener.command(after: phrase, in: "Hey click e turn the volume down") == "turn the volume down")
        #expect(WakeWordListener.command(after: phrase, in: "hey Clique open safari") == "open safari")
        #expect(WakeWordListener.command(after: phrase, in: "okay clicky") == "")
        #expect(WakeWordListener.command(after: "hey kumoro", in: "hey kumoros pause") == "pause")
    }

    @Test func hearsKumoroMisheard() {
        for heard in ["Kumora", "komoro", "kumaro"] {
            #expect(WakeWordListener.command(after: "hey kumoro", in: "hey \(heard) open safari") == "open safari", "\(heard)")
        }
        #expect(WakeWordListener.command(after: "hey kumoro", in: "the kimonos are open") == nil)
    }

    @Test func ignoresOrdinarySpeech() {
        #expect(WakeWordListener.command(after: phrase, in: "I was clicking on the button") == nil)
        #expect(WakeWordListener.command(after: phrase, in: "hey can you pass the salt") == nil)
        #expect(WakeWordListener.command(after: phrase, in: "the quick brown fox") == nil)
        #expect(WakeWordListener.command(after: phrase, in: "hey Chris how are you") == nil)
    }
}
