import Testing
@testable import Kumoro

@Suite struct KumoroUpdateTests {
    @Test func comparesVersionsAsNumbers() {
        for (tag, current) in [("v1.10", "1.9.2"), ("1.0.1", "1.0.0"), ("v2", "1.9")] { #expect(KumoroUpdate.isNewer(tag, than: current), "\(tag)") }
        for (tag, current) in [("v1.0.0", "1.0.0"), ("v1.0", "1.0.0"), ("0.9", "1.0.0"), ("nightly", "1.0.0"), ("v1.1-beta", "1.0.0"), ("", "1.0.0")] {
            #expect(!KumoroUpdate.isNewer(tag, than: current), "\(tag)")
        }
    }
}
