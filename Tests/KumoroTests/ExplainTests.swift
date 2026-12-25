import Foundation
import SwiftUI
import Testing
@testable import Kumoro

@MainActor @Suite struct ExplainTests {
    @Test func topicsToTeach() {
        #expect(AppState.explainTopic("Can you explain patient finder?") == "patient finder")
        #expect(AppState.explainTopic("explain how OAuth works") == "oauth")
        #expect(AppState.explainTopic("teach me recursion") == "recursion")
        // Recognizer punctuation and "to me" don't change the topic.
        #expect(AppState.explainTopic("Explain, OAuth to me.") == "oauth")
        #expect(AppState.explainTopic("Hey Kumoro, explain DNS for me") == "dns")
        #expect(AppState.explainTopic("Okay, explain how a transformer works.") == "a transformer")
        #expect(AppState.explainTopic("how does DNS work") == "dns")
        #expect(AppState.explainTopic("walk me through the TCP handshake") == "the tcp handshake")
    }

    @Test func notAboutTheScreenOrATask() {
        #expect(AppState.explainTopic("explain this error") == nil)
        #expect(AppState.explainTopic("explain this") == nil)
        #expect(AppState.explainTopic("how does this work") == nil)
        #expect(AppState.explainTopic("explain what's on my screen") == nil)
        #expect(AppState.explainTopic("how do I export a PDF") == nil)
        #expect(AppState.explainTopic("open safari") == nil)
    }

    @Test func boardOfferAnswers() {
        #expect(AppState.boardAnswer("yes", board: "Excalidraw") == true)
        #expect(AppState.boardAnswer("sure, go ahead", board: "Excalidraw") == true)
        #expect(AppState.boardAnswer("use excalidraw", board: "Excalidraw") == true)
        #expect(AppState.boardAnswer("no", board: "Excalidraw") == false)
        #expect(AppState.boardAnswer("on your own board", board: "Excalidraw") == false)
        #expect(AppState.boardAnswer("what time is it", board: "Excalidraw") == nil)
    }

    @Test func findsWhiteboards() {
        #expect(ExternalBoard.match(app: "Google Chrome", url: "https://excalidraw.com/#room=1", title: nil)?.kind == .excalidraw)
        #expect(ExternalBoard.match(app: "Freeform", url: nil, title: nil)?.name == "Freeform")
        #expect(ExternalBoard.match(app: "Safari", url: "https://www.tldraw.com/r/abc", title: nil)?.kind == .image)
        #expect(ExternalBoard.match(app: "Safari", url: "https://news.ycombinator.com", title: "Hacker News") == nil)
    }

    @Test func excalidrawClipboardIsValid() throws {
        var line = Path()
        line.move(to: CGPoint(x: 10, y: 10)); line.addQuadCurve(to: CGPoint(x: 100, y: 10), control: CGPoint(x: 55, y: 60))
        let shapes = [DrawShape(path: line, stroke: .red, width: 4, fill: nil),
                      DrawShape(path: Path(), stroke: nil, width: 0, fill: .blue, text: "Step 1", textPoint: CGPoint(x: 50, y: 80), fontSize: 30)]
        let json = AppState.excalidrawClipboard(shapes, group: "g1")
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(obj["type"] as? String == "excalidraw/clipboard")
        let els = try #require(obj["elements"] as? [[String: Any]])
        #expect(els.count == 2)
        #expect(els[0]["type"] as? String == "line" && (els[0]["points"] as? [[Double]])?.count ?? 0 > 5)   // the curve was sampled
        #expect(els[1]["type"] as? String == "text" && els[1]["text"] as? String == "Step 1")
        #expect(els.allSatisfy { ($0["groupIds"] as? [String]) == ["g1"] })
    }

    @Test func tutorialsAndExplanationsDontOverlap() {
        // Learn to do it by clicking = tutorial, never a whiteboard lesson.
        for t in ["how do I export a PDF", "teach me how to remove the background in Photoshop", "walk me through exporting a PDF",
                  "walk me through how to set up a repo", "walk me through creating a repository on GitHub", "show me how to crop",
                  "guide me through this", "I want to learn how to use Figma", "tutorial for Excel pivot tables", "teach me to use Sheets in Google Sheets"] {
            #expect(AppState.explainTopic(t) == nil, "\(t) is not an explanation")
            #expect(AppState.isWalkthroughRequest(t), "\(t) is a tutorial")
        }
        // Understanding a topic = explanation, never a click-through.
        for t in ["teach me recursion", "explain how OAuth works", "how does DNS work", "walk me through the TCP handshake",
                  "explain step by step how DNS works", "walk me through how OAuth works", "explain how to export a PDF"] {
            #expect(AppState.explainTopic(t) != nil, "\(t) is an explanation")
            #expect(!AppState.isWalkthroughRequest(t), "\(t) is not a tutorial")
        }
    }

    @Test func recordersDontTakeTheMicFromTheWakeWord() {
        #expect(AudioDevices.isRecorder("OBS Studio"))
        #expect(AudioDevices.isRecorder("QuickTime Player"))
        #expect(AudioDevices.isRecorder("ffmpeg"))
        #expect(!AudioDevices.isRecorder("Microsoft Teams"))
        #expect(!AudioDevices.isRecorder("zoom.us"))
        #expect(!AudioDevices.isRecorder(nil))
    }

    @Test func leadInWordsDontHideACommand() {
        #expect(AppState.droppingFillers("actually, undo that") == "undo that")
        #expect(AppState.droppingFillers("okay so brief me") == "brief me")
        #expect(AppState.droppingFillers("hmm, wait, take that back") == "take that back")
        #expect(AppState.droppingFillers("undo that") == "undo that")
        #expect(AppState.droppingFillers("sofa colors") == "sofa colors")
    }

    @Test func callingItsNameGetsAGreetingThatVaries() {
        #expect(AppState.wakeGreeting(count: 0) == "Hi there. How can I help?")
        #expect(AppState.wakeGreeting(count: 1) != AppState.wakeGreeting(count: 0))
        #expect(AppState.wakeGreeting(count: 4) == AppState.wakeGreeting(count: 0))
    }

    @Test func playlistRequestsNameThePlaylist() {
        #expect(SystemControls.playlistName(in: "my kumoro demo playlist") == "kumoro demo")
        #expect(SystemControls.playlistName(in: "the playlist called road trip") == "road trip")
        #expect(SystemControls.playlistName(in: "clair de lune") == nil)
    }

    @Test func misheardPlaylistNamesStillMatch() {
        let lists = ["Library", "Kumoro Demo", "Road Trip", "Purchased"]
        #expect(SystemControls.bestPlaylist("kumoro demon", in: lists) == "Kumoro Demo")
        #expect(SystemControls.bestPlaylist("kumoro demo", in: lists) == "Kumoro Demo")
        #expect(SystemControls.bestPlaylist("road trips", in: lists) == "Road Trip")
        #expect(SystemControls.bestPlaylist("workout", in: lists) == nil)
    }
}

@MainActor @Suite struct QuickExplainTests {
    @Test func confusionIsRecognized() {
        for t in ["I don't understand this", "i dont understand", "Hey Kumoro, I don't get it", "wait, I'm lost", "what does this mean?",
                  "I'm confused", "what is he talking about", "help me understand this", "this makes no sense", "samajh nahi aaya",
                  "I didn't understand that part", "Hey, I did not understand", "I can't understand this", "I'm not following"] {
            #expect(AppState.isConfused(t), "\(t)")
        }
        for t in ["open youtube", "what time is it", "explain recursion", "pause the video", "draw a cat", "how do I export a PDF"] {
            #expect(!AppState.isConfused(t), "\(t)")
        }
    }

    @Test func aboutThisOnlyMeansTheScreen() {
        for t in ["what is this", "What's that?", "explain this", "how did he get this", "why is this negative", "ok what is this symbol"] {
            #expect(AppState.asksAboutThis(t), "\(t)")
        }
        for t in ["what is the time", "explain recursion", "what's the weather", "this is great"] {
            #expect(!AppState.asksAboutThis(t), "\(t)")
        }
    }

    @Test func detailAndAnswers() {
        #expect(AppState.wantsDetail("explain this in detail"))
        #expect(AppState.wantsDetail("I still don't get it"))
        #expect(AppState.wantsDetail("break it down step by step"))
        #expect(!AppState.wantsDetail("what is this"))
        #expect(AppState.deeperAnswer("yes") == true)
        #expect(AppState.deeperAnswer("yeah, draw it") == true)
        #expect(AppState.deeperAnswer("I still don't understand") == true)
        #expect(AppState.deeperAnswer("got it, thanks") == false)
        #expect(AppState.deeperAnswer("no") == false)
        #expect(AppState.deeperAnswer("makes sense") == false)
        #expect(AppState.deeperAnswer("open safari") == nil)
    }

    @Test func confusionNamingItsOwnTopic() {
        #expect(AppState.confusionTopic("I don't understand recursion") == "recursion")
        #expect(AppState.confusionTopic("I don't get how photosynthesis works") == "photosynthesis works")
        #expect(AppState.confusionTopic("I don't understand this") == nil)
        #expect(AppState.confusionTopic("I don't understand what he said") == nil)
        #expect(AppState.confusionTopic("I'm lost") == nil)
    }

    @Test func learningContent() {
        #expect(AppState.isLearningContent(app: "Google Chrome", url: "https://www.youtube.com/watch?v=abc", window: ""))
        #expect(AppState.isLearningContent(app: "Safari", url: "https://www.khanacademy.org/math/geometry", window: ""))
        #expect(AppState.isLearningContent(app: "Preview", url: nil, window: "chapter3.pdf"))
        #expect(AppState.isLearningContent(app: "Google Chrome", url: "https://example.com/notes/lecture.pdf", window: ""))
        #expect(!AppState.isLearningContent(app: "Google Chrome", url: "https://github.com/me/repo", window: "repo"))
        #expect(!AppState.isLearningContent(app: "Xcode", url: nil, window: "AppState.swift"))
        #expect(AppState.isCodingApp("Xcode") && !AppState.isCodingApp("Google Chrome"))
    }

    @Test func routesFromWhereYouAre() {
        let yt = "https://www.youtube.com/watch?v=abc"
        #expect(AppState.quickExplainRoute("I don't understand this", app: "Google Chrome", url: yt, window: "", pointed: false) == .quick(deep: false))
        #expect(AppState.quickExplainRoute("what is this", app: "Google Chrome", url: yt, window: "", pointed: false) == .quick(deep: false))
        #expect(AppState.quickExplainRoute("explain this in detail", app: "Google Chrome", url: yt, window: "", pointed: false) == .quick(deep: true))
        // Off learning content, "what is this" is the screen assistant's, as before.
        #expect(AppState.quickExplainRoute("what is this", app: "Google Chrome", url: "https://github.com", window: "", pointed: false) == nil)
        // In code, confusion is usually an error to fix.
        #expect(AppState.quickExplainRoute("I don't understand this", app: "Xcode", url: nil, window: "", pointed: false) == nil)
        #expect(AppState.quickExplainRoute("I don't understand recursion", app: "Safari", url: "https://google.com", window: "", pointed: false) == .lesson(topic: "recursion"))
        #expect(AppState.quickExplainRoute("explain photosynthesis in detail", app: "Google Chrome", url: yt, window: "", pointed: false) == nil)
        #expect(AppState.quickExplainRoute("step by step show me how to save this", app: "Google Chrome", url: yt, window: "", pointed: false) == nil)
    }

    @Test func picksTheWindowUnderThePointer() {
        let lines = "0,33,1512,982\thttps://www.youtube.com/results?search_query=x\tsearch - YouTube\n"
            + "0,-1080,1920,0\thttps://www.youtube.com/watch?v=abc\tChi Square Test - YouTube\n"
        #expect(AppState.pickTab(lines, pointer: CGPoint(x: 900, y: -400))?.url == "https://www.youtube.com/watch?v=abc")
        #expect(AppState.pickTab(lines, pointer: CGPoint(x: 900, y: -400))?.frame == CGRect(x: 0, y: -1080, width: 1920, height: 1080))
        #expect(AppState.pickTab(lines, pointer: CGPoint(x: 900, y: 400))?.title == "search - YouTube")
        #expect(AppState.pickTab(lines, pointer: CGPoint(x: 5000, y: 5000))?.title == "search - YouTube")   // none under it: the front one
        #expect(AppState.pickTab("", pointer: .zero) == nil)
    }

    @Test func speaksSentenceBySentence() {
        #expect(AppState.sayProgress("SAY: This is the hypot")! == ("This is the hypot", false))
        #expect(AppState.sayProgress("SAY: Done here.\nTOPIC: x")! == ("Done here.", true))
        #expect(AppState.sayProgress("TOPIC: x") == nil)
        let s = "This longest side is the hypotenuse. It's 6.3 units long. And"
        #expect(String(s.prefix(AppState.lastSentenceEnd(s))) == "This longest side is the hypotenuse. It's 6.3 units long. ")
        #expect(AppState.lastSentenceEnd("No sentence ends yet, 6.3 is a number") == 0)
    }

    @Test func cleansTabTitles() {
        #expect(AppState.cleanTitle("(91) Pythagorean Theorem - YouTube") == "Pythagorean Theorem")
        #expect(AppState.cleanTitle("Chi Square Test - YouTube") == "Chi Square Test")
        #expect(AppState.cleanTitle("Recursion – Khan Academy") == "Recursion")
        #expect(AppState.cleanTitle("Lecture 3.pdf") == "Lecture 3.pdf")
    }

    @Test func helpers() {
        #expect(AppState.clock(222) == "3:42")
        #expect(AppState.clock(3725) == "1:02:05")
        #expect(AppState.isYouTube("https://youtu.be/xyz") && !AppState.isYouTube("https://vimeo.com/1"))
    }

    @Test func movingPictureIsDetected() throws {
        func image(_ gray: CGFloat) -> CGImage {
            let ctx = CGContext(data: nil, width: 128, height: 72, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.setFillColor(gray: 0.2, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 72))
            ctx.setFillColor(gray: gray, alpha: 1); ctx.fill(CGRect(x: 20, y: 10, width: 60, height: 40))   // the "video"
            return ctx.makeImage()!
        }
        #expect(!AppState.framesDiffer(image(0.5), image(0.5)))
        #expect(AppState.framesDiffer(image(0.5), image(0.8)))
        // A lecture: a black board where only one thin new stroke appears.
        func board(stroke: Bool) -> CGImage {
            let ctx = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
            if stroke { ctx.setStrokeColor(gray: 1, alpha: 1); ctx.setLineWidth(6); ctx.stroke(CGRect(x: 600, y: 400, width: 160, height: 90)) }
            return ctx.makeImage()!
        }
        #expect(AppState.framesDiffer(board(stroke: false), board(stroke: true)))
        #expect(!AppState.framesDiffer(board(stroke: false), board(stroke: false)))
    }

    /// Tutorials and named topics never become a quick explain of the screen.
    @Test func doesntStealOtherFeatures() {
        for t in RoutingCorpusTests.tutorials where AppState.isConfused(t) || AppState.asksAboutThis(t) {
            Issue.record("tutorial taken as a quick explain: \(t)")
        }
        for t in RoutingCorpusTests.explanations where AppState.isConfused(t) || AppState.asksAboutThis(t) {
            Issue.record("named topic taken as a quick explain: \(t)")
        }
    }
}
