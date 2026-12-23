import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Claude desktop starts a new process for a chat (new turn, changed mode); the old one may exit
/// while the new one already waits for a permission. That exit is not the chat ending.
@MainActor
@Suite struct StaleProcessTests {
    func ev(_ kind: AgentEvent.Kind, pid: Int32? = nil) -> AgentEvent {
        var e = AgentEvent(agent: "claude-code", session: "s1", kind: kind, ts: Date(), cwd: "/p")
        e.pid = pid
        return e
    }

    @Test func oldProcessExitDoesNotEndTheChat() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var islands: [Island] = [], resolved: [String] = []
        store.onIsland = { islands.append($0) }
        store.onResolved = { resolved.append($0) }
        store.apply(ev(.sessionStart, pid: 48737))       // the chat's first process
        store.apply(ev(.turnStart, pid: 55348))          // a new process for the new turn
        var ask = ev(.permissionRequest)
        ask.tool = .init(name: "Bash", summary: "Bash: python3 -c …")
        ask.replyId = "r1"
        store.apply(ask)
        let s = store.sessions["claude-code:s1"]!
        #expect(s.status == .waiting)
        #expect(islands.map(\.kind) == [.permission])

        store.processExited(key: s.key, pid: 48737)      // the old process goes
        #expect(s.status == .waiting)                    // still waiting: amber, its request kept
        #expect(s.permission?.replyId == "r1")
        #expect(resolved.isEmpty)                        // its event stays

        store.processExited(key: s.key, pid: 55348)      // the chat's own process goes
        #expect(s.status == .idle)
    }

    /// A second request while the first is shown (parallel subagents): the row shows only the second, so
    /// "Allow" answers what is on screen; the first is held for later.
    @Test func aNewRequestComesFirst() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var released: [String] = []
        store.onReleasePermission = { released.append($0) }
        var a = ev(.permissionRequest)
        a.tool = .init(name: "Bash", summary: "Bash: rm -rf build")
        a.detail = "rm -rf build"
        a.replyId = "r1"
        store.apply(a)
        var b = ev(.permissionRequest)
        b.tool = .init(name: "mcp__x__y", summary: "x.y")
        b.replyId = "r2"
        store.apply(b)
        let s = store.sessions["claude-code:s1"]!
        #expect(released.isEmpty && s.heldPermissions.map(\.replyId) == ["r1"])
        #expect(s.permission?.replyId == "r2")
        #expect(s.permission?.detail == nil)
        #expect(s.permission?.tool == "x.y")
    }
}
