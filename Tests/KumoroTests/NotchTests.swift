import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct NotchTests {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let notch = NotchGeometry(hasNotch: true, width: 185, height: 32)

    @Test func notchRectSitsTopCenter() {
        let r = NotchProximity.rect(screenFrame: screen, notch: notch)
        #expect(r.midX == screen.midX && r.maxY == screen.maxY && r.width == 185 && r.height == 32)
        let pill = NotchProximity.rect(screenFrame: screen, notch: NotchGeometry(hasNotch: false, width: 0, height: 24))
        #expect(pill.width == 150 && pill.height == 24)
    }

    @Test func nearMeansWithinFortyPoints() {
        let r = NotchProximity.rect(screenFrame: screen, notch: notch)
        #expect(NotchProximity.isNear(CGPoint(x: r.midX, y: r.midY), r))                 // on it
        #expect(NotchProximity.isNear(CGPoint(x: r.midX, y: r.minY - 39), r))            // just below
        #expect(!NotchProximity.isNear(CGPoint(x: r.midX, y: r.minY - 41), r))
        #expect(NotchProximity.isNear(CGPoint(x: r.maxX + 30, y: r.minY - 20), r))       // diagonal: 36 pt
        #expect(!NotchProximity.isNear(CGPoint(x: r.maxX + 35, y: r.minY - 30), r))      // diagonal: 46 pt
        #expect(NotchProximity.distance(CGPoint(x: r.minX - 3, y: r.midY), to: r) == 3)
    }

    @Test func dropPromptsFitWhatWasDropped() {
        #expect(AppState.dropPrompt(files: [URL(fileURLWithPath: "/a/report.pdf")], hasText: false) == "Summarize this PDF.")
        #expect(AppState.dropPrompt(files: [URL(fileURLWithPath: "/a/shot.PNG")], hasText: false) == "What's in this image?")
        #expect(AppState.dropPrompt(files: [URL(fileURLWithPath: "/a/notes.md")], hasText: false) == "Summarize this MD file.")
        #expect(AppState.dropPrompt(files: [URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")], hasText: false) == "What's in these 2 files?")
        #expect(AppState.dropPrompt(files: [], hasText: true) == "What do you make of this?")
        #expect(AppState.dropPrompt(files: [], hasText: false).isEmpty)
    }

    @Test func countdownFormat() {
        #expect(AppState.countdown(272) == "4:32")
        #expect(AppState.countdown(0.2) == "0:01")      // rounds up: never shows 0:00 before it rings
        #expect(AppState.countdown(3725) == "1:02:05")
        #expect(AppState.countdown(-5) == "0:00")
    }

}
