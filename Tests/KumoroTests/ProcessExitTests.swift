import Foundation
import Testing
@testable import Kumoro

@Suite struct ProcessExitTests {
    @Test func exitBeforeOrAfterWaitAlwaysResumes() async {
        let early = ProcessExit()
        early.finish()
        await early.wait()
        let late = ProcessExit()
        Task.detached { try? await Task.sleep(for: .milliseconds(20)); late.finish() }
        await late.wait()
        late.finish()   // a second signal is harmless
    }

    /// Many short-lived children under concurrency: the old waitUntilExit() path could wait forever here.
    @Test func manyFastChildrenNeverStrandTheWaiter() async throws {
        try await withThrowingTaskGroup(of: Int32.self) { group in
            for _ in 0..<64 {
                group.addTask {
                    let p = Process(), pipe = Pipe()
                    p.executableURL = URL(fileURLWithPath: "/bin/echo")
                    p.arguments = ["[]"]
                    p.standardOutput = pipe
                    let exited = ProcessExit()
                    p.terminationHandler = { _ in exited.finish() }
                    try p.run()
                    _ = try pipe.fileHandleForReading.readToEnd()
                    await exited.wait()
                    return p.terminationStatus
                }
            }
            for try await status in group { #expect(status == 0) }
        }
    }
}
