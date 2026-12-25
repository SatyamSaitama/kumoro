import Testing
import Foundation
@testable import Kumoro

actor SwapLog { var swaps: [String] = []; func add(_ m: String) { swaps.append(m) } }

@Suite struct ModelLanesTests {
    func lanes(_ log: SwapLog) async -> ModelLanes {
        let l = ModelLanes()
        await l.configure(heavy: [.init(model: "vision", context: 1, parallel: 1, keepsLight: true),
                                  .init(model: "reason", context: 1, parallel: 1, keepsLight: false)],
                          light: ("tiny", 1, 1), resident: "vision")
        await l.setLoader { lane, _, _ in await log.add(lane.model) }
        return l
    }

    @Test func residentModelRunsWithoutSwapping() async {
        let log = SwapLog(); let l = await lanes(log)
        #expect(await l.acquire("vision") == "vision")
        #expect(await l.acquire("tiny") == "tiny")   // light model sits next to the vision model
        await l.release("vision")
        #expect(await log.swaps.isEmpty)
    }

    @Test func otherModelWaitsForDrainThenSwaps() async {
        let log = SwapLog(); let l = await lanes(log)
        _ = await l.acquire("vision")
        let waiter = Task { await l.acquire("reason") }   // interactive (not background) → switches as soon as idle
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await log.swaps.isEmpty)
        await l.release("vision")
        #expect(await waiter.value == "reason")
        #expect(await log.swaps == ["reason"])
        // While the reasoning model is resident, light requests are served by it.
        #expect(await l.acquire("tiny") == "reason")
    }

    @Test func unknownModelsPassThrough() async {
        let log = SwapLog(); let l = await lanes(log)
        #expect(await l.acquire("remote-model") == "remote-model")
    }
}

@Suite @MainActor struct GutterTests {
}

@Suite @MainActor struct MentionTests {
    @Test func namesCountAsMentions() {
        #expect(CallText.mentions("Kakashi, is it true you were late?", "Kakashi"))
        #expect(CallText.mentions("hey @sai status?", "Sai"))
        #expect(!CallText.mentions("the saint is here", "Sai"))
        #expect(CallText.mentions("what about L?", "L"))
        #expect(!CallText.mentions("let's go", "L"))
    }
}

@Suite @MainActor struct CallTests {
    @Test func spokenTextIsCleaned() {
        #expect(AppState.spoken("*sighs* What a drag… 😩 fine, **I'll** do it.", name: "Shikamaru") == "What a drag… fine, I'll do it.")
        #expect(AppState.spoken("Kakashi: Yo. (waves)", name: "Kakashi") == "Yo.")
    }
    @Test func hangUpPhrases() {
        #expect(AppState.isHangUp("ok bye guys"))
        #expect(AppState.isHangUp("I gotta go"))
        #expect(!AppState.isHangUp("what's up"))
    }
}

private struct Slots: Equatable {
    var context: Int, parallel: Int
    init(_ c: Int, _ p: Int) { context = c; parallel = p }
    init(_ t: (context: Int, parallel: Int)) { context = t.context; parallel = t.parallel }
}

@Suite struct ModelLoadSettingsTests {
    @Test func oneSlotGetsTheWholeContextUnlessThereIsRoomForTwo() {
        #expect(Slots(ModelPinner.slots(main: true, profile: .lean, singleModel: false, physicalGB: 64)) == Slots(32_768, 1))
        #expect(Slots(ModelPinner.slots(main: true, profile: .performance, singleModel: true, physicalGB: 64)) == Slots(32_768, 1))
        #expect(Slots(ModelPinner.slots(main: true, profile: .performance, singleModel: false, physicalGB: 24)) == Slots(32_768, 1))
        #expect(Slots(ModelPinner.slots(main: true, profile: .performance, singleModel: false, physicalGB: 64)) == Slots(65_536, 2))
        #expect(Slots(ModelPinner.slots(main: false, profile: .performance, singleModel: false, physicalGB: 64)) == Slots(16_384, 1))
    }

    @Test func reasoningEffortUsesValuesTheModelAccepts() {
        #expect(ModelGateway.effortValue("none", model: "qwen/qwen3.6-27b") == "low")
        #expect(ModelGateway.effortValue("none", model: "openai/gpt-oss-20b") == "low")
        #expect(ModelGateway.effortValue("none", model: "google/gemma-3-12b") == "none")
        #expect(ModelGateway.effortValue("high", model: "qwen/qwen3.6-27b") == nil)
    }

    @Test func contextOverflowIsRecognised() {
        #expect(ModelGateway.isContextOverflow("The number of tokens to keep from the initial prompt is greater than the context length"))
        #expect(!ModelGateway.isContextOverflow("Model not found"))
        var body: [String: Any] = ["reasoning_effort": "none"]
        #expect(ModelGateway.fixRejectedEffort(&body, error: "Invalid reasoning_effort: none", model: "some-model"))
        #expect(body["reasoning_effort"] as? String == "low")
        #expect(ModelGateway.effortValue("none", model: "some-model") == "low")
    }
}

@Suite struct ImageFallbackTests {
    @Test func textOnlyModelsGetTheTextBack() {
        #expect(ModelGateway.rejectsImages("The provided messages contain images, but openai/gpt-oss-20b does not support image inputs."))
        #expect(!ModelGateway.rejectsImages("Model not found"))
        let parts: [[String: Any]] = [["type": "text", "text": "screen text"], ["type": "image_url", "image_url": ["url": "data:"]]]
        let messages: [[String: Any]] = [["role": "system", "content": "rules"], ["role": "user", "content": parts]]
        var body: [String: Any] = ["messages": messages]
        #expect(ModelGateway.stripImages(&body))
        let user = (body["messages"] as? [[String: Any]])?.last?["content"] as? String ?? ""
        #expect(user.hasPrefix("screen text"))
        #expect(!ModelGateway.stripImages(&body))   // nothing left to strip
    }
}
