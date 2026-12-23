import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Under a chat: its own plan right under it, then its background tasks, then the chats spawned from it;
/// each group after the first starts after a hairline.
@MainActor
@Suite struct SubChatOrderTests {
    /// A working parent with a plan of `steps` steps and a done, unread side session spawned from it.
    func store(steps: Int, tasks: [String] = []) -> SessionStore {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var start = AgentEvent(agent: "claude-code", session: "parent", kind: .turnStart, ts: Date().addingTimeInterval(-60), cwd: "/p")
        start.title = "Parent"
        store.apply(start)
        if steps > 0 {
            var plan = AgentEvent(agent: "claude-code", session: "parent", kind: .toolStart, ts: Date().addingTimeInterval(-50))
            plan.tool = .init(name: "mcp__ccd_turn__update_plan", summary: "Plan")
            plan.plan = .replace((0..<steps).map { .init("Step \($0)", $0 == 0 ? .active : .pending) })
            store.apply(plan)
        }
        if let s = store.sessions["claude-code:parent"] {
            for (i, d) in tasks.enumerated() {
                store.taskStarted(s, .init(id: "t\(i)", description: d, type: "shell"), at: Date().addingTimeInterval(-40))
            }
            s.hostId = "local_parent"
        }
        // The side session, as Claude desktop records it (spawned from the parent), done and unread.
        var side = AppChatState(agent: "claude-code", sessionId: "side", title: "Side session")
        side.hostId = "local_side"
        side.parentHostId = "local_parent"
        side.unread = true
        side.turnEndedAt = Date().addingTimeInterval(-5)
        side.activityAt = side.turnEndedAt
        store.applyAppStates([side])
        store.expandedParents.insert("claude-code:parent")
        return store
    }

    @Test func planRightUnderTheChatThenSubChats() {
        let store = store(steps: 3)
        let rows = store.rows
        #expect(rows.map(\.id) == ["claude-code:parent", "claude-code:parent#plan0", "claude-code:parent#plan1",
                                   "claude-code:parent#plan2", "claude-code:side"])
        #expect(rows.map(\.divided) == [false, false, false, false, true])   // a hairline above the sub-chat
        // Collapsed, the parent speaks for its sub-chats: the most urgent state among them.
        store.expandedParents.remove("claude-code:parent")
        #expect(store.rows.map(\.id) == ["claude-code:parent"])
        #expect(store.rows.first?.subtree == .working)
    }

    /// Moved out of its parent in Claude ("to top level"): a chat of its own at once, and it stays one when
    /// Claude's list of processes changes.
    @Test func aDetachedChatLeavesItsParent() {
        let store = store(steps: 0)
        func record(_ detached: String) -> AppChatState {
            let now = Date().timeIntervalSince1970 * 1000
            return ClaudeChatStateSource.state(Data("""
            {"cliSessionId":"side","sessionId":"local_side","title":"Side session","lastTurnEdgeAt":\(now),"lastFocusedAt":0,
             "spawnedFrom":{"sessionId":"local_parent"}\(detached)}
            """.utf8))!
        }
        func side() -> Int? { store.rows.first { $0.id == "claude-code:side" }?.depth }
        store.applyAppStates([record("")])
        #expect(side() == 1)
        store.applyAppStates([record(#","lineageDetached":true,"lineageDetachedBy":"user""#)])
        #expect(side() == 0)
        store.applyRegistry([.init(pid: 4242, sessionId: "side", hostId: "local_side", status: "idle", updatedAt: Date())], replay: false)
        #expect(side() == 0)
    }

    /// One continuous line per parent: every row under it but the last goes on ("├"), the last ends it ("└").
    @Test func onlyTheLastRowEndsTheLine() {
        let rows = store(steps: 2, tasks: ["npm test"]).rows
        #expect(rows.map(\.last) == [true, false, false, false, true])
        #expect(rows.allSatisfy { $0.rails.isEmpty })   // a top-level parent: no line passes through
    }

    /// A sub-chat waiting for the user is never hidden: under a collapsed parent it is shown on its own,
    /// the parent does not take on its amber, and the line ends at it.
    @Test func aWaitingSubChatShowsUnderACollapsedParent() {
        let store = store(steps: 2)
        var start = AgentEvent(agent: "claude-code", session: "ask", kind: .turnStart, ts: Date().addingTimeInterval(-20), cwd: "/p")
        start.parent = "parent"
        store.apply(start)
        var p = AgentEvent(agent: "claude-code", session: "ask", kind: .permissionRequest, ts: Date().addingTimeInterval(-10))
        p.message = "Bash: npm run db:migrate"
        store.apply(p)
        store.expandedParents.remove("claude-code:parent")
        let rows = store.rows
        #expect(rows.map(\.id) == ["claude-code:parent", "claude-code:ask"])
        #expect(rows.first?.subtree == .working)
        #expect(rows.last?.last == true && rows.last?.divided == false)
    }

    /// A sub-chat never stands alone: a parent read long ago comes back with it, above it.
    @Test func aSubChatBringsItsParent() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        store.apply(AgentEvent(agent: "claude-code", session: "old", kind: .turnStart, ts: Date().addingTimeInterval(-7200), cwd: "/p"))
        store.apply(AgentEvent(agent: "claude-code", session: "old", kind: .turnEnd, ts: Date().addingTimeInterval(-7100), cwd: "/p"))
        store.markSeen(store.sessions["claude-code:old"]!)
        store.expandedParents.remove("claude-code:old")   // opened chats are kept across runs
        #expect(store.rows.isEmpty)   // read, and quiet for longer than read chats stay
        var child = AgentEvent(agent: "claude-code", session: "kid", kind: .turnStart, ts: Date(), cwd: "/p")
        child.parent = "old"
        store.apply(child)
        #expect(store.rows.map(\.session.key) == ["claude-code:old"])   // collapsed: the sub-chat is under it
        store.expandedParents.insert("claude-code:old")
        #expect(store.rows.map(\.session.key) == ["claude-code:old", "claude-code:kid"])
    }

    @Test func tasksAfterThePlanBeforeSubChats() {
        let rows = store(steps: 1, tasks: ["npm test", "npm run build"]).rows
        #expect(rows.map(\.id) == ["claude-code:parent", "claude-code:parent#plan0", "claude-code:parent#t0",
                                   "claude-code:parent#t1", "claude-code:side"])
        #expect(rows.map(\.divided) == [false, false, true, false, true])
    }

    @Test func noHairlineWithoutAGroupBefore() {
        let rows = store(steps: 0).rows
        #expect(rows.map(\.id) == ["claude-code:parent", "claude-code:side"])
        #expect(rows.allSatisfy { !$0.divided })                              // right under its chat: nothing to divide
    }
}
