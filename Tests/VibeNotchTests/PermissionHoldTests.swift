import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// When VibeNotch holds a permission request for its buttons (the notch's, or the menu bar list's), and
/// when it lets the hook go.
@MainActor
struct PermissionHoldTests {
    /// Every request says what it asks to do the same way: built-in tools in plain words, any other by its name.
    @Test func everyToolSaysWhatItAsks() {
        #expect(L.action("Bash", russian: false) == "Run command")
        #expect(L.action("mcp__scheduled-tasks__update_scheduled_task", russian: false) == "Update scheduled task")
        #expect(L.action("mcp__ccd_directory__change_directory", russian: false) == "Change directory")
        #expect(L.action("ExitPlanMode", russian: false) == "Approve plan")
    }

    /// After a restart Claude only says the chat waits: the tool call that has not ended is the request, shown alike.
    @Test func aWaitWithoutDetailsShowsThePendingCall() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        let t = Date()
        var call = AgentEvent(agent: "claude-code", session: "w1", kind: .toolStart, ts: t, cwd: "/tmp")
        call.tool = .init(name: "mcp__ccd_directory__change_directory", summary: "ccd_directory.change_directory")
        call.detail = "/tmp/other"
        store.apply(call, replay: true)
        store.apply(AgentEvent(agent: "claude-code", session: "w1", kind: .inputRequest, ts: t.addingTimeInterval(1), cwd: "/tmp"), replay: true)
        let r = store.session("claude-code:w1")?.request
        #expect(r?.name == "mcp__ccd_directory__change_directory" && r?.detail == "/tmp/other")
        #expect(r?.replyId == nil)
    }

    /// Answered in Claude's own dialog: its registry turns from "waiting" to "busy", and the held request goes
    /// (its hook is let go, its buttons with it); the chat works on.
    @Test func anAnswerInClaudeLetsTheHookGo() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var released: [String] = []
        store.onReleasePermission = { released.append($0) }
        var e = AgentEvent(agent: "claude-code", session: "a", kind: .permissionRequest, ts: Date(), cwd: "/p")
        e.replyId = "r1"
        store.apply(e)
        func registry(_ status: String, _ t: Double) {
            store.applyRegistry([.init(pid: 1, sessionId: "a", hostId: "local_a", cwd: "/p", name: nil,
                                       status: status, updatedAt: Date().addingTimeInterval(t))], replay: false)
        }
        registry("waiting", 0.1)
        #expect(released.isEmpty && store.session("claude-code:a")?.permission?.replyId == "r1")
        registry("busy", 1)
        #expect(released == ["r1"])
        #expect(store.session("claude-code:a")?.permission == nil && store.session("claude-code:a")?.status == .working)
    }

    /// A request whose hook let go (answerable only in the agent's own dialog) takes its
    /// event away, buttons and all, so the next event in line shows.
    @Test func aReleasedRequestTakesItsEventAway() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var gone: [String] = []
        store.onResolved = { gone.append($0) }
        for (session, id) in [("a", "r1"), ("b", "r2")] {
            var e = AgentEvent(agent: "claude-code", session: session, kind: .permissionRequest, ts: Date(), cwd: "/p")
            e.replyId = id
            store.apply(e)
        }
        store.permissionReleased("r1")
        #expect(gone == ["claude-code:a"])
        store.permissionReleased("r2")
        #expect(gone == ["claude-code:a", "claude-code:b"])
        #expect(store.sessions.values.allSatisfy { $0.permission?.replyId == nil })
    }

    let agent = AgentInfo.claude

    /// A chat with these requests held, all open at once, and Claude's registry saying it waits.
    func waiting(on requests: [String]) -> (SessionStore, AgentSession, () -> (released: [String], shown: [String?])) {
        let store = SessionStore()
        store.runningAgents = [agent]
        var released: [String] = [], shown: [String?] = []
        store.onReleasePermission = { released.append($0) }
        store.onIsland = { [weak store] i in shown.append(i.sessionKey.flatMap { store?.sessions[$0]?.permission?.detail }) }
        for id in requests {
            var e = AgentEvent(agent: agent, session: "a", kind: .permissionRequest, ts: Date(), cwd: "/p")
            e.tool = .init(name: "WebFetch", summary: "WebFetch \(id)")
            e.detail = "https://example.com/\(id)"
            e.replyId = id
            store.apply(e)
        }
        registry(store, "waiting")
        return (store, store.sessions["\(agent):a"]!, { (released, shown) })
    }

    func registry(_ store: SessionStore, _ status: String) {
        store.applyRegistry([.init(pid: 1, sessionId: "a", hostId: "local_a", cwd: "/p", name: nil, status: status, updatedAt: Date())], replay: false)
    }

    /// Tools called at once ask at once: each request gets its turn, and another hook that comes meanwhile
    /// answers none.
    @Test func requestsMadeAtOnceAreAnsweredOneByOne() {
        let (store, s, log) = waiting(on: ["r1", "r2"])
        #expect(log().released.isEmpty && s.permission?.replyId == "r2")
        for kind in [AgentEvent.Kind.toolEnd, .turnStart] { store.apply(AgentEvent(agent: agent, session: "a", kind: kind, ts: Date(), cwd: "/p")) }
        #expect(s.status == .waiting && log().released.isEmpty)
        let asked = s.permission!
        store.answer(s, allow: true)
        store.checkAnswered(s, asked)
        #expect(s.status == .waiting && s.permission?.replyId == "r1" && log().released.isEmpty)
        #expect(log().shown.last == "https://example.com/r1")
        // Answered in Claude: nothing waits any more.
        registry(store, "busy")
        #expect(s.status == .working && log().released == ["r1"] && s.heldPermissions.isEmpty)
    }

    /// Answered in Claude, all but the one in the notch: the others' hooks go too.
    @Test func theLastAnswerLetsTheOtherHooksGo() {
        let (store, s, log) = waiting(on: ["r1", "r2"])
        let asked = s.permission!
        store.answer(s, allow: false)
        registry(store, "busy")
        store.checkAnswered(s, asked)
        #expect(s.status == .working && log().released == ["r1"])
    }

    /// A tool that must be allowed in the app itself: Claude does not take the answer and still waits. So does
    /// the chat, now without buttons that would do nothing.
    @Test func anAnswerClaudeDoesNotTakeIsNotWork() {
        let (store, s, _) = waiting(on: ["r1"])
        let asked = s.permission!
        store.answer(s, allow: true)
        #expect(s.status == .working)
        store.checkAnswered(s, asked)
        #expect(s.status == .waiting && s.request?.detail == "https://example.com/r1" && s.request?.replyId == nil)
    }

    /// Claude desktop asks for access to an app or a site in a dialog of its own, which no hook reports. Claude
    /// Code asks for a permission first, and the app gives it at once: the chat waits all the same, until that
    /// call ends, whatever runs next to it.
    @Test func aDialogOfTheAppItselfIsAWait() {
        let store = SessionStore()
        store.runningAgents = [agent]
        var shown = 0
        store.onIsland = { _ in shown += 1 }
        func call(_ kind: AgentEvent.Kind, _ name: String) {
            var e = AgentEvent(agent: agent, session: "a", kind: kind, ts: Date(), cwd: "/p")
            e.tool = .init(name: name, summary: name)
            if kind == .toolStart { e.detail = "Notes" }
            store.apply(e)
        }
        let tool = "mcp__computer-use__request_access"
        registry(store, "busy")
        store.apply(AgentEvent(agent: agent, session: "a", kind: .turnStart, ts: Date().addingTimeInterval(-5), cwd: "/p"))
        let s = store.sessions["\(agent):a"]!
        call(.toolStart, tool)
        call(.toolStart, "Bash")
        registry(store, "waiting")
        #expect(s.status == .working)   // access given before comes at once: nothing flashes
        registry(store, "busy")
        store.waitInItsApp(s)
        #expect(s.status == .waiting && s.request?.name == tool && s.request?.detail == "Notes" && shown == 1)
        call(.toolEnd, "Bash")
        registry(store, "waiting")
        registry(store, "busy")
        #expect(s.status == .waiting && s.request?.name == tool && shown == 1)
        call(.toolEnd, tool)
        #expect(s.status == .working)
        store.waitInItsApp(s)   // over before anyone looked
        #expect(s.status == .working)
        // Stopped with the dialog open: the next turn does not wait for it.
        call(.toolStart, tool)
        registry(store, "idle")
        store.apply(AgentEvent(agent: agent, session: "a", kind: .turnStart, ts: Date(), cwd: "/p"))
        store.waitInItsApp(s)
        #expect(s.status == .working)
    }

    /// The end of such a call is told by its name: by the hook, and by the transcript (after a restart too).
    @Test func theEndOfADialogNamesItsCall() {
        let tool = "mcp__computer-use__request_access"
        #expect(HookAdapters.asksInItsApp(tool) && !HookAdapters.asksInItsApp("mcp__computer-use__app_click"))
        func hook(_ name: String) -> AgentEvent? { HookAdapters.claude(["session_id": "a", "hook_event_name": name, "tool_name": tool]) }
        #expect(hook("PermissionRequest") == nil && hook("PostToolUse")?.tool?.name == tool)
        let source = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let call = #"{"isSidechain":false,"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"mcp__computer-use__request_access","input":{"reason":"Notes"}}]},"timestamp":"2026-01-01T00:00:00.000Z"}"#
        let result = #"{"isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"ok"}]},"timestamp":"2026-01-01T00:00:09.000Z"}"#
        #expect(source.parse(Data(call.utf8), session: "a").first?.detail == "Notes")
        #expect(source.parse(Data(result.utf8), session: "a").first?.tool?.name == tool)
    }

    /// What Claude Code gets back: a plan is approved only with its input, a tool of any other kind without.
    @Test func whatTheHookAnswers() throws {
        func decision(_ answer: String?, _ tool: String) throws -> [String: Any]? {
            guard let s = HookAdapters.permissionOutput(answer, to: ["tool_name": tool, "tool_input": ["plan": "# Plan"]]) else { return nil }
            let j = try #require(JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: [String: Any]])
            #expect(j["hookSpecificOutput"]?["hookEventName"] as? String == "PermissionRequest")
            return j["hookSpecificOutput"]?["decision"] as? [String: Any]
        }
        #expect(try decision("none", "Bash") == nil && decision(nil, "Bash") == nil)
        #expect(try decision("deny", "ExitPlanMode")?["behavior"] as? String == "deny")
        let bash = try decision("allow", "Bash"), plan = try decision("allow", "ExitPlanMode")
        #expect(bash?["behavior"] as? String == "allow" && bash?["updatedInput"] == nil)
        #expect(plan?["behavior"] as? String == "allow" && plan?["updatedInput"] as? [String: String] == ["plan": "# Plan"])
        #expect(HookAdapters.canAnswer(entrypoint: "claude-desktop") && HookAdapters.canAnswer(entrypoint: "cli"))
        #expect(!HookAdapters.canAnswer(entrypoint: "sdk-cli") && !HookAdapters.canAnswer(entrypoint: nil))   // a script's run
    }

    /// A request is held as long as its hook waits, not only as long as an idle client is kept.
    @Test func aWaitingHookIsNotDropped() async throws {
        let path = "/tmp/vn-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(path) }
        var server: EventServer?
        server = EventServer(path: path, idleLimit: 0.1) { events in
            guard let id = events.first?.replyId else { return }
            server?.reply(id, "hold", final: false)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { server?.reply(id, "allow", final: true) }
        }
        server?.start()
        while !FileManager.default.fileExists(atPath: path) { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        let answer = await Task.detached {
            var e = AgentEvent(agent: "claude-code", session: "a", kind: .permissionRequest, ts: Date())
            e.replyId = "r1"
            return SocketClient.request(e, path: path)
        }.value
        #expect(answer == "allow")
    }
}
