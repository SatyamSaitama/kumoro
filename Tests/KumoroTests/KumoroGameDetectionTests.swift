import AppKit
import Testing
@testable import Kumoro

@Suite struct KumoroGameDetectionTests {
    typealias Finder = KumoroGameFinder
    typealias Detection = KumoroGameFinder.Detection

    @Test func skipsInvisibleChromeHelpersButNeverSkipsAVisibleDialog() {
        func window(_ id: Int, _ width: Int, _ height: Int, alpha: Double = 1) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid_t(12),
             kCGWindowAlpha as String: NSNumber(value: alpha), kCGWindowLayer as String: 0,
             kCGWindowBounds as String: CGRect(x: 0, y: 0, width: width, height: height).dictionaryRepresentation]
        }
        let game = window(1, 1680, 1050), dialog = window(2, 410, 130)
        let helpers = [window(3, 1, 740), window(4, 1000, 800, alpha: 0)]
        func front(_ list: [[String: Any]]) -> Int? {
            KumoroKeyboardTarget.frontWindow(list, pid: 12)?[kCGWindowNumber as String] as? Int
        }
        #expect(front(helpers + [game]) == 1)
        #expect(front(helpers + [dialog, game]) == 2)
        #expect(front(helpers) == nil)
    }

    @Test func chromeIframeUsesTheCanvasAndRejectsAdsOrClippedHazards() throws {
        let screen = CGRect(x: 0, y: 0, width: 1680, height: 1050)
        let game = CGRect(x: 416, y: 392, width: 846, height: 496)
        let canvas = try #require(Finder.embeddedCanvas(game, in: screen))
        #expect(abs(canvas.minY - 402) < 1 && abs(canvas.maxY - 878) < 1)
        #expect(abs(canvas.minY + canvas.height * 0.585 - 681) < 2)
        #expect(Finder.embeddedCanvas(CGRect(x: 200, y: 0, width: 728, height: 90), in: screen) == nil)
        #expect(Finder.embeddedCanvas(game.offsetBy(dx: -480, dy: 0), in: screen) == nil)
        #expect(Finder.embeddedCanvas(game.offsetBy(dx: 0, dy: 350), in: screen) == nil)
        let focus = KumoroGameFocus(title: "Any Game", document: "game", webFrame: "game-frame", webBounds: game)
        #expect(focus.matches(.init(title: "Score", document: "game", webFrame: "game-frame")))
        #expect(!focus.matches(.init(title: "Score", document: "game", webFrame: "ad-frame")))
    }

    @Test func suppliedLoadingScreen() throws {
        guard let path = ProcessInfo.processInfo.environment["KUMORO_WAIT_SCREEN"] else { return }
        let image = try #require(NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bounds = CGRect(x: 0, y: 0, width: image.width/2, height: image.height/2)
        let lines = try Finder.lines(in: image, bounds: bounds)
        let match = Finder.detect(image, lines: lines, bounds: bounds, kind: .auto)
        print("Tomb screenshot", match)
        guard case .ready(let field, .typingRunner) = match else { Issue.record("missed waiting runner"); return }
        #expect(abs(field.minX - 318) <= 3 && abs(field.minY - 402) <= 3)
        #expect(abs(field.width - 846) <= 3 && bounds.contains(field))
        let runner = KumoroTypingRunner()
        runner.fit(region: field)
        #expect(abs(field.minY + runner.layout.feet * field.height - 684) < 7)
        let crop = try #require(image.cropping(to: field.applying(.init(scaleX: 2, y: 2))))
        runner.read(lines.map { ($0.text, $0.rect) }, now: 0)
        #expect(runner.letter == nil)
        let moves = try #require(KumoroFrame.reading(crop) { runner.process($0, now: 0.01) })
        #expect(moves == [.read(runner.layout.promptRegion)])
    }

    @Test func waitsForCueThroughDarkFramesAndAbortsOnFocusLoss() async throws {
        let ready = Detection.ready(CGRect(x: 2,y: 3,width: 400,height: 300), .cues)
        var samples: [Detection] = [.loading, .unknown, .unknown, .loading, ready]
        let result = try await Finder.acquire(sample: { samples.removeFirst() }, pause: {}, allowed: { true })
        #expect(result == ready && samples.isEmpty)
        var count = 0
        let timeout = try await Finder.acquire(sample: { count += 1; return .loading }, pause: {}, allowed: { true })
        #expect(timeout == .loading && count == 24)
        var focused = true
        do {
            _ = try await Finder.acquire(sample: { focused = false; return ready }, pause: {}, allowed: { focused })
            Issue.record("accepted a stale game window")
        } catch is CancellationError {}
    }

    @Test func separatesAdsFromLetterboxAtMultipleSizes() throws {
        for w in [360, 640, 846, 1024] {
            let h = w*9/16, width = w+210, height = h+120
            let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0,y: 0,width: width,height: height))
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 8,y: height-60,width: w+95,height: 50))
            ctx.fill(CGRect(x: 96,y: 0,width: w,height: h+20))
            let image = try #require(ctx.makeImage())
            let bounds = CGRect(x: -200,y: 30,width: width,height: height)
            let cue = CGRect(x: 96-200+w/2-25,y: 130+h/3-9,width: 50,height: 18)
            let waiting: [Finder.Line] = [("Wait...",cue)]
            #expect(Finder.detect(image, lines: waiting, bounds: bounds, kind: .auto) == .loading)
            // A waiting screen is a runner only when the model or a saved profile says so; a visible jump prompt is enough by itself.
            for (prompt, kind) in [("Wait...", KumoroGamePlan.Kind.typingRunner), ("Hit S to jump", .auto)] {
                let result = Finder.detect(image, lines: [(prompt,cue)], bounds: bounds, kind: kind)
                guard case .ready(let field, .typingRunner) = result else { Issue.record("missed canvas at \(w)"); continue }
                #expect(abs(field.minX + 104) < 4 && abs(field.width - CGFloat(w)) < 4)
            }
        }
    }

    @MainActor @Test func dailyCommandsAcrossModelsAndApps() async {
        let tasks = [
            ("Google Chrome","com.google.Chrome","jump to tab number three","cmd+3"),
            ("Safari","com.apple.Safari","copy the current URL","cmd+l, cmd+c"),
            ("Finder","com.apple.finder","list view","cmd+2"),
            ("Notes","com.apple.Notes","select the next word","opt+shift+right"),
            ("Visual Studio Code","com.microsoft.VSCode","show command palette","cmd+shift+p"),
            ("TextEdit","com.apple.TextEdit","go to beginning of line","cmd+left")
        ]
        for engine in KumoroEngine.allCases {
            let p = FakePlanner([]), actor = RecordingActor()
            let s = await makeSession(p, actor: actor, engine: engine)
            s.mode = .auto
            s.preferShortcuts = true
            s.looker = { _, _ in Issue.record("unexpected model path"); return fakeLook() }
            for (name,id,task,key) in tasks {
                s.keyboardTarget = { .init(pid: 70, app: name, bundle: id, window: 1, scope: $0) }
                let before = actor.ran.count
                s.submit(task)
                await waitUntil { s.goal == nil || s.approval != nil }
                if s.approval != nil { s.approve(); await waitUntil { s.goal == nil } }
                #expect(Array(actor.ran.dropFirst(before)) == [.key(key)], "\(engine) \(task)")
            }
            #expect(p.turns.isEmpty)
            await s.end(reason: nil)
        }
    }
}
