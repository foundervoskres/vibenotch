import Foundation
import Testing
@testable import VibeNotchKit

@Suite struct SummaryTests {
    @Test func bash() {
        #expect(ToolSummary.summarize(tool: "Bash", input: ["command": "npm test\nnpm run lint"], cwd: nil) == "Bash: npm test")
    }
    @Test func edit() {
        #expect(ToolSummary.summarize(tool: "Edit", input: ["file_path": "/p/app/src/auth.ts"], cwd: "/p/app") == "Edit src/auth.ts")
    }
    @Test func mcp() {
        #expect(ToolSummary.summarize(tool: "mcp__github__create_issue", input: nil, cwd: nil) == "github.create_issue")
        #expect(ToolSummary.summarize(tool: "ExitPlanMode", input: ["plan": "# Add a cache\n\n## Steps\n- one"], cwd: nil) == "Plan: Add a cache")
    }
    @Test func webfetch() {
        #expect(ToolSummary.summarize(tool: "WebFetch", input: ["url": "https://example.com/a?b=c"], cwd: nil) == "WebFetch example.com")
    }
    @Test func patch() {
        let p = "*** Begin Patch\n*** Update File: src/a.ts\n@@\n-old\n+new\n+more\n*** End Patch"
        #expect(PatchStats.files(in: p) == ["src/a.ts"])
    }
}

@Suite struct AdapterTests {
    @Test func claudePermission() {
        let e = HookAdapters.claude(["session_id": "s1", "hook_event_name": "PermissionRequest", "cwd": "/p",
                                     "tool_name": "Bash", "tool_input": ["command": "rm -rf build"]])
        #expect(e?.kind == .permissionRequest)
        #expect(e?.tool?.summary == "Bash: rm -rf build")
    }
    @Test func askUserQuestionIsAQuestion() {
        let input: [String: Any] = ["questions": [
            ["question": "Which provider?", "header": "Pay", "multiSelect": false,
             "options": [["label": "Stripe", "description": "x"], ["label": "Adyen", "description": "y"]]],
            ["question": "Ship today?", "options": [["label": "Yes"]]],
        ]]
        for name in ["PreToolUse", "PermissionRequest"] {
            let e = HookAdapters.claude(["session_id": "s1", "hook_event_name": name, "tool_name": "AskUserQuestion", "tool_input": input])
            #expect(e?.kind == .inputRequest)
            #expect(e?.ask == "Which provider?  +1")
            #expect(e?.detail == nil)
        }
    }
    @Test func detailIsNeverJSON() {
        let d = ToolSummary.detail(tool: "mcp__db__query", input: ["sql": "select 1\nfrom t", "limit": 5, "opts": ["a": 1]])
        #expect(d == "limit: 5\nsql: select 1")
        #expect(ToolSummary.detail(tool: "X", input: ["opts": ["a": 1]]) == nil)
        // Claude's own "_approval" is not what the agent asked; the one value left stands alone.
        let access = ToolSummary.detail(tool: "mcp__computer-use__request_access",
                                        input: ["_approval": "app: up to 24 hours", "apps": ["com.example.app"], "reason": "Check the window"])
        #expect(access == "Check the window")
        // A switch reads as itself, not as 0 or 1.
        #expect(ToolSummary.detail(tool: "mcp__s__t", input: ["enabled": false, "taskId": "a"]) == "enabled: false\ntaskId: a")
    }
    @Test func roundTrip() throws {
        var e = AgentEvent(agent: "x", session: "1", kind: .toolStart, ts: Date(timeIntervalSince1970: 100), cwd: "/p")
        e.tool = .init(name: "Bash", summary: "Bash: npm test")
        e.parent = "0"
        e.detail = "npm test"
        let line = try #require(e.line())
        let j = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(AgentEvent(json: j) == e)
    }
}
