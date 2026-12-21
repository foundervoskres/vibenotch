import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Chats come from the agent's app itself, not only from hook events.
@MainActor
@Suite struct AppSyncTests {
    let agent = "claude-code"

    func store() -> SessionStore {
        let s = SessionStore()
        s.runningAgents = [agent]
        return s
    }

    /// A `local_*.json` as Claude desktop writes it (times in ms).
    func file(_ sid: String, archived: Bool = false, activity: TimeInterval = -60, turnEdge: TimeInterval? = nil,
              focused: TimeInterval? = nil) -> Data {
        func ms(_ t: TimeInterval) -> Double { (Date().timeIntervalSince1970 + t) * 1000 }
        var j: [String: Any] = ["cliSessionId": sid, "sessionId": "local_\(sid)", "title": "Branding (fork)",
                                "cwd": "/p", "isArchived": archived, "createdAt": ms(activity), "lastActivityAt": ms(activity)]
        if let turnEdge { j["lastTurnEdgeAt"] = ms(turnEdge) }
        if let focused { j["lastFocusedAt"] = ms(focused) }
        return try! JSONSerialization.data(withJSONObject: j)
    }

    func state(_ data: Data) -> AppChatState { ClaudeChatStateSource.state(data)! }

    @Test func sessionFileWithoutHookEventsIsShown() {
        let store = store()
        // A copy made after VibeNotch started: read, nobody wrote in it, no hook event ever came.
        store.applyAppStates([state(file("s1", activity: -90, turnEdge: -600, focused: -30))])
        let s = store.sessions["\(agent):s1"]
        #expect(s != nil)
        #expect(s?.displayTitle == "Branding (fork)")
        #expect(s?.hostId == "local_s1")
        #expect(store.attention(s!) == .read)
        #expect(store.shown.contains { $0 === s })
    }

    /// A message cancelled and sent again: Claude moves the chat to a new session and lists the old one as
    /// prior. The old one, finished with its first title and no plan, is not a second chat, nor under Earlier.
    @Test func aChatMovedToANewSessionIsShownOnce() {
        let store = store()
        store.apply([AgentEvent(agent: agent, session: "old", kind: .turnStart, ts: Date().addingTimeInterval(-60)),
                     AgentEvent(agent: agent, session: "old", kind: .turnEnd, ts: Date().addingTimeInterval(-50))], replay: true)
        #expect(store.shown.contains { $0.sessionId == "old" })
        var j = try! JSONSerialization.jsonObject(with: file("new", turnEdge: -10)) as! [String: Any]
        j["priorCliSessionIds"] = ["old"]
        store.applyAppStates([state(try! JSONSerialization.data(withJSONObject: j))])
        #expect(store.shown.map(\.sessionId) == ["new"])
        #expect(!store.earlier.contains { $0.session.sessionId == "old" })
    }

    @Test func transcriptOfAChatTheAppListsIsRead() {
        let store = store()
        store.applyAppStates([state(file("s2"))])
        store.sessions["\(agent):s2"] = nil  // say the app state came first and the chat left meanwhile
        var e = AgentEvent(agent: agent, session: "s2", kind: .turnEnd, ts: Date())
        e.message = "Done."
        store.apply([e], replay: true, create: false)
        #expect(store.sessions["\(agent):s2"]?.lastReply == "Done.")
        // Claude's helper runs are not in the app: their transcripts make no chat.
        store.apply([AgentEvent(agent: agent, session: "helper", kind: .turnEnd, ts: Date())], replay: true, create: false)
        #expect(store.sessions["\(agent):helper"] == nil)
    }

    /// Read / unread is the app's own record: Claude — an answer after the chat was last focused is unread;
    /// Codex — its read receipt. VibeNotch's own fallback (`seenAt`) never overrides it.
    @Test func readStateIsTheAppsRecord() {
        let store = store()
        store.applyAppStates([state(file("u", activity: -60, turnEdge: -60, focused: -120)),
                              state(file("r", activity: -60, turnEdge: -60, focused: -30))])
        #expect(store.attention(store.sessions["\(agent):u"]!) == .done)
        #expect(store.attention(store.sessions["\(agent):r"]!) == .read)

        let codex = AgentInfo.codex
        store.runningAgents.insert(codex)
        store.apply(AgentEvent(agent: codex, session: "c", kind: .turnStart, ts: Date().addingTimeInterval(-20), cwd: "/p"))
        store.apply(AgentEvent(agent: codex, session: "c", kind: .turnEnd, ts: Date(), cwd: "/p"))
        let c = store.sessions["\(codex):c"]!
        store.applyAppStates([AppChatState(agent: codex, sessionId: "c", unread: false)])
        #expect(store.attention(c) == .read)
        store.applyAppStates([AppChatState(agent: codex, sessionId: "c", unread: true)])
        #expect(store.attention(c) == .done)
        #expect(store.providerGroups.flatMap(\.dots).contains { $0.key == c.key })
    }

    @Test func oldReadChatFromTheAppStaysAway() {
        let store = store()
        store.applyAppStates([state(file("s3", activity: -3 * 3600, turnEdge: -3 * 3600, focused: -60))])
        #expect(store.shown.isEmpty)
    }

    @Test func archivedInTheAppLeavesWithoutRestart() {
        let store = store()
        store.applyAppStates([state(file("s4"))])
        let s = store.sessions["\(agent):s4"]!
        #expect(store.shown.contains { $0 === s })
        store.applyAppStates([state(file("s4", archived: true))])
        #expect(!store.shown.contains { $0 === s })
        // Unarchived again: back.
        store.applyAppStates([state(file("s4"))])
        #expect(store.shown.contains { $0 === s })
        // An archived chat never appears in the first place.
        store.applyAppStates([state(file("s5", archived: true))])
        #expect(store.sessions["\(agent):s5"] == nil)
    }
}
