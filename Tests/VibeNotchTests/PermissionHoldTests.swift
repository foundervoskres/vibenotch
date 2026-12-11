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
        #expect(L.action("ExitPlanMode", russian: false) == "Exit plan mode")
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

    @Test func claudeInFrontAnswersInItsOwnDialog() {
        // Any chat of Claude, a side session too: Claude's window shows the request, the hook is released.
        #expect(!AppDelegate.holdsForAnswer(agent: "claude-code", front: "com.anthropic.claudefordesktop", shown: true))
    }

    @Test func anotherAppInFrontHoldsForTheNotch() {
        #expect(AppDelegate.holdsForAnswer(agent: "claude-code", front: "com.apple.Terminal", shown: true))
        #expect(AppDelegate.holdsForAnswer(agent: "claude-code", front: "com.openai.chat", shown: true))
        #expect(AppDelegate.holdsForAnswer(agent: "claude-code", front: nil, shown: true))
    }

    /// Nothing shows it (Claude desktop closed): the hook goes at once, so the agent asks in its own way
    /// without waiting.
    @Test func notShownIsNeverHeld() {
        #expect(!AppDelegate.holdsForAnswer(agent: "claude-code", front: "com.apple.Terminal", shown: false))
    }

    /// A request handed to the agent's own dialog (its app came to the front, or the hook let go) takes its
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
        store.releasePermissions(agent: "claude-code")
        #expect(gone == ["claude-code:a", "claude-code:b"])
        #expect(store.sessions.values.allSatisfy { $0.permission?.replyId == nil })
    }
}
