import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Turns no hook reports: a timer fires, a message or a finished task's notice comes in. Claude writes them
/// to the chat's input queue; taking one in starts a turn.
@MainActor
@Suite struct QueuedTurnTests {
    func store() -> (SessionStore, () -> [Island]) {
        let s = SessionStore()
        s.runningAgents = ["claude-code"]
        var islands: [Island] = []
        s.onIsland = { islands.append($0) }
        return (s, { islands })
    }

    func ev(_ kind: AgentEvent.Kind, _ ago: TimeInterval = 0, queued: Bool = false, in session: String = "s1") -> AgentEvent {
        var e = AgentEvent(agent: "claude-code", session: session, kind: kind, ts: Date().addingTimeInterval(-ago), cwd: "/p")
        e.queued = queued
        return e
    }

    /// A one-off timer due this minute, set a while ago.
    func dueNow(_ store: SessionStore, _ s: AgentSession) {
        let d = Calendar.current.dateComponents([.minute, .hour, .day, .month], from: Date())
        store.setWakeups(s, [.init(id: "w", schedule: "\(d.minute!) \(d.hour!) \(d.day!) \(d.month!) *")], now: Date().addingTimeInterval(-200))
    }

    @Test func timerWakeIsATurnOfItsOwn() {
        let (store, islands) = store()
        store.apply(ev(.turnStart, 300))
        store.apply(ev(.turnEnd, 200))
        let s = store.sessions["claude-code:s1"]!
        dueNow(store, s)
        #expect(s.status == .background)
        #expect(s.wakeAt != nil)
        let before = islands().count

        store.apply(ev(.turnStart, 1, queued: true))     // the timer's prompt taken from the queue
        #expect(s.status == .working)
        #expect(s.wakeAt == nil)                         // "wakes at …" goes once it woke
        store.apply(ev(.turnEnd))                        // its answer (no timers listed)
        #expect(s.status == .idle)
        #expect(islands().count == before + 1)
        #expect(islands().last?.kind == .done)
        #expect((s.lastTurnDuration ?? 999) < 5)             // timed from the wake, not the turn before
        #expect(abs((s.turnEndedAt ?? .distantPast).timeIntervalSinceNow) < 2)   // "now", not the last turn's time
    }

    @Test func queuedInputDuringATurnIsThatTurn() {
        let (store, _) = store()
        store.apply(ev(.turnStart, 20))
        let s = store.sessions["claude-code:s1"]!
        let started = s.turnStartedAt
        store.apply(ev(.turnStart, 5, queued: true))     // a message typed while it works
        #expect(s.status == .working)
        #expect(s.turnStartedAt == started)
    }

    @Test func queuedStartOfAnEarlierTurnIsIgnored() {
        let (store, _) = store()
        store.apply(ev(.turnStart, 20))
        store.apply(ev(.turnEnd, 5))
        let s = store.sessions["claude-code:s1"]!
        store.apply(ev(.turnStart, 10, queued: true))    // read late: before the end already seen
        #expect(s.status == .idle)
    }

    /// Claude empties the queue when it closes a chat's process: no activity. A hidden chat stays hidden and a
    /// chat does not rise, until the agent does something; an answer without any tool counts too.
    /// (What is hidden is kept in the defaults, which the tests share: a chat of its own.)
    @Test func takenFromTheQueueIsNoActivityUntilTheAgentActs() {
        let (store, _) = store()
        let id = "hidden-then-queued"
        store.apply(ev(.turnStart, 7300, in: id))
        store.apply(ev(.turnEnd, 7200, in: id))
        let s = store.sessions["claude-code:\(id)"]!
        let before = s.lastActivityAt
        store.hidden = [s.key: Date().addingTimeInterval(-60)]
        store.apply(ev(.turnStart, 10, queued: true, in: id))
        #expect(s.lastActivityAt == before)
        #expect(store.hidden[s.key] != nil)
        store.apply(ev(.turnEnd, 5, in: id))
        #expect(s.lastActivityAt > before)
        #expect(store.hidden[s.key] == nil)
    }

    /// Hidden while it works: the end of that turn does not bring it back.
    @Test func hiddenMidTurnStaysHiddenAtItsEnd() {
        let (store, _) = store()
        let id = "hidden-mid-turn"
        store.apply(ev(.turnStart, 100, in: id))
        store.hidden = ["claude-code:\(id)": Date().addingTimeInterval(-50)]
        store.apply(ev(.turnEnd, 5, in: id))
        #expect(store.hidden["claude-code:\(id)"] != nil)
        store.hidden = [:]
    }

    /// Read back at startup: the last lines say "working" or "a command runs", but the process is gone.
    @Test func aChatWithoutAProcessRunsNothing() {
        let (store, _) = store()
        var task = ev(.toolEnd, 5000)
        task.task = .init(id: "b1", description: "build", type: "shell")
        let live = SessionStore.RegistryEntry(pid: 4242, sessionId: "s2", hostId: "local_s2", status: "idle", updatedAt: Date().addingTimeInterval(-4000))
        store.applyRegistry([live], replay: true)
        for sid in ["s1", "s2"] {
            for e in [ev(.turnStart, 5100), task, ev(.turnEnd, 4900)] {
                var e = e
                e.session = sid
                store.apply(e, replay: true)
            }
        }
        #expect(store.sessions["claude-code:s1"]!.status == .background)
        store.applyRegistry([live], replay: true)
        #expect(store.sessions["claude-code:s1"]!.status == .idle)
        #expect(store.sessions["claude-code:s1"]!.tasks.isEmpty)
        #expect(store.sessions["claude-code:s2"]!.tasks.count == 1)   // its process lives
        // Heard from since the start, its registry entry not read yet: left alone.
        var ask = ev(.permissionRequest, -2, in: "s3")
        ask.replyId = "r"
        store.apply(ask)
        store.applyRegistry([live], replay: true)
        #expect(store.sessions["claude-code:s3"]!.status == .waiting)
        #expect(store.sessions["claude-code:s3"]!.permission?.replyId == "r")
    }
}

/// A chat waiting on AskUserQuestion reads as the question, whatever order the records arrive in.
@MainActor
@Suite struct QuestionRowTests {
    @Test func toolRecordWrittenBeforeTheQuestionDoesNotAnswerIt() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var start = AgentEvent(agent: "claude-code", session: "q", kind: .turnStart, ts: Date().addingTimeInterval(-10))
        start.cwd = "/p"
        store.apply(start)
        var ask = AgentEvent(agent: "claude-code", session: "q", kind: .inputRequest, ts: Date().addingTimeInterval(-2))
        ask.ask = "Which colour should the test use?"
        store.apply(ask)
        let s = store.sessions["claude-code:q"]!
        #expect(s.status == .waiting)

        // The transcript's result of an earlier tool, read after the question came.
        store.apply(AgentEvent(agent: "claude-code", session: "q", kind: .toolEnd, ts: Date().addingTimeInterval(-3)))
        #expect(s.status == .waiting)
        #expect(s.question?.text == "Which colour should the test use?")

        // The question answered: its own tool ends after it was asked.
        store.apply(AgentEvent(agent: "claude-code", session: "q", kind: .toolEnd, ts: Date()))
        #expect(s.question == nil)
        #expect(s.status == .working)
    }

    @Test func askUserQuestionIsSummarizedAsItsQuestion() {
        let input: [String: Any] = ["questions": [["question": "Which colour should the test use?"], ["question": "And the size?"]]]
        #expect(ToolSummary.summarize(tool: "AskUserQuestion", input: input, cwd: nil) == "Which colour should the test use?  +1")
        #expect(ToolSummary.summarize(tool: "AskUserQuestion", input: [:], cwd: nil) == "AskUserQuestion")
        let e = HookAdapters.claude(["hook_event_name": "PreToolUse", "session_id": "q", "tool_name": "AskUserQuestion", "tool_input": input])
        #expect(e?.kind == .inputRequest)
        #expect(e?.ask == "Which colour should the test use?  +1")
    }
}
