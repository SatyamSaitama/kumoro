import Foundation
import Testing
@testable import Kumoro

extension KumoroSessionTests {
    @MainActor @Test func everyEngineUsesTheSameDrawingLessonAndActionRoutes() async {
        let svg = #"<svg viewBox="0 0 1000 700"><circle cx="100" cy="100" r="55"/></svg>"#
        for engine in KumoroEngine.allCases {
            let fake = FakePlanner(["SAY: A circle.\n" + svg, #"{"output":"lesson"}"#, "STEP: A circle is round.\n" + svg,
                                    #"{"next":"done","reply":"Ready"}"#])
            let actor = RecordingActor()
            let s = await makeSession(fake, actor: actor, engine: engine)
            var roles: [KumoroPlannerRole] = []
            s.makePlanner = { role in roles.append(role); return fake }
            fake.acceptsPictures = engine != .apple && engine != .local
            s.sendPictures = !fake.acceptsPictures
            var pictureRequests: [Bool] = []
            s.looker = { _, pictures in
                pictureRequests.append(pictures)
                var look = fakeLook()
                look.jpeg = Data([1])
                return look
            }
            s.mode = .draw
            s.submit("Draw a circle")
            await waitUntil { s.goal == nil }
            #expect(!s.ink.sketch.isEmpty)
            s.mode = .teach
            s.submit("Explain how circles work")
            await waitUntil { s.goal == nil }
            #expect(s.ink.paper != nil && !s.ink.sketch.isEmpty)
            s.mode = .act
            s.submit("What is on the screen?")
            await waitUntil { s.goal == nil }
            #expect(roles == [.drawing, .control, .lesson])
            #expect(fake.turns.count == 4 && s.callsThisSession == 4)
            #expect(fake.turns.allSatisfy { $0.picture == nil } && !pictureRequests.contains(true))
            #expect(fake.turns.first?.rawPrompt?.contains("Request: Draw a circle") == true)
            #expect(fake.turns.dropFirst(2).first?.rawPrompt?.contains("whiteboard lesson") == true)
            #expect(fake.turns.last?.rawPrompt == nil && actor.ran.isEmpty)
            await s.end(reason: nil)
        }
    }

    @MainActor @Test func incompleteDrawingDoesNotClaimSuccess() async {
        let fake = FakePlanner(["SAY: Ready.\n<svg>"])
        let s = await makeSession(fake, actor: RecordingActor(), engine: .codex)
        s.makePlanner = { _ in fake }
        s.mode = .draw
        s.submit("Draw a circle")
        await waitUntil { s.goal == nil }
        #expect(s.lastError?.contains("complete drawing") == true)
        await s.end(reason: nil)
    }
}

@Suite struct KumoroProviderTests {
    @MainActor @Test func rolesKeepTheSelectedAdapterAndUseTheSamePrompt() throws {
        let local = KumoroLocalModel(id: "fixture", baseURL: "http://127.0.0.1", server: "Test", vision: false)
        let sessions = KumoroEngine.allCases.map { KumoroSession(engine: $0, localModel: local) }
        for s in sessions {
            for role in [KumoroPlannerRole.control, .lesson, .drawing] {
                let planner = s.buildPlanner(role)
                switch s.engine {
                case .claude:
                    let claude = try #require(planner as? ClaudeHeadlessPlanner)
                    let expected = role != .control && s.speed == .fastest ? KumoroSpeed.standard.modelAlias : s.speed.modelAlias
                    #expect(claude.model == expected && claude.system == role.instructions)
                case .codex: #expect(planner is CodexHeadlessPlanner)
                case .api: #expect((planner as? KumoroAPIPlanner)?.system == role.instructions)
                case .local:
                    let local = try #require(planner as? OpenAICompatiblePlanner)
                    #expect(local.system == role.instructions && !local.acceptsPictures)
                case .apple:
                    #expect((planner != nil) == (KumoroAppleModel.problem == nil))
                    #expect(planner?.acceptsPictures != true)
                }
            }
        }
        // Fastest is Haiku for computer use; its drawings fall apart, so drawing and lessons step up to Sonnet.
        let fast = KumoroSession(engine: .claude)
        let previous = fast.speed
        fast.speed = .fastest
        #expect((fast.buildPlanner(.drawing) as? ClaudeHeadlessPlanner)?.model == "sonnet")
        #expect((fast.buildPlanner(.lesson) as? ClaudeHeadlessPlanner)?.model == "sonnet")
        #expect((fast.buildPlanner(.control) as? ClaudeHeadlessPlanner)?.model == "haiku")
        #expect(KumoroPlannerRole.lesson.instructions.contains(KumoroArtist.system))
        fast.speed = previous
        var turn = KumoroPlannerTests.turn("Explain orbits")
        turn.rawPrompt = KumoroArtist.lessonPrompt(goal: turn.goal, board: false)
        #expect(KumoroPrompt.text(turn) == turn.rawPrompt)
    }

    /// A fixed synthetic lesson only. No screenshots, user files, actions or microphone.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KUMORO_LESSON_LIVE"] == "1"))
    func sharedLesson_live() async throws {
        for engine in [KumoroEngine.codex, .claude] {
            let s = KumoroSession(engine: engine)
            let planner = try #require(s.buildPlanner(.lesson))
            defer { planner.cancel() }
            var turn = KumoroPlannerTests.turn("Explain a triangle using three very short steps, each with a simple line and one label.")
            turn.rawPrompt = KumoroArtist.lessonPrompt(goal: turn.goal, board: false)
            let start = Date()
            await planner.begin(goal: turn.goal)
            let raw = try await planner.next(turn) { _ in }
            let steps = KumoroArtist.lessonSteps(in: raw)
            print("Lesson fixture \(engine.rawValue) \(planner.resolvedModel ?? "default") \(steps.count) steps \(Date().timeIntervalSince(start))s")
            #expect((3...6).contains(steps.count))
            #expect(steps.allSatisfy { !$0.line.isEmpty && $0.svg.contains("</svg>") })
        }
    }
}
