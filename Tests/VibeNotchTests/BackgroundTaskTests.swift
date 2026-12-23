import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// "In the background": the turn is over, background work still runs, the agent continues by itself.
@MainActor
@Suite struct BackgroundStatusTests {
    let agent = "claude-code"

    func store() -> (SessionStore, () -> [Island]) {
        let s = SessionStore()
        s.runningAgents = [agent]
        var islands: [Island] = []
        s.onIsland = { islands.append($0) }
        return (s, { islands })
    }

    func ev(_ kind: AgentEvent.Kind, _ t: TimeInterval, task: String? = nil, tasks: [String]? = nil) -> AgentEvent {
        var e = AgentEvent(agent: agent, session: "s1", kind: kind, ts: Date().addingTimeInterval(t - 100), cwd: "/p")
        if let task { e.task = .init(id: task, description: "Run tests", type: "shell") }
        if let tasks { e.tasks = tasks.map { .init(id: $0, description: "Run tests", type: "shell") } }
        return e
    }

    /// Starts a turn of 30 s that leaves task "t1" running and ends.
    func turnWithTask(_ store: SessionStore, tasks: [String]? = ["t1"]) -> AgentSession {
        store.apply(ev(.turnStart, 0))
        store.apply(ev(.toolStart, 1))
        store.apply(ev(.toolEnd, 2, task: "t1"))
        store.apply(ev(.turnEnd, 30, tasks: tasks))
        return store.sessions["\(agent):s1"]!
    }

    @Test func turnEndWithRunningTaskIsBackgroundNotDone() {
        let (store, islands) = store()
        let s = turnWithTask(store)
        #expect(s.status == .background)
        #expect(store.attention(s) == .background)
        #expect(s.waitedTasks.map(\.id) == ["t1"])
        #expect(islands().isEmpty)  // no "done" event while work goes on
        #expect(store.shown.contains { $0 === s })
    }

    /// The answer ends by asking the user something while a command still runs: done, with its question, and
    /// once read a read chat, not one that works by itself. It stays listed, and the command wakes it as usual.
    @Test func askingWhileATaskRunsIsDone() {
        let (store, islands) = store()
        store.apply(ev(.turnStart, 0))
        store.apply(ev(.toolEnd, 2, task: "t1"))
        var end = ev(.turnEnd, 90, tasks: ["t1"])
        end.message = "The browser does not answer.\n\nRestart it now?"
        store.apply(end)
        let s = store.sessions["\(agent):s1"]!
        #expect(store.attention(s) == .done)
        #expect(islands().map(\.text) == ["Restart it now?"])
        s.watchedAt = Date()
        #expect(store.attention(s) == .read)
        store.clock = Date().addingTimeInterval(5 * 3600)
        #expect(store.shown.contains { $0 === s })
        store.taskEnded(key: s.key, id: "t1")
        store.apply(ev(.toolStart, 95))
        #expect(s.status == .working && islands().count == 1)
    }

    /// The same read back at launch, after the app already said the chat is idle.
    @Test func askingWhileATaskRunsInHistory() {
        let (store, _) = store()
        store.apply(ev(.turnStart, 0), replay: true)
        let s = store.sessions["\(agent):s1"]!
        store.setStatus(s, .idle, at: Date(), replay: true)
        store.apply(ev(.toolEnd, 2, task: "t1"), replay: true)
        var end = ev(.turnEnd, 30)
        end.message = "Restart it now?"
        store.apply(end, replay: true)
        #expect(store.attention(s) == .read)
    }

    /// VibeNotch starts while a command runs that began far back in a big transcript (out of the end it reads):
    /// found by its id, and the chat, already over, is in the background with it.
    @Test func runningTaskBeforeTheHistoryWindowIsFound() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("task-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        func call(_ n: String) -> String {
            #"{"parentUuid":"1","message":{"content":[{"type":"tool_use","id":"toolu_\#(n)","name":"Bash","input":{"command":"sleep 9","description":"Wait \#(n)","run_in_background":true}}]},"type":"assistant","timestamp":"2026-01-01T10:00:00.000Z"}"#
        }
        func result(_ n: String) -> String {
            #"{"parentUuid":"2","type":"user","message":{"content":[{"tool_use_id":"toolu_\#(n)","type":"tool_result","content":"Running"}]},"timestamp":"2026-01-01T10:00:01.000Z","toolUseResult":{"backgroundTaskId":"\#(n)"}}"#
        }
        let blob = #"{"type":"api-request-blob","body":{"backgroundTaskId":"live","tool_use_id":"toolu_no"}}"#
        let filler = #"{"parentUuid":"x","type":"user","message":{"content":"\#(String(repeating: "a", count: 3000))"}}"#
        let text = ([call("over"), result("over"), call("live"), result("live"), blob] + Array(repeating: filler, count: 1000)).joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        let lines = ClaudeSource.taskLines(url.path, before: UInt64(text.utf8.count), ids: ["live"])
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == [call("live"), result("live")])

        // A subagent has no process: it still writes its own transcript.
        let dir = url.deletingPathExtension().appendingPathComponent("subagents")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url.deletingPathExtension()) }
        for (id, ago) in [("busy", 5.0), ("quiet", 3600)] {
            let f = dir.appendingPathComponent("agent-\(id).jsonl").path
            FileManager.default.createFile(atPath: f, contents: Data())
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: f)
        }
        #expect(ClaudeSource.activeSubagents(url.path) == ["busy"])

        let (store, islands) = store()
        store.apply(ev(.turnEnd, 30), replay: true)
        let source = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        store.apply(lines.flatMap { source.parse($0, session: "s1") }.filter { $0.task != nil }, replay: true)
        let s = store.sessions["\(agent):s1"]!
        #expect(s.tasks.map(\.description) == ["Wait live"])
        #expect(store.attention(s) == .background && islands().isEmpty)
    }

    @Test func taskEndsAndAgentDoesNotWakeIsDone() {
        let (store, islands) = store()
        let s = turnWithTask(store)
        store.taskEnded(key: s.key, id: "t1")
        #expect(s.status == .background)  // a moment to wake up first
        store.finishIfQuiet(s)
        #expect(s.status == .idle)
        #expect(islands().map(\.kind) == [.done])
    }

    @Test func taskEndsAndAgentWakesIsWorkingAgain() {
        let (store, islands) = store()
        let s = turnWithTask(store)
        store.taskEnded(key: s.key, id: "t1")
        store.apply(ev(.toolStart, 95))  // the agent picked up the result
        #expect(s.status == .working)
        store.finishIfQuiet(s)
        #expect(s.status == .working)
        store.apply(ev(.turnEnd, 99, tasks: []))
        #expect(s.status == .idle)
        #expect(islands().map(\.kind) == [.done])
    }

    @Test func agentListIsTheTruth() {
        let (store, _) = store()
        // The agent's list at the end of the turn says nothing runs any more.
        let s = turnWithTask(store, tasks: [])
        #expect(s.status == .idle)
        #expect(s.tasks.isEmpty)
        // A late, stale list never brings back a finished task.
        store.apply(ev(.turnEnd, 40, tasks: ["t1"]))
        #expect(s.tasks.isEmpty)
    }

    /// The Stop hook's list leaves monitors out: a Monitor the agent started stays until its own end.
    @Test func monitorOutlivesTheStopList() {
        let (store, islands) = store()
        store.apply(ev(.turnStart, 0))
        var started = ev(.toolEnd, 2)
        started.task = .init(id: "m1", description: "Bot errors", type: "monitor")
        store.apply(started)
        store.apply(ev(.turnEnd, 30, tasks: []))
        let s = store.sessions["\(agent):s1"]!
        #expect(s.status == .background)
        #expect(s.waitedTasks.map(\.id) == ["m1"])
        #expect(islands().isEmpty)
    }

    @Test func turnEndWithoutListKeepsKnownTasks() {
        let (store, _) = store()
        // Transcript / registry turn ends carry no list: tasks seen starting still count.
        let s = turnWithTask(store, tasks: nil)
        #expect(s.status == .background)
    }

    @Test func taskOnlyInAgentListIsAdded() {
        let (store, _) = store()
        store.apply(ev(.turnStart, 0))
        store.apply(ev(.turnEnd, 30, tasks: ["t9"]))
        let s = store.sessions["\(agent):s1"]!
        #expect(s.status == .background)
        #expect(s.tasks.map(\.id) == ["t9"])
    }

    @Test func serverIsNotWaitedFor() {
        let (store, _) = store()
        let s = turnWithTask(store)
        store.setTaskPorts(key: s.key, id: "t1", ports: [3000])
        #expect(s.waitedTasks.isEmpty)
        #expect(s.tasks.count == 1)  // still known: the ports tile labels it
        store.finishIfQuiet(s)
        #expect(s.status == .idle)
    }

    @Test func processGoneEndsEverything() {
        let (store, _) = store()
        let s = turnWithTask(store)
        s.live = true
        s.pid = 100
        store.processExited(key: s.key, pid: 100)
        #expect(s.tasks.isEmpty)
        #expect(s.status == .idle)
    }

    /// Its row spins while anything in it runs: its turn, or work it waits for — not a server.
    @Test func spinsWhileWorkRuns() {
        let (store, _) = store()
        store.apply(ev(.turnStart, 0))
        let s = store.sessions["\(agent):s1"]!
        #expect(s.isRunningWork)
        store.apply(ev(.toolEnd, 2, task: "t1"))
        store.apply(ev(.turnEnd, 30))
        #expect(s.status == .background)
        #expect(s.isRunningWork)
        store.setTaskPorts(key: s.key, id: "t1", ports: [3000])
        #expect(!s.isRunningWork)
        store.finishIfQuiet(s)
        #expect(!s.isRunningWork)
    }

    @Test func groupPriority() {
        // waiting > error > working > background > done
        #expect(SessionStore.Attention.working < .background)
        #expect(SessionStore.Attention.background < .done)
        #expect(SessionStore.dotStatus(.background) == .background)
    }

    @Test func tasksAreNestedUnderTheirChat() {
        let (store, _) = store()
        let s = turnWithTask(store)
        let rows = store.rows
        #expect(rows.count == 1)
        #expect(rows[0].hasChildren)
        store.toggleExpanded(s)
        defer { store.toggleExpanded(s) }
        #expect(store.rows.map { $0.task?.id } == [nil, "t1"])
        #expect(store.visible.count == 1)
        #expect(store.providerGroups.first?.dots.map(\.status) == [.background])
    }
}

/// The background line names the kinds of work that run, only those present, in proper plural forms.
@Suite struct BackgroundSummaryTests {
    @Test func english() {
        #expect(L.background(agents: 2, commands: 1, russian: false) == "In background · 2 subagents, 1 command")
        #expect(L.background(agents: 1, commands: 0, russian: false) == "In background · 1 subagent")
        #expect(L.background(agents: 0, commands: 3, russian: false) == "In background · 3 commands")
        #expect(L.background(agents: 0, commands: 0, russian: false) == "In background")
    }

    @Test func russian() {
        #expect(L.background(agents: 2, commands: 1, russian: true) == "В фоне · 2 субагента, 1 команда")
        #expect(L.background(agents: 5, commands: 0, russian: true) == "В фоне · 5 субагентов")
        #expect(L.background(agents: 21, commands: 0, russian: true) == "В фоне · 21 субагент")
        #expect(L.background(agents: 0, commands: 3, russian: true) == "В фоне · 3 команды")
        #expect(L.background(agents: 0, commands: 11, russian: true) == "В фоне · 11 команд")
    }
}

@Suite struct BackgroundHookTests {
    @Test func backgroundCommand() {
        let e = HookAdapters.claude(["session_id": "s", "hook_event_name": "PostToolUse", "tool_name": "Bash",
                                     "tool_input": ["command": "npm test", "description": "Run tests", "run_in_background": true],
                                     "tool_response": ["stdout": "", "backgroundTaskId": "bh7"]])
        #expect(e?.kind == .toolEnd)
        #expect(e?.task == .init(id: "bh7", description: "Run tests", type: "shell"))   // as Claude names it
        let bare = HookAdapters.claude(["session_id": "s", "hook_event_name": "PostToolUse", "tool_name": "Bash",
                                        "tool_input": ["command": "npm test", "run_in_background": true],
                                        "tool_response": ["stdout": "", "backgroundTaskId": "bh8"]])
        #expect(bare?.task?.description == "npm test")   // no description: the command
    }

    @Test func foregroundCommandHasNoTask() {
        let e = HookAdapters.claude(["session_id": "s", "hook_event_name": "PostToolUse", "tool_name": "Bash",
                                     "tool_input": ["command": "ls"], "tool_response": ["stdout": "a"]])
        #expect(e?.kind == .toolEnd)
        #expect(e?.task == nil)
    }

    @Test func backgroundSubagent() {
        let e = HookAdapters.claude(["session_id": "s", "hook_event_name": "PostToolUse", "tool_name": "Agent",
                                     "tool_input": ["description": "Review docs"],
                                     "tool_response": ["status": "async_launched", "agentId": "a1"]])
        #expect(e?.task == .init(id: "a1", description: "Review docs", type: "subagent"))
        let end = HookAdapters.claude(["session_id": "s", "hook_event_name": "SubagentStop", "agent_id": "a1"])
        #expect(end?.kind == .taskEnd)
        #expect(end?.task?.id == "a1")
    }

    @Test func subagentToolsAreNotTheParentWorking() {
        #expect(HookAdapters.claude(["session_id": "s", "hook_event_name": "PreToolUse", "tool_name": "Bash", "agent_id": "a1"]) == nil)
    }

    /// A Monitor the agent starts is work it waits for: it wakes on each event.
    @Test func monitorFromHook() {
        let e = HookAdapters.claude(["session_id": "s", "hook_event_name": "PostToolUse", "tool_name": "Monitor",
                                     "tool_input": ["command": "tail -F bot.log", "description": "Bot errors", "timeout_ms": 1800000],
                                     "tool_response": ["taskId": "m1", "timeoutMs": 1800000, "persistent": false]])
        #expect(e?.task == .init(id: "m1", description: "Bot errors", type: "monitor"))
    }

    @Test func stopListsRunningTasks() {
        let e = HookAdapters.claude(["session_id": "s", "hook_event_name": "Stop",
                                     "background_tasks": [["id": "t1", "type": "shell", "status": "running", "command": "sleep 120\necho"],
                                                          ["id": "t2", "type": "subagent", "status": "completed", "description": "x"],
                                                          ["id": "t3", "type": "monitor", "status": "running", "description": "live updates for artifact"]]])
        #expect(e?.kind == .turnEnd)
        #expect(e?.tasks == [.init(id: "t1", description: "sleep 120", type: "shell")])
        let old = HookAdapters.claude(["session_id": "s", "hook_event_name": "Stop"])
        #expect(old?.tasks == nil)
    }

    @Test func protocolRoundTrip() throws {
        var e = AgentEvent(agent: "x", session: "1", kind: .turnEnd, ts: Date(timeIntervalSince1970: 100), cwd: "/p")
        e.tasks = [.init(id: "t1", description: "Run tests", type: "shell")]
        e.task = .init(id: "t2", description: "", type: "subagent")
        let line = try #require(e.line())
        let j = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(AgentEvent(json: j) == e)
    }
}

/// A server started by a chat's background task is labelled with that chat in the ports tile.
@MainActor
@Suite struct ServerOwnerTests {
    @Test func listenerUnderATaskProcessBelongsToItsChat() {
        let me = getpid()
        let parent = getppid()
        let owners: PortScanner.Owners = [parent: (key: "claude-code:s1", id: "t1", title: "Checkout page")]
        #expect(PortScanner.owner(of: me, in: owners)?.title == "Checkout page")
        #expect(PortScanner.owner(of: me, in: [:]) == nil)
    }

    @Test func taskOwnersComeFromRunningTasks() {
        let store = SessionStore()
        var e = AgentEvent(agent: "claude-code", session: "s1", kind: .toolEnd, ts: Date(), cwd: "/p/web")
        e.task = .init(id: "t1", description: "npm run dev", type: "shell")
        store.apply(e)
        store.setTaskProcess(key: "claude-code:s1", id: "t1", pid: 4242)
        #expect(store.taskOwners[4242]?.id == "t1")
        #expect(store.taskOwners[4242]?.title == "web")
    }
}

/// After a restart, background tasks come back from the session's history.
@MainActor
@Suite struct BackgroundReplayTests {
    @Test func historyRestoresBackgroundQuietly() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var islands: [Island] = []
        store.onIsland = { islands.append($0) }
        let now = Date()
        // The registry says the chat is idle (its turn ended a minute ago)…
        store.apply(AgentEvent(agent: "claude-code", session: "s1", kind: .turnEnd, ts: now.addingTimeInterval(-60)), replay: true, real: false)
        let s = store.sessions["claude-code:s1"]!
        // …and its history has a background command started in that turn, not finished yet.
        var start = AgentEvent(agent: "claude-code", session: "s1", kind: .toolEnd, ts: now.addingTimeInterval(-90))
        start.task = .init(id: "t1", description: "Wait for deploy", type: "shell")
        store.apply(start, replay: true)
        #expect(s.status == .background)
        // A task that finished later in the same history is gone again.
        var end = AgentEvent(agent: "claude-code", session: "s1", kind: .taskEnd, ts: now.addingTimeInterval(-30))
        end.task = .init(id: "t1", description: "", type: "shell")
        store.apply(end, replay: true)
        #expect(s.status == .idle)
        #expect(islands.isEmpty)
    }

    @Test func taskWithoutProcessIsDroppedQuietly() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var islands: [Island] = []
        store.onIsland = { islands.append($0) }
        store.apply(AgentEvent(agent: "claude-code", session: "s1", kind: .turnEnd, ts: Date().addingTimeInterval(-60)), replay: true, real: false)
        var start = AgentEvent(agent: "claude-code", session: "s1", kind: .toolEnd, ts: Date().addingTimeInterval(-90))
        start.task = .init(id: "t1", description: "old", type: "shell")
        store.apply(start, replay: true)
        store.dropTask(key: "claude-code:s1", id: "t1")
        #expect(store.sessions["claude-code:s1"]?.status == .idle)
        #expect(islands.isEmpty)
    }

    /// The agent stops a task itself (mostly no notice follows), or one notice names everything cut off with
    /// the previous process.
    @Test func stoppedTasksEnd() {
        let src = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let stop = #"{"parentUuid":"a","type":"assistant","timestamp":"2026-12-02T12:20:49.000Z","message":{"content":[{"type":"tool_use","id":"toolu_s","name":"TaskStop","input":{"task_id":"m1"}}]}}"#
        #expect(src.parse(Data(stop.utf8), session: "s").compactMap { $0.kind == .taskEnd ? $0.task?.id : nil } == ["m1"])
        let cut = #"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-12-02T12:30:00.000Z","content":"<task-notification>\n<task-id>a</task-id>\n<task-id>b</task-id>\n<status>stopped</status>\n</task-notification>"}"#
        #expect(src.parse(Data(cut.utf8), session: "s").map { $0.task?.id } == ["a", "b"])
    }

    /// From the transcript: a Monitor starts with its tool call, runs through its events and ends with its own notice.
    @Test func monitorFromTranscript() {
        let src = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let call = #"{"parentUuid":"a","type":"assistant","timestamp":"2026-12-02T12:20:44.042Z","message":{"content":[{"type":"tool_use","id":"toolu_m","name":"Monitor","input":{"command":"tail -F bot.log","description":"Bot errors","timeout_ms":1800000}}]}}"#
        let result = #"{"parentUuid":"b","type":"user","timestamp":"2026-12-02T12:20:44.167Z","message":{"content":[{"tool_use_id":"toolu_m","type":"tool_result","content":"Monitor started"}]},"toolUseResult":{"taskId":"m1","timeoutMs":1800000,"persistent":false}}"#
        let event = #"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-12-02T12:30:00.000Z","content":"<task-notification>\n<task-id>m1</task-id>\n<summary>Monitor event: \"Bot errors\"</summary>\n<event>ERROR boom</event>\n</task-notification>"}"#
        let expiry = #"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-12-02T12:50:44.000Z","content":"<task-notification>\n<task-id>m1</task-id>\n<summary>Monitor event: \"Bot errors\"</summary>\n<event>[Monitor expired after 30m with 1 event delivered.]</event>\n</task-notification>"}"#
        _ = src.parse(Data(call.utf8), session: "s")
        #expect(src.parse(Data(result.utf8), session: "s").first?.task == .init(id: "m1", description: "Bot errors", type: "monitor"))
        #expect(src.parse(Data(event.utf8), session: "s").isEmpty)
        let end = src.parse(Data(expiry.utf8), session: "s")
        #expect(end.first?.kind == .taskEnd && end.first?.task?.id == "m1")
    }

    @Test func notificationTag() {
        let line = Data(#"{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\n<task-id>bh7f72c3v</task-id>\n<status>completed</status>"}"#.utf8)
        #expect(JSONLine.tagValue("task-id", in: line) == "bh7f72c3v")
        #expect(JSONLine.tagValue("status", in: line) == "completed")
        #expect(JSONLine.tagValue("summary", in: line) == nil)
    }
}

/// Questions of a chat: one a turn ends with (Claude desktop: on its card), one asked mid-turn.
@MainActor
@Suite struct QuestionTests {
    func setup() -> (SessionStore, AgentSession, () -> [Island]) {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var islands: [Island] = []
        store.onIsland = { islands.append($0) }
        let t0 = Date().addingTimeInterval(-40)
        store.apply(AgentEvent(agent: "claude-code", session: "q1", kind: .turnStart, ts: t0))
        return (store, store.sessions["claude-code:q1"]!, { islands })
    }

    func recap(_ ask: String?) -> AgentEvent {
        var e = AgentEvent(agent: "claude-code", session: "q1", kind: .turnRecap, ts: Date().addingTimeInterval(-5))
        e.message = "Settings now have one switch.\nMore below."
        e.ask = ask
        return e
    }

    /// A question at the end of the turn: the turn is done (unread, then read), the question stays to mark it.
    @Test func questionAtTheEndIsDone() {
        let (store, s, islands) = setup()
        store.apply(recap("Remove the Agents section?"))
        #expect(store.attention(s) == .working)  // the turn is still going
        store.apply(AgentEvent(agent: "claude-code", session: "q1", kind: .turnEnd, ts: Date().addingTimeInterval(-2)))
        #expect(store.attention(s) == .done)
        #expect(s.ask == "Remove the Agents section?")
        #expect(islands().map(\.kind) == [.done])  // done, with the question as its text
        #expect(islands().first?.text == "Remove the Agents section?")
        s.appUnread = false  // read in the app
        #expect(store.attention(s) == .read)
    }

    @Test func questionMidTurnWaitsUntilAnswered() {
        let (store, s, islands) = setup()
        var ask = AgentEvent(agent: "claude-code", session: "q1", kind: .inputRequest, ts: Date().addingTimeInterval(-3))
        ask.ask = "Which provider?"
        store.apply(ask)
        // The generic notification that follows must not turn it into a permission request.
        store.apply(AgentEvent(agent: "claude-code", session: "q1", kind: .permissionRequest, ts: Date().addingTimeInterval(-2)))
        #expect(store.attention(s) == .waiting)
        #expect(s.permission == nil)
        #expect(s.question?.text == "Which provider?")
        #expect(islands().map(\.kind) == [.question])
        store.apply(AgentEvent(agent: "claude-code", session: "q1", kind: .toolEnd, ts: Date().addingTimeInterval(-1)))
        #expect(s.question == nil)
        #expect(store.attention(s) == .working)
    }

    @Test func newTurnClearsTheQuestion() {
        let (store, s, _) = setup()
        store.apply(recap("Remove the Agents section?"))
        store.apply(AgentEvent(agent: "claude-code", session: "q1", kind: .turnEnd, ts: Date().addingTimeInterval(-2)))
        var prompt = AgentEvent(agent: "claude-code", session: "q1", kind: .turnStart, ts: Date())
        store.apply(prompt)    // the hook, at once
        prompt.typed = true
        store.apply(prompt)    // the transcript: the user's words
        #expect(s.ask == nil)
        #expect(store.attention(s) == .working)
    }

    @Test func recapWithoutQuestionIsDoneWithRecapLine() {
        let (store, s, _) = setup()
        store.apply(recap(nil))
        var end = AgentEvent(agent: "claude-code", session: "q1", kind: .turnEnd, ts: Date().addingTimeInterval(-2))
        end.message = "Closing words"
        store.apply(end)
        #expect(store.attention(s) == .done)
        #expect(s.recap == "Settings now have one switch.")
    }
}

/// Hook entries left behind after VibeNotch is removed must do nothing, silently.
@Suite struct HookCommandTests {
    func run(_ command: String, shell: String) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-c", command]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = output
        try p.run()
        input.fileHandleForWriting.write(Data(#"{"session_id":"s","hook_event_name":"Stop"}"#.utf8))
        try input.fileHandleForWriting.close()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    @Test func missingHelperIsSilent() throws {
        let cmd = HookInstaller.command(helper: "/tmp/gone dir/vibenotch-hook")
        for shell in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            let (code, out) = try run(cmd, shell: shell)
            #expect(code == 0)
            #expect(out.isEmpty)
        }
    }

    @Test func oldFormatIsReplaced() {
        let old = "'/x/vibenotch-hook' claude 2>/dev/null || true"
        var hooks: [String: Any] = [:]
        for e in HookInstaller.events {
            var h = HookInstaller.handler(event: e)
            h["command"] = old
            hooks[e] = [["hooks": [h]]]
        }
        #expect(HookInstaller.isOutdated(hooks: hooks))
        var current: [String: Any] = [:]
        for e in HookInstaller.events { current[e] = [["hooks": [HookInstaller.handler(event: e)]]] }
        #expect(!HookInstaller.isOutdated(hooks: current))
        // A duplicate of ours is outdated too (rewritten as one entry).
        current["Stop"] = [["hooks": [HookInstaller.handler(event: "Stop")]], ["hooks": [HookInstaller.handler(event: "Stop")]]]
        #expect(HookInstaller.isOutdated(hooks: current))
    }
}

/// Read back from the transcript (VibeNotch launched after the turn): a subagent Claude ran in the
/// background by itself, without `run_in_background`, is background work like one started with it.
@Suite struct BackgroundTranscriptTests {
    @Test func subagentLaunchedInTheBackgroundByItself() {
        let source = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let call = #"{"parentUuid":"p","type":"assistant","timestamp":"2026-12-02T05:03:08.000Z","message":{"content":[{"type":"tool_use","id":"t1","name":"Agent","input":{"description":"Review the docs","subagent_type":"general-purpose"}}]}}"#
        let result = #"{"parentUuid":"p","type":"user","timestamp":"2026-12-02T05:03:08.900Z","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"launched"}]},"toolUseResult":{"status":"async_launched","agentId":"a93b"}}"#
        _ = source.parse(Data(call.utf8), session: "s")
        let e = source.parse(Data(result.utf8), session: "s")
        #expect(e.first?.task == .init(id: "a93b", description: "Review the docs", type: "subagent"))
        // A subagent that ran to the end before answering is no background work.
        _ = source.parse(Data(call.replacingOccurrences(of: "t1", with: "t2").utf8), session: "s")
        let done = #"{"parentUuid":"p","type":"user","timestamp":"2026-12-02T05:03:09.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"t2","content":"report"}]},"toolUseResult":{"status":"completed"}}"#
        #expect(source.parse(Data(done.utf8), session: "s").first?.task == nil)
    }
}

/// Read back after a restart: a prompt the user typed starts a turn, so a question an earlier turn ended
/// with does not stay on the chat once the user answered and the agent went on.
@MainActor
@Suite struct HistoryTurnTests {
    func ts(_ minutesAgo: Double) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date().addingTimeInterval(-minutesAgo * 60))
    }

    @Test func aTypedPromptEndsAnEarlierQuestion() {
        let source = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let cutoff = History.cutoff
        let asked = #"{"parentUuid":"p","type":"assistant","timestamp":"\#(ts(30))","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Ready to send it. Shall I go on?"}]}}"#
        let typed = #"{"parentUuid":"p","type":"user","timestamp":"\#(ts(20))","message":{"role":"user","content":"yes, go on"}}"#
        let note = #"{"parentUuid":"p","type":"user","isMeta":true,"timestamp":"\#(ts(20))","message":{"role":"user","content":"<system-reminder>x</system-reminder>"}}"#
        let done = #"{"parentUuid":"p","type":"assistant","timestamp":"\#(ts(10))","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Sent."}]}}"#
        #expect(source.parse(Data(note.utf8), session: "h", cutoff: cutoff).isEmpty)
        let events = [asked, typed, done].flatMap { source.parse(Data($0.utf8), session: "h", cutoff: cutoff) }
        #expect(events.map(\.kind) == [.turnEnd, .turnStart, .turnEnd])
        let store = SessionStore()
        store.runningAgents = [AgentInfo.claude]
        for e in events { store.apply(e, replay: true) }
        #expect(store.sessions["\(AgentInfo.claude):h"]!.ask == nil)
    }

    @Test func aStoppedTurnStaysStopped() {
        let source = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let typed = #"{"parentUuid":"p","type":"user","timestamp":"\#(ts(20))","message":{"role":"user","content":"fix it"}}"#
        let stop = #"{"parentUuid":"p","type":"user","timestamp":"\#(ts(19))","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#
        let events = [typed, stop].flatMap { source.parse(Data($0.utf8), session: "h", cutoff: History.cutoff) }
        #expect(events.map(\.kind) == [.turnStart, .turnEnd])
        let store = SessionStore()
        store.runningAgents = [AgentInfo.claude]
        for e in events { store.apply(e, replay: true) }
        #expect(store.sessions["\(AgentInfo.claude):h"]?.status == .idle)
    }
}
