import Testing
@testable import Kumoro

/// "can it do like turn down brightness or increase the volume?" — the model presses the Mac's own keys.
@Suite struct KumoroSystemKeyTests {
    @Test func namesAndLevels() {
        #expect(KumoroSystemKey("volumeup") == .press(action: "volume_up"))
        #expect(KumoroSystemKey("brightnessdown") == .press(action: "brightness_down"))
        #expect(KumoroSystemKey("volume=40") == .level(action: "volume_set", percent: 40))
        #expect(KumoroSystemKey("brightness=70%") == .level(action: "brightness_set", percent: 70))
        #expect(KumoroSystemKey("volume=140") == nil)
        #expect(KumoroSystemKey("cmd+w") == nil)
        #expect(KumoroSystemKey("enter") == nil)
    }

    @Test func lineParsesAndPromptTeachesIt() {
        let d = try? KumoroLines.parse("k volumedown\nk brightness=30\ndone Turned it down.", ids: [], final: true)
        #expect(d?.steps.count == 2)
        #expect(KumoroLines.instructions.contains("k volumeup"))
    }
}
