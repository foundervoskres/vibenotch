import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// The end of a turn is announced once, also when VibeNotch did not see the turn start
/// (restarted in the middle of it, or the chat looked idle or stuck waiting).
@MainActor
@Suite struct TurnEndTests {
    func store() -> (SessionStore, () -> [Island]) {
        let s = SessionStore()
        s.runningAgents = ["claude-code", "codex"]
        var islands: [Island] = []
        s.onIsland = { islands.append($0) }
        return (s, { islands })
    }

    func ev(_ agent: String, _ kind: AgentEvent.Kind, _ ago: TimeInterval) -> AgentEvent {
        AgentEvent(agent: agent, session: "s1", kind: kind, ts: Date().addingTimeInterval(-ago), cwd: "/p")
    }

    /// Launched mid-turn: the history read at startup ends with the previous turn, the running one shows
    /// no start (Codex: `task_started` before the part read). Its end is "done".
    @Test(arguments: ["claude-code", "codex"])
    func restartMidTurnThenEndIsDone(agent: String) {
        let (store, islands) = store()
        store.apply([ev(agent, .turnStart, 900), ev(agent, .turnEnd, 850)], replay: true)
        #expect(store.sessions["\(agent):s1"]?.status == .idle)
        store.apply(ev(agent, .turnEnd, 0))
        #expect(islands().map(\.kind) == [.done])
    }

    /// An answer that ends by asking something, for every provider, card or not: done like any answer,
    /// with the question kept to mark the row; the notice says it asks.
    @Test(arguments: ["claude-code", "codex"])
    func answerEndingInAQuestionIsDoneWithTheQuestion(agent: String) {
        let (store, islands) = store()
        store.apply(ev(agent, .turnStart, 60))
        var end = ev(agent, .turnEnd, 0)
        end.message = "- [x] Ran the tests\n\nWhich colour should the button be?"
        store.apply(end)
        let s = store.sessions["\(agent):s1"]!
        #expect(store.attention(s) == .done)
        #expect(s.question?.text == "Which colour should the button be?")
        // Done, like any finished turn; the question is the event's text.
        #expect(islands().map(\.kind) == [.done])
        #expect(islands().first?.text == "Which colour should the button be?")
    }

    /// Launched mid-turn, Claude's registry says "busy": working at once, and the end is "done".
    @Test func restartMidTurnWithRegistryBusy() {
        let (store, islands) = store()
        let busy = SessionStore.RegistryEntry(pid: 4242, sessionId: "s1", status: "busy", updatedAt: Date().addingTimeInterval(-40))
        store.applyRegistry([busy], replay: true)
        #expect(store.sessions["claude-code:s1"]?.status == .working)
        store.apply(ev("claude-code", .turnEnd, 0))
        #expect(islands().map(\.kind) == [.done])
    }

    /// A turn the user stopped: the registry says "idle" at once; the transcript's last tool records,
    /// read after it (launch reads the registry first), are older and do not make it work again.
    @Test func stoppedTurnStaysIdleWhenTheTranscriptComesLater() {
        let (store, _) = store()
        store.apply(ev("claude-code", .turnStart, 60), replay: true)
        let idle = SessionStore.RegistryEntry(pid: 4242, sessionId: "s1", status: "idle", updatedAt: Date())
        store.applyRegistry([idle], replay: true)
        store.apply([ev("claude-code", .toolStart, 1), ev("claude-code", .toolEnd, 0.5)], replay: true)
        #expect(store.sessions["claude-code:s1"]?.status == .idle)
    }

    /// The same end from the transcript, the Stop hook and the registry: one event.
    @Test func sameEndFromThreeSourcesIsOneEvent() {
        let (store, islands) = store()
        store.apply(ev("claude-code", .turnStart, 20))
        store.apply(ev("claude-code", .turnEnd, 1.2))   // transcript
        store.apply(ev("claude-code", .turnEnd, 0))     // Stop hook
        let idle = SessionStore.RegistryEntry(pid: 4242, sessionId: "s1", status: "idle", updatedAt: Date())
        store.applyRegistry([idle], replay: false)      // registry
        #expect(islands().map(\.kind) == [.done])
    }

    /// A chat stuck in "waiting" (its prompt answered in the app unseen) still gets its "done".
    @Test func endAfterStuckWaitingIsDone() {
        let (store, islands) = store()
        store.apply(ev("claude-code", .turnStart, 60))
        store.apply(ev("claude-code", .permissionRequest, 50))
        store.apply(ev("claude-code", .turnEnd, 0))
        #expect(islands().map(\.kind) == [.done])   // the 50-second-old request itself is not news
    }
}

/// Codex writes a failed turn as its end with an error and no answer: failed, not "done".
@Suite struct CodexTurnEndTests {
    @Test func aFailedTurnIsAnError() {
        let src = CodexSource(deliver: { _, _ in })
        let path = "/x/rollout-2026-12-02T23-46-17-01a2376f-0000-7000-8000-000000000001.jsonl"
        func end(_ rest: String) -> AgentEvent? {
            src.parseLine(Data(#"{"timestamp":"2026-12-02T15:46:20.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t",\#(rest)}}"#.utf8), path: path)?.first
        }
        let failed = end(#""last_agent_message":null,"error":{"message":"The model is not supported","codex_error_info":"model_not_found"}"#)
        #expect(failed?.kind == .turnError && failed?.message == "The model is not supported")
        let fine = end(#""last_agent_message":"All done.","error":null"#)
        #expect(fine?.kind == .turnEnd && fine?.message == "All done.")
    }
}
