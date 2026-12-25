import Foundation
import Testing
@testable import Kumoro

@MainActor @Suite struct DelightTests {
    @Test func quietAtNight() {
        #expect(AppState.isQuietHour(22) && AppState.isQuietHour(23) && AppState.isQuietHour(0) && AppState.isQuietHour(6))
        #expect(!AppState.isQuietHour(7) && !AppState.isQuietHour(12) && !AppState.isQuietHour(21))
    }

    @Test func greetingByTimeOfDay() {
        #expect(AppState.dailyGreeting(hour: 9, name: "Sam Rivera") == "Morning, Sam.")
        #expect(AppState.dailyGreeting(hour: 14, name: "Sam") == "Afternoon, Sam.")
        #expect(AppState.dailyGreeting(hour: 19, name: "") == "Evening.")
        #expect(AppState.dailyGreeting(hour: 2, name: "Sam") == "Up late, Sam.")
    }


    @Test func eyesRestOnLowBattery() {
        #expect(AppState.eyesShouldRest(batteryPercent: 15, charging: false, lowPowerMode: false))
        #expect(!AppState.eyesShouldRest(batteryPercent: 15, charging: true, lowPowerMode: false))
        #expect(!AppState.eyesShouldRest(batteryPercent: 60, charging: false, lowPowerMode: false))
        #expect(!AppState.eyesShouldRest(batteryPercent: nil, charging: false, lowPowerMode: false))   // desktop Mac
        #expect(AppState.eyesShouldRest(batteryPercent: nil, charging: true, lowPowerMode: true))
    }

    @Test func speakingStartsAtTheFirstSentence() {
        let text = "Sure, the export button is in the File menu. Then pick PDF and save it where you like."
        let first = AppState.sentenceEnd(in: text, from: 0)
        #expect(first != nil)
        let spoken = String(Array(text)[0..<(first ?? 0)])
        #expect(spoken.hasSuffix(".") || spoken.hasSuffix(","))
        #expect(AppState.sentenceEnd(in: "Short.", from: 0) == nil)   // too little to start on
    }

    @Test func stopMeansStop() {
        for t in ["stop", "Stop!", "stop it", "please stop", "okay stop", "no, stop", "stop now", "hey kumoro, stop", "cancel", "that's enough", "never mind"] {
            #expect(AppState.isStopCommand(t), "\(t)")
        }
        for t in ["stop the music", "stop the timer", "stop meeting notes", "stopwatch", "don't stop me now", "cancel my 3pm meeting"] {
            #expect(!AppState.isStopCommand(t), "\(t)")
        }
    }
}
