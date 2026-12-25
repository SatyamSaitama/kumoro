import Foundation
import Testing
@testable import Kumoro

@MainActor
@Suite struct KumoroWorkspaceTests {
    @Test func savedProjectsNeverInheritEditAccess() throws {
        let suite = "kumoro-tests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let nav = KumoroNav(defaults: defaults, scope: .display(1))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let project = root.appendingPathComponent("App")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        nav.draft = "Check the login screen"
        nav.selectProject(root)
        nav.edits = true
        nav.selectProject(project)
        #expect(!nav.edits)
        nav.selectProject(root)
        #expect(nav.projects == [root.path, project.path])
        let restored = KumoroNav(defaults: defaults, scope: .display(1))
        #expect(restored.projects == nav.projects)
        #expect(restored.project == nil)
        nav.forget(project.path)
        nav.useScreen(.window(7, app: "Preview", title: "Sketch"))
        #expect(nav.projects == [root.path])
        #expect(nav.draft == "Check the login screen")
        #expect(nav.project == nil)
        #expect(nav.scope.title == "Preview — Sketch")
    }

    @Test func missingProjectKeepsDraftAndDoesNotDispatch() async throws {
        let suite = "kumoro-tests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let nav = KumoroNav(defaults: defaults, scope: .display(1))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        nav.selectProject(missing)
        #expect(nav.error != nil && nav.project == nil && nav.projects.isEmpty)
        nav.draft = "Check tests"
        nav.project = missing
        nav.error = nil
        await nav.submitProject()
        #expect(nav.error != nil && nav.draft == "Check tests" && !nav.submitting)
    }

    @Test func projectsRequireReadOnlySupportOrExplicitEdits() {
        #expect(KumoroNav.accessWarning(for: .openCode, edits: false) != nil)
        #expect(KumoroNav.accessWarning(for: .openCode, edits: true) == nil)
        #expect(KumoroNav.accessWarning(for: .codex, edits: false) == nil)
    }

    @Test func unconfiguredLocalModelAllowsLocalActionsButCannotStartCloudPlanner() async {
        let session = KumoroSession(engine: .local, localModel: nil)
        session.startCapture = false
        session.makePlanner = { _ in
            Issue.record("A local request reached the cloud planner.")
            return FakePlanner([])
        }
        await session.start(scope: .display(1), voice: false)
        #expect(session.usingLocal && session.isActive)
        session.mode = .act
        session.preferShortcuts = true
        session.permission = .pauseOnRisk
        session.submit("show system uptime")
        await waitUntil { session.goal == nil }
        #expect(session.reply?.contains("up") == true)
        #expect(session.callsThisSession == 0)
        session.submit("Describe the screen")
        await waitUntil { session.goal == nil }
        #expect(session.lastError?.contains("local model") == true)
        #expect(session.callsThisSession == 0 && session.isActive)
        await session.end(reason: nil)
    }
}
