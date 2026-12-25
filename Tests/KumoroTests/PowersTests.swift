import Foundation
import Testing
@testable import Kumoro

@MainActor @Suite struct PowersTests {
    @Test func oldSavedSkillsStillLoad() throws {
        let old = #"[{"id":"7E1A5B2C-0000-4000-8000-000000000001","name":"Commit a file","trigger":"commit it","steps":["a","b"],"createdAt":0,"uses":2}]"#
        let skills = try JSONDecoder().decode([Skill].self, from: Data(old.utf8))
        #expect(skills.first?.uses == 2)
        #expect(skills.first?.successes == nil)
        #expect(skills.first?.track == "saved by you")
    }

    @Test func skillTrackRecord() {
        var s = Skill(name: "x", trigger: "x", steps: ["a", "b"])
        s.successes = 3; s.failures = 1; s.bestRounds = 4
        #expect(s.track == "worked 3 of 4 times, best in 4 steps")
    }

    @Test func recallOnlyForYourOwnStuff() {
        #expect(AppState.isRecallRequest("what did priya say about the budget"))
        #expect(AppState.isRecallRequest("search my notes for pricing"))
        #expect(!AppState.isRecallRequest("what did you do today"))
        #expect(!AppState.isRecallRequest("what did i miss"))
        #expect(!AppState.isRecallRequest("open safari"))
    }

    @Test func morningHabitNeedsThreeDaysAndTwoApps() {
        let days = [["Slack", "Mail", "Safari"], ["Mail", "Slack"], ["Slack", "Calendar", "Mail"], ["Xcode"]]
        let a = AppState.habit(days: days, firstMinutes: [545, 550, 560, 600])
        #expect(a?.prompt == "open Mail and Slack")
        #expect(a?.time == "9:20")
        #expect(a?.days == [2, 3, 4, 5, 6])
        #expect(AppState.habit(days: [["Slack", "Mail"], ["Slack", "Mail"]], firstMinutes: [540]) == nil)
        #expect(AppState.habit(days: [["Slack"], ["Slack"], ["Slack"]], firstMinutes: [540]) == nil)
    }

    @Test func appLists() {
        #expect(AppState.appList("Slack, Mail and Calendar.") == ["Slack", "Mail", "Calendar"])
    }

    @Test func mcpHandshakeAndTools() {
        let (s1, init1) = ControlBridge.shared.mcp(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
        #expect(s1 == 200)
        #expect(((init1["result"] as? [String: Any])?["serverInfo"] as? [String: Any])?["name"] as? String == "kumoro")
        let (_, list) = ControlBridge.shared.mcp(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let names = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        #expect(names.contains("point") && names.contains("speak"))
        let (s3, _) = ControlBridge.shared.mcp(["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(s3 == 202)
        let (_, bad) = ControlBridge.shared.mcp(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "click"]])
        #expect(bad["error"] != nil)   // no clicking through MCP
    }
}

@MainActor @Suite struct ByeTests {
    @Test func signOffsEndListening() {
        for s in ["Bye", "bye!", "ok bye", "Thanks, bye.", "see you", "that's it", "go to sleep", "companion, bye", "goodbye", "stop listening"] {
            #expect(AppState.isConversationExit(s.lowercased()), "\(s)")
        }
    }

    @Test func realRequestsAreNotGoodbyes() {
        for s in ["stop", "done", "send the bye email to priya", "turn off the wake word", "stop listening for the wake word", "what's on my screen"] {
            #expect(!AppState.isConversationExit(s), "\(s)")
        }
    }
}

@Suite struct SkillMatchTests {
    let github = Skill(name: "Commit a new GitHub file", trigger: "create binary_search.py on github and commit it", steps: ["a", "b"])
    let timesheet = Skill(name: "Fill in the weekly timesheet", trigger: "fill my timesheet on keka", steps: ["a", "b"])

    @Test func similarRequestsFindTheSkill() {
        #expect(AppState.bestSkill(for: "create notes.md on GitHub", in: [github, timesheet])?.id == github.id)
        #expect(AppState.bestSkill(for: "fill in this week's timesheet", in: [github, timesheet])?.id == timesheet.id)
    }

    @Test func commonWordsDontMatch() {
        #expect(AppState.bestSkill(for: "open the file", in: [github, timesheet]) == nil)
        #expect(AppState.bestSkill(for: "open slack", in: [github, timesheet]) == nil)
        #expect(AppState.bestSkill(for: "what's the weather", in: [github, timesheet]) == nil)
    }
}
