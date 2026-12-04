import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Nothing VibeNotch remembers grows over time.
@MainActor
@Suite struct HousekeepingTests {
    @Test func openedParentsOfGoneChatsAreForgotten() {
        let store = SessionStore()
        store.apply(AgentEvent(agent: AgentInfo.codex, session: "p", kind: .turnStart, ts: Date(), cwd: "/p"))
        store.expandedParents = ["\(AgentInfo.codex):p", "\(AgentInfo.codex):gone"]
        store.tick()
        #expect(store.expandedParents == ["\(AgentInfo.codex):p"])
        store.expandedParents = []
    }

    /// Codex writes nothing while it waits for the user: a chat waiting an hour is still there; one that
    /// looks "working" with nothing written for half an hour (app quit mid-turn) is forgotten.
    @Test func aWaitingChatOutlastsTheStuckTurnLimit() {
        let store = SessionStore()
        let codex = AgentInfo.codex
        store.apply(AgentEvent(agent: codex, session: "w", kind: .turnStart, ts: Date(), cwd: "/p"))
        store.apply(AgentEvent(agent: codex, session: "w", kind: .inputRequest, ts: Date(), cwd: "/p"))
        store.apply(AgentEvent(agent: codex, session: "r", kind: .turnStart, ts: Date(), cwd: "/p"))
        store.tick(now: Date().addingTimeInterval(3600))
        #expect(store.sessions["\(codex):w"]?.status == .waiting)
        #expect(store.sessions["\(codex):r"] == nil)
    }

    /// How long a read chat stays is the settings' choice: half an hour by default, longer when set.
    @Test func readChatsHideAfterTheChosenTime() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        let start = Date().addingTimeInterval(-41 * 60)
        store.apply(AgentEvent(agent: "claude-code", session: "r", kind: .turnStart, ts: start, cwd: "/p"))
        store.apply(AgentEvent(agent: "claude-code", session: "r", kind: .turnEnd, ts: start.addingTimeInterval(60), cwd: "/p"))
        let s = store.sessions["claude-code:r"]!
        s.seenAt = Date()   // read
        defer { UserDefaults.standard.removeObject(forKey: Pref.readLimit) }
        UserDefaults.standard.removeObject(forKey: Pref.readLimit)
        store.tick()
        #expect(!store.shown.contains { $0 === s })   // 40 min quiet, past the default half hour
        UserDefaults.standard.set(3600.0, forKey: Pref.readLimit)
        store.tick()
        #expect(store.shown.contains { $0 === s })
    }
}
