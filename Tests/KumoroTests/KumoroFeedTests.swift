import AppKit
import Testing
@testable import Kumoro

@Suite struct KumoroFeedTests {
    @Test func reuseRequiresFreshMatchingUninterruptedScope() {
        let f = KumoroFeedFrame(image: KumoroMemoryTests.frame(nil), at: 5, scope: .display(1), pid: 25, exclusions: [])
        #expect(f.usable(.display(1), pid: 25, exclusions: [], after: 4, now: 5.10))
        #expect(!f.usable(.display(1), pid: 25, exclusions: [], after: 5, now: 5.10))
        #expect(!f.usable(.display(1), pid: 25, exclusions: [], after: 4, now: 5.20))
        #expect(!f.usable(.display(2), pid: 25, exclusions: [], after: 4, now: 5.10))
        #expect(!f.usable(.display(1), pid: 26, exclusions: [], after: 4, now: 5.10))
        #expect(!f.usable(.display(1), pid: 25, exclusions: ["private"], after: 4, now: 5.10))
        #expect(!f.usable(.display(1), pid: 25, exclusions: [], after: 4, now: 4.95))
        let portrait = KumoroCapture.streamSize(width: 1080, height: 2160)
        #expect(portrait.0 == 960 && portrait.1 == 1920)
    }

    @Test func coherentMotionRequiresRepeatedEvidenceAndExpires() {
        func frame(_ shift: Int) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: 48*30)
            for y in 6..<18 {
                for x in 8..<20 { pixels[y*48+x+shift] = UInt8((x*137 + y*99 + x*y*17) % 240 + 15) }
            }
            return pixels
        }
        var motion = KumoroMotion()
        motion.observe(frame(0), frame(2), cols: 48, rows: 30, at: 0.04)
        #expect(motion.description(now: 0.05) == nil)
        motion.observe(frame(2), frame(4), cols: 48, rows: 30, at: 0.08)
        #expect(motion.description(now: 0.09)?.contains("right") == true)
        #expect(motion.description(now: 2.2) == nil)
        var still = KumoroMotion()
        for i in 0..<5 { still.observe(frame(0), frame(0), cols: 48, rows: 30, at: Double(i)/24) }
        #expect(still.description(now: 0.2) == nil)
    }

    private func panel(_ lit: Bool, badge: Bool = false) -> CGImage {
        let ctx = CGContext(data: nil, width: 480, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0,y: 0,width: 480,height: 300))
        ctx.setFillColor(gray: 0, alpha: 1)
        if lit { ctx.fill(CGRect(x: 200,y: 0,width: 280,height: 300)) }
        if badge { ctx.fill(CGRect(x: 50,y: 150,width: 40,height: 30)) }
        return ctx.makeImage()!
    }

    @Test func busyPanelCoalescesAndKeepsFlashAndFinalState() async {
        let m = KumoroMemory(ocr: { image in
            let pixels = KumoroMemory.luma(image, cols: 6, rows: 4)
            guard pixels.contains(where: { $0 < 150 }) else { return [] }
            return [KumoroText(text: image.width < 120 ? "badge" : "panel", rect: CGRect(x: 0.5, y: 0.4, width: 0.2, height: 0.2))]
        })
        for i in 0..<24 {
            await m.ingest(panel(!i.isMultiple(of: 2), badge: i == 7), at: Double(i)/24, app: "Fixture")
        }
        await m.settle()
        let events = await m.recent(now: 1.1, limit: 50)
        #expect(events.contains { $0.contains("app context: Fixture") && $0.contains("appeared “badge”") })
        #expect(events.contains { $0.contains("disappeared “badge”") })
        #expect(await m.framesSeen == 24)
        #expect(await m.keyframes.count < 15)
        #expect(await m.elements(at: 23.0/24)?.first?.text == "panel")
        #expect(await m.elements(at: 22.0/24) == nil)
    }

    @Test func staleStreamAndInFlightReadsCannotRestorePausedData() async {
        let memory = KumoroMemory { _ in
            try? await Task.sleep(for: .milliseconds(20))
            return [KumoroText(text: "old", rect: .zero)]
        }
        let old = await memory.epoch
        await memory.ingest(panel(false), at: 1, epoch: old)
        await memory.ingest(panel(true), at: 1.04, epoch: old)
        await memory.purge()
        await memory.ingest(panel(false), at: 1.08, epoch: old)
        await memory.settle()
        #expect(await memory.keyframes.isEmpty)
        #expect(await memory.lastFrameAt == nil)
        #expect(await memory.lastChangeAt == nil)
        #expect(await memory.elements(at: 1) == nil)
    }

    @MainActor @Test func jpegSkipsPngRoundTripWithoutChangingOldCallers() throws {
        let image = KumoroMemoryTests.frame(nil)
        let size = CGSize(width: 100, height: 60)
        let png = try #require(ScreenDriver.marked(image, elements: [], size: size))
        let jpeg = try #require(ScreenDriver.marked(image, elements: [], size: size, jpegQuality: 0.6))
        #expect(Array(png.prefix(4)) == [137,80,78,71])
        #expect(Array(jpeg.prefix(2)) == [255,216])
        #expect(NSBitmapImageRep(data: jpeg)?.pixelsWide == 100)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KUMORO_BENCHMARK"] == "1"))
    func measurePicturePreparation() throws {
        let image = KumoroMemoryTests.frame("Shared screen", size: CGSize(width: 1920, height: 1080))
        let size = CGSize(width: 1280, height: 720)
        let boxes = (0..<60).map { i in
            ScreenElement(id: i, text: "Button", rect: CGRect(x: Double(i%10)/10, y: Double(i/10)/6, width: 0.06, height: 0.04))
        }
        var samples = [[Double](), [Double]()]
        for i in 0..<10 {
            for path in [i%2, 1-i%2] {
                let start = ProcessInfo.processInfo.systemUptime
                let bytes = autoreleasepool { () -> Data? in
                    if path == 1 { return ScreenDriver.marked(image, elements: boxes, size: size, jpegQuality: 0.6) }
                    guard let png = ScreenDriver.marked(image, elements: boxes, size: size) else { return nil }
                    return NSBitmapImageRep(data: png)?.representation(using: .jpeg, properties: [.compressionFactor: 0.6])
                }
                if i > 0 { samples[path].append((ProcessInfo.processInfo.systemUptime - start) * 1000) }
                #expect(bytes?.isEmpty == false)
            }
        }
        print("Median picture preparation (ms), via PNG and direct JPEG", samples.map { $0.sorted()[4] })
    }
}

@Suite struct KumoroMenuTests {
    @Test func decodesMacMenuModifiersAndIgnoresArbitraryTitles() {
        #expect(KumoroMenu.chord("T",modifiers: 0) == "cmd+t")
        #expect(KumoroMenu.chord("G",modifiers: 3) == "cmd+opt+shift+g")
        #expect(KumoroMenu.chord("K",modifiers: 12) == "ctrl+k")
        #expect(KumoroMenu.chord("K",modifiers: 8) == nil)
        #expect(KumoroMenu.chord("q,cmd+x",modifiers: 0) == nil)
        var m = KumoroMenu()
        m.add(title: "Show Sidebar", character: "s", modifiers: 2, enabled: true)
        m.add(title: "Send", character: "d", modifiers: 1, enabled: true)
        m.add(title: "Secret document name", character: "n", modifiers: 0, enabled: true)
        m.add(title: "Zoom In", character: "=", modifiers: 0, enabled: false)
        #expect(m.bindings == ["show sidebar":"cmd+opt+s"])
        m.add(title: "Show Sidebar", character: "b", modifiers: 2, enabled: true)
        #expect(m.hint == nil)
        #expect(m.unavailable("show sidebar") && m.unavailable("zoom in"))
    }

    @MainActor @Test func disabledCommandNeverFallsBackToDefault() async {
        let p = FakePlanner([]), actor = RecordingActor()
        let s = await makeSession(p, actor: actor)
        s.preferShortcuts = true
        s.keyboardTarget = { .init(pid: 70, app: "Safari", bundle: "com.apple.Safari", window: 1, scope: $0) }
        s.menuReader = { _ in
            var menu = KumoroMenu()
            menu.add(title: "New Tab", character: "T", modifiers: 0, enabled: false)
            return menu
        }
        s.submit("open a new tab")
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty && p.turns.isEmpty)
        await s.end(reason: nil)
    }

    @MainActor @Test func plannerShortcutStaysWithOriginalWindow() async {
        let p = FakePlanner([#"{"steps":[{"op":"key","keys":"cmd+opt+t"}],"next":"done"}"#])
        let actor = RecordingActor()
        let s = await makeSession(p, actor: actor)
        s.preferShortcuts = true
        s.permission = .askEveryTime
        s.keyboardTarget = { .init(pid: 70, app: "Safari", bundle: "com.apple.Safari", window: 1, scope: $0) }
        s.menuReader = { _ in
            var menu = KumoroMenu()
            menu.add(title: "New Tab", character: "T", modifiers: 2, enabled: true)
            return menu
        }
        s.submit("Make room for another page in this browser")
        await waitUntil { s.approval != nil || s.goal == nil }
        #expect(p.turns.first?.notes.contains { $0.contains("new tab=cmd+opt+t") } == true)
        #expect(s.approval != nil)
        s.keyboardTarget = { .init(pid: 70, app: "Safari", bundle: "com.apple.Safari", window: 2, scope: $0) }
        s.approve()
        await waitUntil { s.goal == nil }
        #expect(actor.ran.isEmpty)
        s.permission = .pauseOnRisk
        await s.end(reason: nil)
    }

    @Test func speechVariantsAndEditingStayAppSpecific() {
        #expect(KumoroShortcuts.match("Hey Kumoro, jump to tab number three", app: "Safari", id: "com.apple.Safari") == "cmd+3")
        #expect(KumoroShortcuts.match("hit command plus shift plus t", app: "Safari", id: "com.apple.Safari") == "cmd+shift+t")
        #expect(KumoroShortcuts.match("select the next word", app: "Notes", id: "com.apple.Notes") == "opt+shift+right")
        #expect(KumoroShortcuts.match("select the next word", app: "Terminal", id: "com.apple.Terminal") == nil)
        #expect(KumoroShortcuts.display("cmd+l, cmd+c") == "⌘L then ⌘C")
    }

    @MainActor @Test func explainsWithoutActingAndUsesActiveAppShortcutThroughGate() async {
        let p = FakePlanner([]), actor = RecordingActor()
        let s = await makeSession(p, actor: actor)
        s.preferShortcuts = true
        s.keyboardTarget = { .init(pid: 70, app: "Safari", bundle: "com.apple.Safari", window: 1, scope: $0) }
        s.menuReader = { _ in
            var m = KumoroMenu()
            m.add(title: "New Tab", character: "T", modifiers: 2, enabled: true)
            return m
        }
        s.submit("What's the keyboard shortcut for a new tab?")
        await waitUntil { s.goal == nil }
        #expect(s.reply?.contains("⌘⌥T") == true)
        #expect(actor.ran.isEmpty && p.turns.isEmpty)
        s.permission = .askEveryTime
        s.submit("open a new tab")
        await waitUntil { s.approval != nil || s.goal == nil }
        #expect(s.approval?.step == .key("cmd+opt+t"))
        s.approve()
        await waitUntil { s.goal == nil }
        #expect(actor.ran == [.key("cmd+opt+t")] && p.turns.isEmpty)
        s.permission = .pauseOnRisk
        await s.end(reason: nil)
    }
}
