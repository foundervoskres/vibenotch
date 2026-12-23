import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Under a finished chat: the agent's answer as the user sees it in the chat; the recap only without one.
@MainActor
@Suite struct ReplyOverRecapTests {
    func turn(recap: String?, answer: String?) -> (SessionStore, [Island]) {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var islands: [Island] = []
        store.onIsland = { islands.append($0) }
        store.apply(AgentEvent(agent: "claude-code", session: "s1", kind: .turnStart, ts: Date().addingTimeInterval(-10), cwd: "/p"))
        if let recap {
            var r = AgentEvent(agent: "claude-code", session: "s1", kind: .turnRecap, ts: Date().addingTimeInterval(-2))
            r.message = recap
            store.apply(r)
        }
        var e = AgentEvent(agent: "claude-code", session: "s1", kind: .turnEnd, ts: Date())
        e.message = answer
        store.apply(e)
        return (store, islands)
    }

    func s(_ store: SessionStore) -> AgentSession { store.sessions["claude-code:s1"]! }

    @Test func answerWinsOverRecap() {
        let (store, islands) = turn(recap: "Updated the docs in English.", answer: "Обновил документацию.")
        #expect(islands.first?.text == "Обновил документацию.")
        #expect(islands.first?.subtitle == s(store).displayTitle)
        let s = store.sessions["claude-code:s1"]!
        #expect((s.lastReply ?? s.recap) == "Обновил документацию.")
    }

    @Test func recapWhenThereIsNoAnswer() {
        let (_, islands) = turn(recap: "Updated the docs.", answer: nil)
        #expect(islands.first?.text == "Updated the docs.")
    }

    /// Claude writes its last thoughts as a line of their own, marked as the end of the turn too: "done" comes
    /// with the answer, not before it.
    @Test func doneWaitsForTheAnswer() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var islands: [Island] = []
        store.onIsland = { islands.append($0) }
        store.apply(AgentEvent(agent: "claude-code", session: "s1", kind: .turnStart, ts: Date().addingTimeInterval(-10), cwd: "/p"))
        let src = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let at = Date().ISO8601Format()
        for block in [#"{"type":"thinking","thinking":"","signature":"x"}"#, #"{"type":"text","text":"Fixed."}"#] {
            let line = #"{"parentUuid":"a","type":"assistant","timestamp":"\#(at)","message":{"stop_reason":"end_turn","content":[\#(block)]}}"#
            store.apply(src.parse(Data(line.utf8), session: "s1"))
        }
        #expect(islands.map(\.text) == ["Fixed."])
    }

    @Test func lastTurnsAnswerDoesNotStay() {
        let (store, _) = turn(recap: nil, answer: "Old answer.")
        store.apply(AgentEvent(agent: "claude-code", session: "s1", kind: .turnStart, ts: Date(), cwd: "/p"))
        #expect(store.sessions["claude-code:s1"]?.lastReply == nil)
    }

    /// History read at startup, after the app said when the last turn ended: a question the user has written
    /// after (pasted text too) is answered; one the agent went on after by itself (a Monitor, a timer) is not.
    @Test(arguments: ["<pasted_content id=\\\"a1\\\">log</pasted_content>", nil] as [String?])
    func onlyTheUserAnswersAnOldQuestion(prompt: String?) {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        let iso = ISO8601DateFormatter()
        let t0 = Date().addingTimeInterval(-3600)
        func at(_ s: TimeInterval) -> String { iso.string(from: t0.addingTimeInterval(s)) }
        func answer(_ s: TimeInterval, _ text: String) -> String {
            #"{"parentUuid":"a","type":"assistant","timestamp":"\#(at(s))","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"\#(text)"}]}}"#
        }
        var st = AppChatState(agent: "claude-code", sessionId: "s1", title: "Chat")
        st.turnEndedAt = t0.addingTimeInterval(700)
        st.activityAt = st.turnEndedAt
        store.applyAppStates([st])
        var lines = [answer(100, "Here is the draft.\\nShall I send it?"),
                     #"{"type":"queue-operation","operation":"dequeue","timestamp":"\#(at(600))"}"#]
        if let prompt {
            lines.append(#"{"parentUuid":"b","type":"user","timestamp":"\#(at(600))","message":{"content":"\n\n\#(prompt)"}}"#)
        }
        lines.append(answer(700, "All sent."))
        let src = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        for l in lines { store.apply(src.parse(Data(l.utf8), session: "s1", cutoff: History.cutoff), replay: true, create: false) }
        #expect(s(store).ask == (prompt == nil ? "Shall I send it?" : nil))
        #expect(s(store).lastReply == "All sent.")
    }

    /// A question card of the same turn stays, also when the turn's start was missed and its end comes twice
    /// (hook and transcript).
    @Test func aCardOfTheSameTurnStays() {
        let (store, _) = turn(recap: nil, answer: "First answer. Go on?")
        var r = AgentEvent(agent: "claude-code", session: "s1", kind: .turnRecap, ts: Date().addingTimeInterval(20))
        r.ask = "Commit it?"
        store.apply(r)
        for dt in [21.0, 22.0] {
            var e = AgentEvent(agent: "claude-code", session: "s1", kind: .turnEnd, ts: Date().addingTimeInterval(dt))
            e.message = "Done, tests pass."
            store.apply(e)
        }
        #expect(s(store).ask == "Commit it?")
    }

    /// The chat's process exits a while after its answer: a chat Claude lists keeps its row and its answer.
    @Test func theAnswerOutlivesTheProcess() {
        let (store, _) = turn(recap: nil, answer: "All done here.")
        var st = AppChatState(agent: "claude-code", sessionId: "s1", title: "Chat")
        st.turnEndedAt = Date()
        st.activityAt = st.turnEndedAt
        store.applyAppStates([st])
        store.apply(AgentEvent(agent: "claude-code", session: "s1", kind: .sessionEnd, ts: Date()))
        st.unread = true   // the app writes its record again
        store.applyAppStates([st])
        #expect(store.sessions["claude-code:s1"]?.lastReply == "All done here.")
    }
}
