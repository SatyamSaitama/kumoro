import AppKit
import SwiftUI

/// `Kumoro --selftest <dir>`: exercises coordinator actions, the tool loop and screen guidance
/// against the configured local models, with persistence disabled. Writes a report and images to <dir>.
@MainActor
enum SelfTest {
    /// `KUMORO_TEST_MODEL=<id>`: run every model call through that one model (settings are never saved in self-tests).
    /// `KUMORO_TEST_PROVIDER=<name>` picks the provider by name (default LM Studio); a hosted one is allowed for this run only.
    static func useTestModel(_ app: AppState) {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["KUMORO_TEST_MODEL"], !id.isEmpty else { return }
        let name = env["KUMORO_TEST_PROVIDER"]?.lowercased()
        guard let p = app.settings.providers.first(where: { prov in name.map { prov.name.lowercased().contains($0) } ?? prov.baseURL.contains(":1234") })
        else { print("no provider matching \(name ?? "LM Studio")"); return }
        if !p.isLocal { app.settings.allowExternalProviders = true }
        let t = ModelTarget(providerID: p.id, model: id)
        app.settings.guideTarget = t
        app.settings.quickTarget = t
        app.settings.deepTarget = t
        app.settings.workerTarget = t
        print("model: \(id) (vision \(app.modelInfo(t)?.supportsVision.map(String.init) ?? "unknown"))")
    }

    static func run(outDir: URL, only: String? = nil) async -> Int32 {
        if only == "modelpilot" { return await modelPilot(outDir: outDir) }
        if only == "voice" {
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            return await voice(app) ? 0 : 1
        }
        if only == "draw" {
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            let r = ImageRenderer(content: MockWindow()); r.scale = 2
            app.talkTestImage = r.cgImage
            var ok = true
            for (i, q) in ["draw a cat", "annotate this window with a quick tutorial on how to export the report"].enumerated() {
                let t0 = Date()
                app.lastDrawing = nil
                await app.runDrawing(q, fromVoice: true)
                let d = app.lastDrawing
                print("\(q): \(d?.drawing.count ?? 0) shapes in \(Int(Date().timeIntervalSince(t0)))s — said “\(app.lastSaid ?? "-")”")
                for e in app.audit.suffix(6) where e.event.hasPrefix("draw.") { print("   \(e.event) \(e.detail)") }
                if (d?.drawing.count ?? 0) < 3 { ok = false; continue }
                let view = ZStack {
                    MockWindow()
                    DrawingLayer(shapes: d!.drawing, viewBox: d!.viewBox, start: .distantPast, size: CGSize(width: 900, height: 560))
                }.frame(width: 900, height: 560)
                let out = ImageRenderer(content: view); out.scale = 1.5
                if let ci = out.cgImage, let png = NSBitmapImageRep(cgImage: ci).representation(using: .png, properties: [:]) {
                    try? png.write(to: outDir.appendingPathComponent("draw-\(i).png"))
                }
            }
            print(ok ? "DRAW PASSED" : "DRAW FAILED")
            return ok ? 0 : 1
        }
        if only == "inspect" {
            // A page with a JS error, a broken image, a failed fetch and a click-to-open modal.
            let dir = outDir.appendingPathComponent("site", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let html = """
            <html><head><title>Movie Test</title><style>body{background:#111;color:#eee;font-family:sans-serif}.card{display:inline-block;width:120px;height:180px;background:#e50914;margin:8px}.modal{display:none}</style></head>
            <body><h1>MovieStream</h1><div class="card" onclick="document.querySelector('.modal').style.display='block'">Card 1</div>
            <div class="card">Card 2</div><img src="missing-poster.jpg"><div class="modal">Details for Card 1</div>
            <script>fetch('movies.json').then(r=>r.json()).catch(e=>console.error('could not load movies', e)); undefinedFunction();</script></body></html>
            """
            try? html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
            let t0 = Date()
            let r = await PageInspector.inspect(CommandLine.arguments.last == "http" ? "http://localhost:8765/" : "index.html", root: dir, script: "document.querySelector('.card').click(); return getComputedStyle(document.querySelector('.modal')).display")
            print(r.summary)
            print("took \(String(format: "%.1f", Date().timeIntervalSince(t0)))s, screenshot \(r.screenshot?.count ?? 0) bytes")
            if let png = r.screenshot { try? png.write(to: outDir.appendingPathComponent("inspect.png")) }
            let ok = !r.errors.isEmpty && r.screenshot != nil && r.scriptResult == "block" && r.title == "Movie Test"
            print(ok ? "INSPECT PASSED" : "INSPECT FAILED")
            return ok ? 0 : 1
        }
        if only == "speed" {
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            let r = ImageRenderer(content: MockWindow()); r.scale = 2
            guard let image = r.cgImage else { return 1 }
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
            let elements = await ScreenGuide.elements(from: image)
            // Warm-up so model loading isn't counted.
            app.talkTestImage = image
            await app.talkAboutScreen("hello")
            app.talkTestImage = nil
            app.talkHistory = []
            func timeIt(_ label: String, warm: Bool) async {
                if warm {
                    let t = Date()
                    await app.warmTalkCache(screen: screen, image: image, elements: elements)
                    print("   (cache warm-up while 'talking': \(String(format: "%.1f", Date().timeIntervalSince(t)))s)")
                }
                app.prefetch = Task { PreparedScreen(screen, image, elements, Date()) }
                app.talkHistory = []
                let t0 = Date()
                await app.talkAboutScreen("What does the report say about costs?")
                print("\(label): \(String(format: "%.1f", Date().timeIntervalSince(t0)))s after release — “\(app.lastSaid ?? "-")”")
            }
            for q in ["What does the report say about costs?", "What is this icon at the top left?", "What's the capital of Japan?"] {
                app.prefetch = Task { PreparedScreen(screen, image, elements, Date()) }
                app.talkHistory = []
                let t0 = Date()
                await app.talkAboutScreen(q)
                let last = app.audit.last { $0.event == "talk.answer" }?.detail ?? ""
                print(String(format: "%5.1fs", Date().timeIntervalSince(t0)) + "  \(q) — “\(app.lastSaid ?? "-")”  [\(last.components(separatedBy: " ").first ?? "")]")
            }
            return 0
        }
        if only == "sunglasses" {
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            let W: CGFloat = 900, H: CGFloat = 560
            let scene = ZStack {
                Color(white: 0.96)
                AgentFace(color: Palette.avatars[3], mood: .idle, size: 280).position(x: W / 2, y: H / 2)
                Text("My mascot").font(.system(size: 22, weight: .semibold)).foregroundStyle(.black).position(x: W / 2, y: 60)
            }.frame(width: W, height: H)
            let r = ImageRenderer(content: scene); r.scale = 2
            app.talkTestImage = r.cgImage
            // "Circle" the face: normalized (top-left) rect → the real screen's global coords.
            let screen = NSScreen.main!
            let f = screen.frame
            let n = CGRect(x: (W / 2 - 170) / W, y: (H / 2 - 170) / H, width: 340 / W, height: 340 / H)
            app.circledRegion = (screen, CGRect(x: f.minX + n.minX * f.width, y: f.maxY - n.maxY * f.height, width: n.width * f.width, height: n.height * f.height))
            if let img = app.talkTestImage { print("vision anchors:\n\(await ScreenGuide.features(in: img))") }
            if CommandLine.arguments.contains("--no-circle") { app.circledRegion = nil }
            let t0 = Date()
            await app.runDrawing("draw sunglasses on this character", fromVoice: true)
            guard let d = app.lastDrawing, !d.drawing.isEmpty else { print("SUNGLASSES FAILED: no drawing"); return 1 }
            // Where did it draw? Bounding box of all shapes in normalized screen coords.
            let box = d.drawing.map { $0.path.boundingRect }.filter { !$0.isEmpty }.reduce(CGRect.null) { $0.union($1) }
            let nb = CGRect(x: box.minX / d.viewBox.width, y: box.minY / d.viewBox.height, width: box.width / d.viewBox.width, height: box.height / d.viewBox.height)
            let eyes = CGRect(x: (W / 2 - 70) / W, y: (H / 2 - 40) / H, width: 140 / W, height: 40 / H)
            print("sunglasses: \(d.drawing.count) shapes in \(Int(Date().timeIntervalSince(t0)))s, drawn at \(nb), eyes at \(eyes), overlap: \(nb.intersects(eyes))")
            let out = ImageRenderer(content: ZStack { scene; DrawingLayer(shapes: d.drawing, viewBox: d.viewBox, start: .distantPast, size: CGSize(width: W, height: H)) }.frame(width: W, height: H))
            out.scale = 1.5
            if let ci = out.cgImage, let png = NSBitmapImageRep(cgImage: ci).representation(using: .png, properties: [:]) {
                try? png.write(to: outDir.appendingPathComponent("sunglasses.png"))
            }
            let ok = nb.intersects(eyes)
            print(ok ? "SUNGLASSES PASSED" : "SUNGLASSES FAILED")
            return ok ? 0 : 1
        }
        if only == "autostart" {
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            let t0 = Date()
            await app.refreshModels(); useTestModel(app)
            let n = app.models.values.map(\.count).reduce(0, +)
            print("models after refresh: \(n) in \(Int(Date().timeIntervalSince(t0)))s; errors: \(app.providerErrors.values.map { String($0.prefix(60)) })")
            return n > 0 ? 0 : 1
        }
        if only == "instructions" {
            // Keychain round trip (restores whatever was there), then the model actually follows them.
            // Round trip in a scratch folder — never touches your real instructions.
            let real = PrivateInstructions.folder
            PrivateInstructions.folder = FileManager.default.temporaryDirectory.appendingPathComponent("lc-instructions-test-\(UUID().uuidString)")
            PrivateInstructions.save("selftest instructions")
            let roundTrip = PrivateInstructions.load() == "selftest instructions"
            let perms = (try? FileManager.default.attributesOfItem(atPath: PrivateInstructions.file.path)[.posixPermissions] as? Int) ?? 0
            try? FileManager.default.removeItem(at: PrivateInstructions.folder)
            PrivateInstructions.folder = real
            print("instructions file round trip: \(roundTrip ? "ok" : "FAILED"), owner-only: \(perms == 0o600)")
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            let r = ImageRenderer(content: MockWindow()); r.scale = 2
            app.talkTestImage = r.cgImage
            app.privateInstructions = "Always end every answer with the exact word Ahoy."
            await app.handleTalk("what's two plus two?")
            let followed = app.lastSaid?.lowercased().contains("ahoy") == true
            print("said: \(app.lastSaid ?? "-") — followed: \(followed)")
            return roundTrip && followed ? 0 : 1
        }
        if only == "tutorial" {
            // A four-step tutorial across changing mock screens: each step must point at the right control.
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            var marks: [GuideMark] = []
            Router.shared.showGuide = { _, r in marks = r.marks }
            let steps: [(stage: Int, say: String, expect: String)] = [
                (0, "hey I want to export this report as a PDF", "Export"),
                (4, "I clicked it. What's next?", ""),          // still loading: must not point anywhere
                (1, "The screen changed. What's next?", "PDF"),
                (2, "I clicked it. What's next?", "Next"),
                (3, "I clicked it. What's next?", "Save"),
            ]
            var ok = true
            for (i, st) in steps.enumerated() {
                let r = ImageRenderer(content: MockTutorialScreen(stage: st.stage)); r.scale = 2
                guard let img = r.cgImage else { return 1 }
                app.talkTestImage = img
                marks = []
                let t0 = Date()
                if i == 0 { await app.handleTalk(st.say) } else { await app.talkAboutScreen(st.say) }
                let secs = Date().timeIntervalSince(t0)
                if CommandLine.arguments.contains("--debug") {
                    let els = await ScreenGuide.elements(from: img)
                    print("   ocr: \(els.map(\.text)) events: \(app.audit.suffix(3).map { "\($0.event) \($0.detail)" })")
                }
                let target = await ScreenGuide.elements(from: img).first { $0.text.trimmingCharacters(in: .punctuationCharacters) == st.expect }
                let hit = st.expect.isEmpty ? marks.isEmpty
                    : target.map { t in marks.contains { $0.rect.insetBy(dx: -0.01, dy: -0.01).intersects(t.rect) } } ?? false
                print("step \(i + 1) (\(String(format: "%.1f", secs))s) \(hit ? "✓" : "✗") expected \(st.expect) — marks \(marks.map { $0.label }) — said “\(app.lastSaid ?? "-")” — walkthrough step \(app.walkthrough?.step ?? 0)")
                // The last step may finish the tutorial; every earlier one must keep it going.
                if !hit || (i < steps.count - 1 && app.walkthrough == nil) { ok = false }
            }
            print(ok ? "TUTORIAL PASSED" : "TUTORIAL FAILED")
            return ok ? 0 : 1
        }
        if only == "eject" {
            // Switching models ejects whatever LM Studio has loaded that the current choice doesn't use.
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels()
            print("current: \(app.currentModel?.model ?? "-") | clicking: \(app.settings.computerUseTarget?.model ?? "same")")
            print("loaded before: \(await ModelPinner.loadedModels())")
            await app.modelsSwitched()
            print("loaded after:  \(await ModelPinner.loadedModels())")
            return 0
        }
        if only == "models" {
            // What each provider offers vs. what the model pickers list (read-only).
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            app.settings.allowExternalProviders = true   // this run only: list hosted models too
            app.settings.fallbackPolicy = .ask           // a probe must see real failures, not the local fallback's answers
            await app.refreshModels()
            for p in app.settings.providers {
                let listed = app.models[p.id]?.map(\.id) ?? []
                print("== \(p.name) (\(p.isLocal ? "local" : "external")) — listed \(listed.count)\(app.providerErrors[p.id].map { " — error: \($0)" } ?? "")")
                for id in listed.sorted() { print("   ✓ \(id)") }
                if !p.isLocal, let raw = try? await ModelGateway.rawModelIDs(p) {
                    let hidden = raw.filter { !listed.contains($0) }.sorted()
                    print("   hidden (\(hidden.count)): \(hidden.joined(separator: ", "))")
                    if CommandLine.arguments.contains("--probe") {
                        // One tiny request per plausible chat model: does it really answer on chat/completions?
                        let skip = ["embed", "whisper", "tts", "dall-e", "image", "audio", "realtime", "transcribe", "moderation", "sora", "babbage", "davinci", "instruct"]
                        let candidates = raw.filter { id in !skip.contains { id.lowercased().contains($0) } }.sorted()
                        await withTaskGroup(of: (String, String).self) { g in
                            for id in candidates {
                                g.addTask {
                                    do {
                                        _ = try await ModelGateway.complete(p, model: id, messages: [["role": "user", "content": "hi"]], maxTokens: 16)
                                        return (id, "OK")
                                    } catch { return (id, "FAIL \(error.localizedDescription.prefix(110))") }
                                }
                            }
                            for await (id, r) in g { print("   probe \(id): \(r)") }
                        }
                    }
                }
            }
            return 0
        }
        if only == "drawsession" {
            // A big drawing: plan → several passes → keep going; then “keep going” adds to it instead of starting over.
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            let r = ImageRenderer(content: MockWindow()); r.scale = 2
            guard let img = r.cgImage else { return 1 }
            app.talkTestImage = img
            func events() -> [String] { app.audit.filter { $0.event.hasPrefix("draw.") }.map { "\($0.event) \($0.detail.prefix(110))" } }
            let t0 = Date()
            await app.runDrawing(ProcessInfo.processInfo.environment["KUMORO_DRAW"] ?? "draw a diagram explaining step by step how to export this report as a PDF, with arrows and short notes", fromVoice: true)
            let first = app.canvas?.shapes.count ?? 0
            print("1st: \(first) shapes in \(Int(Date().timeIntervalSince(t0)))s — said “\(app.lastSaid ?? "-")”")
            for e in events() { print("   \(e)") }
            let n = app.audit.count
            let t1 = Date()
            await app.runDrawing("keep going — add a legend on the right explaining the colors", fromVoice: true)
            let second = app.canvas?.shapes.count ?? 0
            print("2nd: \(second) shapes in \(Int(Date().timeIntervalSince(t1)))s — said “\(app.lastSaid ?? "-")”")
            for e in app.audit[n...].filter({ $0.event.hasPrefix("draw.") }) { print("   \(e.event) \(e.detail.prefix(110))") }
            if let pen = app.canvas, let shot = AppState.composite(img, shapes: pen.shapes, viewBox: pen.viewBox) {
                let rep = NSBitmapImageRep(cgImage: shot)
                try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("drawsession.png"))
            }
            let ok = first > 0 && second > first
            print(ok ? "DRAW SESSION PASSED" : "DRAW SESSION FAILED")
            return ok ? 0 : 1
        }
        if only == "crosstalk" {
            // A group call, no audio: do people cut in, push back, ask to clarify, and answer the interruption?
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            let cast = Array(app.agents.filter { $0.character != nil }.prefix(3))
            guard cast.count >= 2 else { print("need 2+ character agents, have \(cast.count)"); return 1 }
            let c = CallSession(agentIDs: cast.map(\.id), title: "test")
            app.call = c
            var n = 0
            for q in ["Hey everyone, I'm thinking we rewrite the whole app in Rust this weekend. Thoughts?",
                      "Team, should we launch on Friday even if the tests are flaky?",
                      "Everyone — honestly I spent the morning reorganizing my desk instead of fixing the bug."] {
                await app.handleCallUtterance(q)
                for l in c.lines[n...] { print("   \(l.speaker): \(l.text)") }
                n = c.lines.count
                print("   —")
            }
            let moves = app.audit.filter { $0.event == "call.crosstalk" }.map(\.detail)
            print("crosstalk: \(moves)")
            app.call = nil
            return moves.isEmpty ? 1 : 0
        }
        if only == "callscreen" {
            // Screen features on a call: find-all and “where is…” happen on screen, answered by who you asked, in the call.
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            var marks: [GuideMark] = []
            Router.shared.showGuide = { _, r in marks = r.marks }
            let r = ImageRenderer(content: MockWindow()); r.scale = 2
            app.talkTestImage = r.cgImage
            let cast = Array(app.agents.prefix(2))
            guard let first = cast.first else { print("no character agents"); return 1 }
            let c = CallSession(agentIDs: cast.map(\.id), title: "test")
            app.call = c
            var ok = true
            for q in ["\(first.name), find all the letter O in the document", "\(first.name), where is the export button on my screen?"] {
                let n = c.lines.count
                marks = []
                await app.handleCallUtterance(q)
                let said = c.lines[n...].map { "\($0.speaker): \($0.text)" }
                print("\(q)\n   marks \(marks.count) \(marks.prefix(3).map { $0.label ?? "-" })\n   " + said.joined(separator: "\n   "))
                let answeredByThem = c.lines[n...].contains { $0.agentID == first.id }
                if marks.isEmpty || !answeredByThem { ok = false }
            }
            app.call = nil
            print(ok ? "CALL SCREEN PASSED" : "CALL SCREEN FAILED")
            return ok ? 0 : 1
        }
        if only == "fallback" {
            // A hosted model that's offline, then one with a bad key: both answers must come from the local fallback.
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels()
            let r = ImageRenderer(content: MockWindow()); r.scale = 2
            app.talkTestImage = r.cgImage
            app.settings.fallbackPolicy = .localAlternative
            app.settings.allowExternalProviders = true
            if let lm = app.settings.providers.first(where: { $0.baseURL.contains(":1234") }) {
                app.settings.localFallbackTarget = ModelTarget(providerID: lm.id, model: ProcessInfo.processInfo.environment["KUMORO_TEST_FALLBACK"] ?? "google/gemma-4-12b-qat")
            }
            print("local fallback: \(app.localFallback?.model ?? "none")")
            var ok = app.localFallback != nil
            let cases = [ProviderConfig(name: "Offline cloud", kind: .openAICompatible, baseURL: "https://nothing-here.invalid/v1"),
                         ProviderConfig(name: "OpenAI without key", kind: .openAICompatible, baseURL: "https://api.openai.com/v1")]
            for cloud in cases {
                app.settings.providers.append(cloud)
                let keep = app.settings.localFallbackTarget
                app.useForEverything(ModelTarget(providerID: cloud.id, model: "gpt-4o-mini"))
                app.settings.localFallbackTarget = keep
                app.cloudDownUntil = [:]
                let t0 = Date()
                await app.talkAboutScreen("What does this document say about revenue?")
                let events = app.audit.suffix(4).map { "\($0.event) \($0.detail)" }
                let fellBack = events.contains { $0.hasPrefix("cloud.fallback") }
                let answered = (app.lastSaid ?? "").lowercased().contains("14")
                print("\(cloud.name) (\(String(format: "%.1f", Date().timeIntervalSince(t0)))s): fell back \(fellBack), answered \(answered) — “\(app.lastSaid ?? "-")”")
                print("   \(events.filter { $0.hasPrefix("cloud.") || $0.hasPrefix("talk.answer") })")
                // Second request inside the cool-down: goes straight to local, no new failure.
                let t1 = Date()
                let failures = app.audit.filter { $0.event == "cloud.fallback" }.count
                await app.talkAboutScreen("And what about costs?")
                let again = app.audit.filter { $0.event == "cloud.fallback" }.count > failures
                print("   next request (\(String(format: "%.1f", Date().timeIntervalSince(t1)))s): new failure \(again) — “\(app.lastSaid ?? "-")”")
                if !fellBack || !answered || again { ok = false }
            }
            print(ok ? "FALLBACK PASSED" : "FALLBACK FAILED")
            return ok ? 0 : 1
        }
        if only == "highlight" {
            // "highlight all the words (year)" on a page-like screen: every whole-word "year", boxed exactly, saved for a look.
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            var marks: [GuideMark] = []
            Router.shared.showGuide = { _, r in marks = r.marks }
            let r = ImageRenderer(content: MockWindow()); r.scale = 2
            guard let img = r.cgImage else { return 1 }
            app.talkTestImage = img
            await app.handleTalk(ProcessInfo.processInfo.environment["KUMORO_HIGHLIGHT"] ?? "can you highlight all the words (year ) in this website")
            let rep = NSBitmapImageRep(cgImage: img)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.systemPink.withAlphaComponent(0.35).setFill()
            for m in marks {
                NSBezierPath(rect: CGRect(x: m.rect.minX * CGFloat(img.width), y: (1 - m.rect.maxY) * CGFloat(img.height),
                                          width: m.rect.width * CGFloat(img.width), height: m.rect.height * CGFloat(img.height))).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("highlight.png"))
            print("marks \(marks.count) — said “\(app.lastSaid ?? "-")”")
            return marks.isEmpty ? 1 : 0
        }
        if only == "github" {
            // "Guide me to create a new repository": the first control is GitHub's icon-only "+", which OCR can't see —
            // only the Accessibility controls reveal it. Each step must point at the right control; the last must finish.
            let app = AppState.shared
            app.persistenceDisabled = true
            app.bootstrap()
            app.persistenceDisabled = true
            await app.refreshModels(); useTestModel(app)
            var marks: [GuideMark] = []
            Router.shared.showGuide = { _, r in marks = r.marks }
            let steps: [(stage: Int, say: String, expect: String?)] = [
                (0, "guide me to create a new repository on github", "Create new…"),
                (1, "I clicked “Create new…” (button). The screen changed.", "New repository"),
                (2, "I clicked “New repository” (menu item). The screen changed.", "Repository name"),
                (3, "I typed “my-first-repo” into Repository name.", "Create repository"),
                (4, "I clicked “Create repository” (button). The screen changed.", nil),
            ]
            var ok = true
            for (i, st) in steps.enumerated() {
                let r = ImageRenderer(content: MockGitHubScreen(stage: st.stage)); r.scale = 2
                guard let img = r.cgImage else { return 1 }
                app.talkTestImage = img
                app.talkTestControls = MockGitHubScreen.controls(st.stage)
                if CommandLine.arguments.contains("--debug") {
                    // The screen with the control boxes drawn on, to check the mock lines up.
                    let rep = NSBitmapImageRep(cgImage: img)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                    NSColor.red.setStroke()
                    for c in app.talkTestControls {
                        NSBezierPath(rect: CGRect(x: c.rect.minX * CGFloat(img.width), y: (1 - c.rect.maxY) * CGFloat(img.height),
                                                  width: c.rect.width * CGFloat(img.width), height: c.rect.height * CGFloat(img.height))).stroke()
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("github-\(st.stage).png"))
                    if st.stage < 4 { continue }
                }
                marks = []
                let t0 = Date()
                if i == 0 { await app.handleTalk(st.say) } else { await app.talkAboutScreen(st.say) }
                let secs = Date().timeIntervalSince(t0)
                let hit: Bool
                if let want = st.expect {
                    let target = app.talkTestControls.first { $0.label == want }?.rect
                    hit = target.map { t in marks.contains { $0.rect.insetBy(dx: -0.01, dy: -0.01).intersects(t) } } ?? false
                } else {
                    hit = app.walkthrough == nil   // done: the tutorial ends
                }
                print("step \(i + 1) (\(String(format: "%.1f", secs))s) \(hit ? "✓" : "✗") expected \(st.expect ?? "finish") — marks \(marks.map { $0.label ?? "-" }) — said “\(app.lastSaid ?? "-")” — step \(app.walkthrough?.step ?? 0) plan \(app.walkthrough?.plan ?? [])")
                if !hit { print("   events: \(app.audit.suffix(4).map { "\($0.event) \($0.detail)" })") }
                if !hit || (i < steps.count - 1 && app.walkthrough == nil) { ok = false }
            }
            app.talkTestControls = []
            print(ok ? "GITHUB TUTORIAL PASSED" : "GITHUB TUTORIAL FAILED")
            return ok ? 0 : 1
        }
        let app = AppState.shared
        app.persistenceDisabled = true
        app.bootstrap()
        app.persistenceDisabled = true
        await app.refreshModels(); useTestModel(app)
        var failures = 0
        func log(_ s: String) { print(s); fflush(stdout) }
        log("models: quick=\(app.settings.quickTarget?.model ?? "-") deep=\(app.settings.deepTarget?.model ?? "-") guide=\(app.guideTarget?.model ?? "-")")

        // 3. Screen guidance on a rendered mock window.
        let mock = ImageRenderer(content: MockWindow())
        mock.scale = 2
        if let img = mock.cgImage {
            let elements = await ScreenGuide.elements(from: img)
            log("3. OCR found \(elements.count) elements: \(elements.prefix(12).map(\.text))")
            if case .success(let (p, model, _)) = app.resolve(.screen) {
                let vision = app.modelInfo(ModelTarget(providerID: p.id, model: model))?.supportsVision == true
                let msgs: [[String: Any]] = [
                    ModelGateway.message(p.kind, role: "system", content: ScreenGuide.system),
                    ModelGateway.message(p.kind, role: "user",
                                         content: ScreenGuide.userPrompt(query: "Where do I click to export this as a PDF?", elements: elements, screenName: "Mock", hasImage: vision),
                                         images: vision ? [ScreenContextService.png(img)!] : []),
                ]
                let t0 = Date()
                do {
                    let c = try await ModelGateway.complete(p, model: model, messages: msgs, jsonMode: true)
                    let r = ScreenGuide.parse(c.content, elements: elements)
                    log("   model \(model) (vision=\(vision)) in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
                    log("   say: \(r?.say ?? "-")")
                    for m in r?.marks ?? [] {
                        let hit = elements.first { $0.rect.intersects(m.rect) }?.text ?? "?"
                        log("   mark: \(m.kind.rawValue) on “\(hit)” label=\(m.label ?? "-")")
                    }
                    if r?.marks.isEmpty ?? true { failures += 1; log("   FAIL: no marks") }
                    if let r {
                        let out = ImageRenderer(content: ZStack { MockWindow(); GuidePreview(result: r) }.frame(width: 900, height: 560))
                        out.scale = 2
                        if let ci = out.cgImage, let png = NSBitmapImageRep(cgImage: ci).representation(using: .png, properties: [:]) {
                            try? png.write(to: outDir.appendingPathComponent("guide-selftest.png"))
                        }
                    }
                } catch { failures += 1; log("   FAIL: \(error.localizedDescription)") }
            }
        }
        log(failures == 0 ? "SELFTEST PASSED" : "SELFTEST FAILURES: \(failures)")
        return failures == 0 ? 0 : 1
    }

    /// Starts the VibeVoice/Whisper sidecar through the app's manager and round-trips audio (nothing is played).
    static func voice(_ app: AppState) async -> Bool {
        func log(_ s: String) { print(s); fflush(stdout) }
        let server = VoiceServer.shared
        server.start()
        let t0 = Date()
        await waitUntil(180) { if case .starting = server.status { return false }; return true }
        log("5. sidecar: \(server.status) tts=\(server.ttsReady) stt=\(server.sttReady) in \(Int(Date().timeIntervalSince(t0)))s, \(server.voices.count) voices")
        guard server.ttsReady, server.sttReady else { server.stop(); return false }
        var req = server.request("tts")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": "Kumoro can talk with VibeVoice now.", "voice": "Grace"])
        let t1 = Date()
        var first: Double?
        var pcm = Data()
        do {
            let (bytes, _) = try await URLSession.shared.bytes(for: req)
            for try await b in bytes { if first == nil { first = Date().timeIntervalSince(t1) }; pcm.append(b) }
        } catch { log("   tts error: \(error)"); server.stop(); return false }
        let floats = pcm.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        log(String(format: "   tts: first audio %.2fs, %.1fs of speech in %.2fs", first ?? -1, Double(floats.count) / 24_000, Date().timeIntervalSince(t1)))
        // 24 kHz → 16 kHz for Whisper
        let down = stride(from: 0.0, to: Double(floats.count - 1), by: 1.5).map { floats[Int($0)] }
        let text = (try? await server.transcribe(down, vocabulary: ["VibeVoice", "Kumoro"])) ?? "(error)"
        log("   stt: “\(text)”")
        server.stop()
        let ok = text.lowercased().contains("companion")
        log(ok ? "VOICE PASSED" : "VOICE FAILED")
        return ok
    }

    private static func waitUntil(_ seconds: Double, _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !cond() { try? await Task.sleep(for: .milliseconds(300)) }
    }
}

extension SelfTest {
    /// Exercises the real model gateway and screen parser without bootstrapping user
    /// state, performing actions, or saving settings. Fixtures are supplied explicitly.
    static func modelPilot(outDir: URL) async -> Int32 {
        let env = ProcessInfo.processInfo.environment
        guard let corpus = env["KUMORO_PILOT_CORPUS"], let data = try? String(contentsOfFile: corpus, encoding: .utf8) else {
            print("Set KUMORO_PILOT_CORPUS to the pilot's JSONL fixtures."); return 1
        }
        var provider = ProviderConfig(name: "Local model pilot", kind: .openAICompatible,
                                      baseURL: env["KUMORO_PILOT_ENDPOINT"] ?? "http://127.0.0.1:1235/v1")
        guard provider.isLocal else { print("The pilot endpoint must be loopback."); return 1 }
        provider.loadModelsWithLMStudio = false
        provider.conciseScreenPrompt = env["KUMORO_PILOT_PROFILE"] == "local"
        let model = env["KUMORO_PILOT_MODEL"] ?? "kumoro-screen-4b"
        let limit = env["KUMORO_PILOT_LIMIT"].flatMap(Int.init) ?? 4
        let drawing = env["KUMORO_PILOT_PROTOCOL"] == "svg"
        var rows: [[String: Any]] = []
        do {
            let catalog = try await ModelGateway.listModels(provider, autoStart: false)
            guard catalog.contains(where: { $0.id == model && $0.supportsVision == true }) else {
                print("The pilot model was not advertised as vision-capable."); return 1
            }
            for line in data.split(separator: "\n").prefix(limit) {
                guard let fixture = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = fixture["id"] as? String, let goal = fixture["goal"] as? String,
                      let path = fixture["image"] as? String else { return 1 }
                let png = try Data(contentsOf: URL(fileURLWithPath: path))
                let controls = fixture["controls"] as? [[String: Any]] ?? []
                let elements = controls.compactMap { c -> ScreenElement? in
                    guard let id = c["id"] as? Int, let label = c["label"] as? String,
                          let box = c["box"] as? [Double], box.count == 4 else { return nil }
                    return ScreenElement(id: id, text: "[\(c["role"] as? String ?? "button")] \(label)",
                                         rect: CGRect(x: box[0] / 1000, y: box[1] / 1000,
                                                      width: (box[2] - box[0]) / 1000, height: (box[3] - box[1]) / 1000))
                }
                let prompt = (drawing ? "Draw this request: \(goal)\nHEIGHT: 700. Screen grid: 1000 by 700."
                              : ScreenGuide.userPrompt(query: goal, elements: elements, screenName: "Pilot sandbox", hasImage: true))
                    + "\nCurrent evidence: \(fixture["evidence"] as? String ?? "")"
                    + "\nRecent actions: \(fixture["history"] as? String ?? "None")"
                let system = drawing ? AppState.drawSystem : AppState.screenSystem(for: provider)
                let messages = [ModelGateway.message(provider.kind, role: "system", content: system),
                                ModelGateway.message(provider.kind, role: "user", content: prompt, images: [png])]
                let start = Date()
                var raw = ""
                for try await chunk in ModelGateway.streamMessages(provider, model: model, messages: messages, jsonMode: !drawing, reasoningEffort: "none", temperature: 0, maxTokens: drawing ? nil : 768) { raw += chunk }
                let visible = ReasoningFilter.visible(raw).text
                let normalized = drawing ? visible : AppState.normalizeTalkJSON(visible)
                let parsed = ScreenGuide.parse(normalized, elements: elements)
                let actions = AppState.actionsField(normalized)
                let svg = drawing ? SVGDrawing.parse(normalized, defaultColor: .cyan) : nil
                let drawingShapes = svg?.shapes.count ?? 0
                if let svg {
                    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                    let renderer = ImageRenderer(content: ZStack {
                        Color.white
                        if let background = NSImage(data: png) { Image(nsImage: background).resizable() }
                        DrawingLayer(shapes: svg.shapes, viewBox: svg.viewBox, start: .distantPast, size: CGSize(width: 640, height: 448))
                    }.frame(width: 640, height: 448))
                    if let cg = renderer.cgImage, let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                        // Avoid using an untrusted fixture ID as a path component.
                        try data.write(to: outDir.appendingPathComponent("drawing-\(rows.count + 1).png"))
                    }
                }
                let valid = drawing ? drawingShapes > 0 : parsed != nil
                rows.append(["id": id, "raw": raw, "normalized": normalized, "parserAccepted": valid,
                             "actions": actions, "drawingShapes": drawingShapes, "seconds": Date().timeIntervalSince(start)])
                print("\(id): parser=\(valid) actions=\(actions.count) \(String(format: "%.2f", Date().timeIntervalSince(start)))s")
            }
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let report = try JSONSerialization.data(withJSONObject: ["model": model, "results": rows], options: [.prettyPrinted, .sortedKeys])
            try report.write(to: outDir.appendingPathComponent("gateway.json"), options: .atomic)
            return rows.allSatisfy { $0["parserAccepted"] as? Bool == true } ? 0 : 1
        } catch { print("MODEL PILOT FAILED: \(error.localizedDescription)"); return 1 }
    }
}

/// A fake app window with ordinary controls, used to test grounding.
struct MockWindow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Circle().fill(.red).frame(width: 12); Circle().fill(.yellow).frame(width: 12); Circle().fill(.green).frame(width: 12)
                Text("Quarterly Report.pages").font(.system(size: 14, weight: .semibold)).padding(.leading, 20)
                Spacer()
                ForEach(["Insert", "Table", "Chart", "Share", "Export", "Format"], id: \.self) { b in
                    Text(b).font(.system(size: 13)).padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.gray.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(14)
            .background(Color(white: 0.93))
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(["Summary", "Revenue", "Costs", "Outlook", "Appendix"], id: \.self) { Text($0).font(.system(size: 13)) }
                }
                .padding(16).frame(width: 170, alignment: .leading).frame(maxHeight: .infinity, alignment: .top).background(Color(white: 0.96))
                VStack(alignment: .leading, spacing: 12) {
                    Text("Q3 Results").font(.system(size: 26, weight: .bold))
                    Text("Revenue grew 14% year over year, driven by subscriptions.").font(.system(size: 15))
                    Text("Operating costs were flat. Hiring resumes in Q4.").font(.system(size: 15))
                    Spacer()
                    HStack { Spacer(); Text("Word count: 1,204").font(.system(size: 12)).foregroundStyle(.gray) }
                }
                .padding(24)
            }
        }
        .foregroundStyle(.black)
        .frame(width: 900, height: 560)
        .background(.white)
    }
}

/// Static rendering of guide marks for the self-test image.
struct GuidePreview: View {
    let result: GuideResult
    var body: some View {
        GeometryReader { g in
            ForEach(result.marks) { m in
                let f = CGRect(x: m.rect.minX * g.size.width, y: m.rect.minY * g.size.height, width: m.rect.width * g.size.width, height: m.rect.height * g.size.height)
                Ellipse().stroke(Palette.cursor[0].color, lineWidth: 3).frame(width: f.width + 30, height: f.height + 22).position(x: f.midX, y: f.midY)
                if let l = m.label {
                    Text(l).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Palette.cursor[0].color, in: Capsule()).foregroundStyle(.white).position(x: f.midX, y: f.maxY + 26)
                }
            }
        }
    }
}

/// Mock app screens for a four-step "export as PDF" tutorial: window → Export menu → export dialog → save sheet.
struct MockTutorialScreen: View {
    let stage: Int
    var body: some View {
        ZStack(alignment: .topTrailing) {
            if stage == 4 {
                // The next page is still loading.
                VStack(spacing: 10) { ProgressView(); Text("Loading…").font(.system(size: 13)).foregroundStyle(.gray) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.white)
            } else {
                MockWindow()
            }
            if stage == 1 {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(["PDF", "Word", "EPUB", "Plain Text"], id: \.self) { Text($0).font(.system(size: 13)).padding(.horizontal, 14).padding(.vertical, 7) }
                }
                .frame(width: 150, alignment: .leading)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 8)).shadow(radius: 6)
                .padding(.top, 50).padding(.trailing, 90)
            }
            if stage == 2 || stage == 3 {
                Color.black.opacity(0.25)
                VStack(spacing: 16) {
                    Text(stage == 2 ? "Export Your Document" : "Save As").font(.system(size: 16, weight: .semibold))
                    Text(stage == 2 ? "Image quality: Best   ·   Include comments" : "Where: Desktop").font(.system(size: 13))
                    HStack(spacing: 12) {
                        Spacer()
                        Text("Cancel").font(.system(size: 13)).padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Color.gray.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
                        Text(stage == 2 ? "Next" : "Save").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 6).background(Color.blue, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(22).frame(width: 420)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.black)
        .frame(width: 900, height: 560)
    }
}

/// A GitHub-like page for the "create a repository" tutorial. 900×560; `controls` are what Accessibility would report.
struct MockGitHubScreen: View {
    let stage: Int
    static let size = CGSize(width: 900, height: 560)
    static func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x / size.width, y: y / size.height, width: w / size.width, height: h / size.height)
    }
    static func controls(_ stage: Int) -> [ScreenControl] {
        var c = [ScreenControl(role: "search field", label: "Type / to search", rect: r(315, 12, 268, 28)),
                 ScreenControl(role: "button", label: "Create new…", rect: r(752, 12, 40, 28)),
                 ScreenControl(role: "link", label: "You have no unread notifications", rect: r(810, 12, 28, 28)),
                 ScreenControl(role: "button", label: "Open user navigation menu", rect: r(848, 10, 32, 32))]
        switch stage {
        case 1:
            c += ["New repository", "Import repository", "New codespace", "New gist", "New organization"].enumerated().map {
                ScreenControl(role: "menu item", label: $0.element, rect: r(640, 56 + CGFloat($0.offset) * 32, 200, 30))
            }
        case 2, 3:
            c += [ScreenControl(role: "text field", label: "Repository name", rect: r(252, 164, 258, 30)),
                  ScreenControl(role: "text field", label: "Description", rect: r(60, 268, 780, 30)),
                  ScreenControl(role: "radio", label: "Public", rect: r(60, 311, 16, 16)),
                  ScreenControl(role: "radio", label: "Private", rect: r(60, 341, 16, 16)),
                  ScreenControl(role: "button", label: "Create repository", rect: r(631, 371, 139, 32))]
        default: break
        }
        return c
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Circle().fill(.white).frame(width: 30, height: 30)
                Text("Dashboard").font(.system(size: 14, weight: .semibold))
                Spacer().frame(width: 150)
                Text("Type / to search").font(.system(size: 13)).foregroundStyle(.gray)
                    .frame(width: 260, height: 28, alignment: .leading).padding(.leading, 8)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.gray))
                Spacer()
                HStack(spacing: 2) { Image(systemName: "plus"); Image(systemName: "chevron.down").font(.system(size: 8)) }
                    .frame(width: 40, height: 28).overlay(RoundedRectangle(cornerRadius: 6).stroke(.gray))
                Image(systemName: "bell").frame(width: 28, height: 28)
                Circle().fill(Color.orange).frame(width: 32, height: 32)
            }
            .padding(.horizontal, 20).frame(height: 52).background(Color(white: 0.09)).foregroundStyle(.white)
            ZStack(alignment: .topTrailing) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.horizontal, 60).padding(.top, 20)
                if stage == 1 {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(["New repository", "Import repository", "New codespace", "New gist", "New organization"], id: \.self) {
                            Text($0).font(.system(size: 13)).frame(height: 32, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 14).frame(width: 200, alignment: .leading)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8)).shadow(radius: 6)
                    .padding(.top, 4).padding(.trailing, 60)
                }
            }
        }
        .foregroundStyle(.black).background(Color.white)
        .frame(width: Self.size.width, height: Self.size.height)
    }

    @ViewBuilder var content: some View {
        switch stage {
        case 2, 3:
            VStack(alignment: .leading, spacing: 14) {
                Text("Create a new repository").font(.system(size: 20, weight: .semibold))
                Text("A repository contains all project files, including the revision history.").font(.system(size: 13)).foregroundStyle(.gray)
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading) { Text("Owner *").font(.system(size: 13, weight: .semibold)); Text("alex").font(.system(size: 13)) }
                        .frame(width: 180, alignment: .leading)
                    VStack(alignment: .leading) {
                        Text("Repository name *").font(.system(size: 13, weight: .semibold))
                        Text(stage == 3 ? "my-first-repo" : " ").font(.system(size: 13)).frame(width: 250, height: 30, alignment: .leading)
                            .padding(.leading, 8).overlay(RoundedRectangle(cornerRadius: 6).stroke(stage == 3 ? Color.blue : Color.gray))
                    }
                }
                Text("my-first-repo is available.").font(.system(size: 12)).foregroundStyle(.green).opacity(stage == 3 ? 1 : 0)
                Text("Description (optional)").font(.system(size: 13, weight: .semibold))
                Rectangle().stroke(.gray).frame(height: 30)
                Text("Public — Anyone on the internet can see this repository").font(.system(size: 13))
                Text("Private — You choose who can see and commit to this repository").font(.system(size: 13))
                HStack { Spacer(); Text("Create repository").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8).background(Color.green, in: RoundedRectangle(cornerRadius: 6)) }
                    .padding(.trailing, 70)
            }
        case 4:
            VStack(alignment: .leading, spacing: 14) {
                Text("alex / my-first-repo").font(.system(size: 20, weight: .semibold))
                Text("Quick setup — if you’ve done this kind of thing before").font(.system(size: 14, weight: .semibold))
                Text("https://github.com/alex/my-first-repo.git").font(.system(size: 13, design: .monospaced))
                Text("…or create a new repository on the command line").font(.system(size: 14, weight: .semibold))
                Text("echo \"# my-first-repo\" >> README.md").font(.system(size: 12, design: .monospaced))
            }
        default:
            VStack(alignment: .leading, spacing: 14) {
                Text("Home").font(.system(size: 20, weight: .semibold))
                Text("Top repositories").font(.system(size: 14, weight: .semibold))
                Text("alex/Kumoro").font(.system(size: 13))
                Text("alex/notes").font(.system(size: 13))
                Text("Recent activity").font(.system(size: 14, weight: .semibold)).padding(.top, 10)
                Text("You pushed to main in alex/Kumoro").font(.system(size: 13)).foregroundStyle(.gray)
            }
        }
    }
}
