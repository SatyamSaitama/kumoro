import AppKit
import SceneKit
import Testing
@testable import Kumoro

@Suite struct KumoroModelTests {
    @Test func theReadyModelsAreWhole() throws {
        for ready in KumoroReadyModel.all {
            let scene = try KumoroModelReader.scene(ready.json, ready: { _ in nil })
            #expect(scene.notes.isEmpty, "\(ready.name): \(scene.notes)")
            // Every part the teacher is told about exists.
            let named = ready.guide.components(separatedBy: "Parts: ")[1].components(separatedBy: ".")[0].components(separatedBy: ", ")
            for id in named { #expect(scene.index(id) != nil, "\(ready.name) has no \(id)") }
            let rig = KumoroModelRig(scene)
            #expect(rig.triangles > 1000 && rig.triangles < 150_000)
        }
    }

    @Test func theEngineKeepsTime() throws {
        let rig = KumoroModelRig(try #require(KumoroReadyModel.named("engine")))
        let piston = try #require(rig.scene.index("piston")), valve = try #require(rig.scene.index("intake-valve"))
        func y(_ i: Int, _ phase: Double) -> Double { rig.world(phase: phase, apart: 0)[i].columns.3.y }
        // Top at 0 and 0.5, bottom at 0.25 and 0.75: two turns of the crank per cycle.
        #expect(abs(y(piston, 0) - y(piston, 0.5)) < 0.001 && abs(y(piston, 0.25) - y(piston, 0.75)) < 0.001)
        #expect(abs(y(piston, 0) - y(piston, 0.25) - 2) < 0.001)   // the stroke is twice the throw
        #expect(y(valve, 0.15) < y(valve, 0.5) - 0.2)              // open on intake, shut on compression
        #expect(abs(y(valve, 0.4) - y(valve, 0.6)) < 0.001)
    }

    @Test func badScenesAreRefusedNotShown() {
        for bad in ["", "not json", "{}", #"{"parts":[]}"#, #"{"use":"dragon"}"#, #"{"parts":[{"id":"a","shape":"weird"}]}"#,
                    #"{"parts":[{"id":"a","shape":"box","size":[1,1,1],"in":"a"}]}"#, "{\"title\":\"" + String(repeating: "x", count: 25_000) + "\"}"] {
            #expect(throws: KumoroModelProblem.self, "\(bad.prefix(40))") { try KumoroModelReader.scene(bad) }
        }
        let wild = try? KumoroModelReader.scene(#"{"cycle":0.001,"parts":[{"id":"a","shape":"sphere","r":1e9}],"motion":[{"part":"a","spin":[0,1,0],"turns":1e9},{"part":"zz","slide":[1,0,0],"keys":[[0,1]]}]}"#)
        #expect(wild?.cycle ?? 0 >= 1 && wild?.motion.count == 1)
    }

    @Test func onlyRequestsForOneGetAModel() {
        for yes in ["explain how a four-stroke engine works in 3D", "show me the heart in 3D", "how does the human heart work", "explain DNA with a 3D model",
                    "how does a car engine work"] { #expect(KumoroModelPrompt.wanted(yes), "\(yes)") }
        for no in ["how does 3D printing work", "explain search engines", "explain the engine of growth", "what is a good heart rate", "explain transformers",
                   "explain photosynthesis, not in 3d"] { #expect(!KumoroModelPrompt.wanted(no), "\(no)") }
        #expect(KumoroModelPrompt.lesson(goal: "the human heart").contains(#"{"use":"heart"}"#))
        #expect(KumoroModelPrompt.lesson(goal: "a benzene ring in 3D").contains("Shapes:"))
    }

    /// The worked example in the prompt has to be readable by the reader it teaches.
    @Test func theExampleInThePromptWorks() throws {
        let prompt = KumoroModelPrompt.lesson(goal: "a lever in 3D")
        let example = try #require(prompt.components(separatedBy: "Example of a whole model: ").last)
        let scene = try KumoroModelReader.scene(try #require(KumoroModelReply.object(after: "MODEL:", in: example)))
        #expect(scene.parts.count == 4 && scene.motion.count == 1 && scene.notes.isEmpty)
    }

    @MainActor @Test func stepsWaitForTheModel() throws {
        let q = KumoroLessonQueue(awaitsModel: true)
        q.update(#"MODEL: {"use":"he"#)
        #expect(q.model == nil && q.steps.isEmpty)
        q.update("""
        MODEL: {"use":"heart"}
        STEP: Blood comes in on the right.
        VIEW: {"show":["right-atrium"],"look":[-20,10],"zoom":1.5,"phase":[0.5,1],"note":"1. In"}
        STEP: Then it is squeezed
        """)
        #expect(q.model?.title == "The heart" && q.steps.count == 1)
        #expect(q.steps.first?.line == "Blood comes in on the right." && q.steps.first?.view?.show == ["right-atrium"])
        let bad = KumoroLessonQueue(awaitsModel: true)
        bad.update(#"MODEL: {"parts":[]} STEP: x VIEW: {"zoom":1}"#)
        #expect(bad.model == nil && bad.problem != nil && bad.steps.isEmpty)
        let drawn = KumoroLessonQueue()
        drawn.update(#"STEP: Hello <svg viewBox="0 0 1000 700"><path d="M0 0 L9 9"/></svg>"#)
        #expect(drawn.steps.count == 1 && drawn.steps[0].view == nil)
    }

    /// Codex answers in JSON and was only told the line form, so "show me the heart in 3D" searched the web instead.
    @MainActor @Test func everyEngineIsToldItsOwnWay() throws {
        let lines = KumoroSession.outputNote(teachOnly: false, lines: true), json = KumoroSession.outputNote(teachOnly: false, lines: false)
        #expect(lines.contains("m lesson 3d") && json.contains(#""model":"3d""#) && !json.contains("m lesson"))
        #expect(lines.contains("show me the heart in 3D") && json.contains("Nearly every request is an action"))
        #expect(!KumoroLessonStyle.choices(last: nil, settled: false, lines: false).contains("m lesson"))
        let d = try KumoroParser.parse(#"{"steps":[],"next":"done","output":"lesson","model":"3d","paper":"sketchpad"}"#, ids: [], pictureSize: nil)
        #expect(d.output == .lesson && d.solid && d.paper == .sketchpad)
    }

    @Test func theModelCanPickIt() throws {
        let d = try KumoroLines.parse("m lesson 3d", ids: [], final: true)
        #expect(d.output == .lesson && d.solid)
        #expect(try !KumoroLines.parse("m lesson blueprint", ids: [], final: true).solid)
    }

    /// The teacher's standing instructions said "SVG blocks only", so Codex ignored the 3D request and drew instead.
    @MainActor @Test func theTeacherIsAllowedToUseAModel() {
        let i = KumoroPlannerRole.lesson.instructions
        #expect(i.contains("MODEL line") && i.contains("VIEW lines") && !i.contains("reply only with STEP lines"))
    }

    @Test func plainActionsAreNeverLessons() {
        for yes in ["open the engine diagram on my desktop", "find a 3D model of a heart on Sketchfab", "Send Sam the lesson notes", "please play a heart surgery video",
                    "can you search for 3D printers"] { #expect(KumoroSession.plainlyAnAction(yes), "\(yes)") }
        for no in ["show me the heart in 3D", "how does an engine work", "draw a cat", "open Excalidraw and draw a cat", "find the area of a circle and explain it",
                   "explain how to send email"] { #expect(!KumoroSession.plainlyAnAction(no), "\(no)") }
    }

    @MainActor @Test func aLessonForAPlainActionIsAskedAgain() async {
        let p = FakePlanner(["m lesson 3d", "c e1\ncontinue", "done Opened it."]), a = RecordingActor()
        let s = await makeSession(p, actor: a)
        s.muscleMemory = false
        s.submit("open the engine diagram on my desktop")
        await waitUntil { s.goal == nil }
        #expect(a.ran == [.click(.element("e1"), button: "left", count: 1)])
        #expect(p.turns.count == 3 && p.turns[1].results.contains { $0.contains("not to teach") })
        await s.end(reason: nil)
    }
}
