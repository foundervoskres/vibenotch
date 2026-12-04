import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Events are shown whatever app is in front, even for the chat open there (it is read at once).
/// Only the open panel has no events: that is `NotchController.present`.
@MainActor
@Suite struct IslandRuleTests {
    let agent = "claude-code"

    func store() -> (SessionStore, () -> [Island]) {
        let s = SessionStore()
        s.runningAgents = [agent]
        var islands: [Island] = []
        s.onIsland = { islands.append($0) }
        return (s, { islands })
    }

    /// A quick answer with no tools: the prompt five seconds ago, the answer now.
    func quickTurn(_ store: SessionStore, _ session: String) {
        store.apply(AgentEvent(agent: agent, session: session, kind: .turnStart, ts: Date().addingTimeInterval(-5), cwd: "/p"))
        var end = AgentEvent(agent: agent, session: session, kind: .turnEnd, ts: Date(), cwd: "/p")
        end.message = "Done."
        store.apply(end)
    }

    @Test func otherChatOfTheAppInFrontGetsItsEvent() {
        let (store, islands) = store()
        store.demoOpen("\(agent):s2", agent: agent)
        store.frontAgents = [agent]
        quickTurn(store, "s1")
        #expect(islands().map(\.kind) == [.done])
    }

    /// The answer is in front of the user: no "done" event for it, and it is read.
    @Test func chatOnScreenGetsNoEventAndIsRead() {
        let (store, islands) = store()
        store.demoOpen("\(agent):s1", agent: agent)
        store.frontAgents = [agent]
        quickTurn(store, "s1")
        #expect(islands().isEmpty)
        let s = store.sessions["\(agent):s1"]!
        #expect(!store.isUnread(s))
        #expect(store.attention(s) == .read)
    }

    @Test func chatOpenInAppInBackgroundGetsItsEvent() {
        let (store, islands) = store()
        store.demoOpen("\(agent):s1", agent: agent)
        store.frontAgents = []
        quickTurn(store, "s1")
        #expect(islands().map(\.kind) == [.done])
        #expect(store.isUnread(store.sessions["\(agent):s1"]!))
    }
}
