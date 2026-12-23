import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Claude's scheduled tasks: names from SKILL.md, and of each task only its latest run.
@MainActor
@Suite struct ScheduledTaskTests {
    // The app's list: `scheduled-tasks.json` (made-up content).

    func file(_ json: String) -> [ScheduledTask]? { ScheduledTask.tasks(Data(json.utf8)) }

    @Test func readsTheAppsList() {
        let tasks = file("""
        {"scheduledTasks": [
          {"id": "nightly-sweep", "displayName": "Nightly sweep", "cronExpression": "0 2 * * *", "enabled": true,
           "lastRunAt": "2026-11-27T18:00:03.120Z", "createdAt": 1790000000000, "cwd": "/p", "somethingNew": [1, 2]},
          {"id": "launch_check", "displayName": "", "fireAt": 1795000000000, "enabled": false}
        ], "otherState": {}}
        """)
        #expect(tasks?.count == 2)
        #expect(tasks?[0].title == "Nightly sweep")
        #expect(tasks?[0].repeats == true && tasks?[0].cron != nil)
        #expect(tasks?[0].lastRunAt != nil)
        #expect(tasks?[1].title == "Launch check")                  // no name: the id, readable
        #expect(tasks?[1].fireAt == Date(timeIntervalSince1970: 1_795_000_000))
        #expect(tasks?[1].enabled == false)
    }

    @Test func brokenOrEmptyFileIsNoTasks() {
        #expect(file("not json") == nil)
        #expect(file("{}") == nil)                                  // an unknown shape: nothing shown
        #expect(file(#"{"scheduledTasks": []}"#)?.isEmpty == true)
        #expect(file(#"{"scheduledTasks": [{"displayName": "no id"}]}"#)?.isEmpty == true)
    }

    @Test func whichTasksAreShown() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let daily = ScheduledTask(id: "a", title: "A", repeats: true, cron: Cron("0 9 * * *"), enabled: true)
        #expect(daily.isShown(now: now, running: false))
        var off = daily; off.enabled = false
        #expect(!off.isShown(now: now, running: false))
        #expect(off.isShown(now: now, running: true))             // running now: always shown
        let soon = ScheduledTask(id: "b", title: "B", fireAt: now.addingTimeInterval(3600), enabled: true)
        #expect(soon.isShown(now: now, running: false))
        var done = soon; done.fireAt = now.addingTimeInterval(-3600)
        #expect(!done.isShown(now: now, running: false))          // a one-off that has fired
        var offSoon = soon; offSoon.enabled = false
        #expect(!offSoon.isShown(now: now, running: false))
    }

    func run(_ sid: String, task: String, ago: TimeInterval) -> AppChatState {
        var st = AppChatState(agent: "claude-code", sessionId: sid, title: "Run \(sid)")
        st.unread = true
        st.turnEndedAt = Date().addingTimeInterval(-ago)
        st.activityAt = Date().addingTimeInterval(-ago)
        st.hostId = "local_\(sid)"
        st.scheduledTaskId = task
        return st
    }

    @Test func latestRunWinsInAnyOrder() {
        for order in [["old", "new"], ["new", "old"]] {
            let store = SessionStore()
            store.runningAgents = ["claude-code"]
            let states = ["old": run("old", task: "sweep", ago: 600), "new": run("new", task: "sweep", ago: 60)]
            for k in order { store.applyAppStates([states[k]!]) }
            #expect(store.latestRuns["sweep"] == "claude-code:new")
        }
    }

    @Test func onlyTheLatestRunIsListed() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        store.applyAppStates([run("old", task: "sweep", ago: 600), run("new", task: "sweep", ago: 60),
                              run("other", task: "audit", ago: 300)])
        let listed = Set(store.shown.map(\.key))
        #expect(listed == ["claude-code:new", "claude-code:other"])
        #expect(store.sessions["claude-code:new"]?.scheduledTask == "sweep")
    }

    /// An older run that is not over, or that the user kept, is not dropped when the task runs again.
    @Test func anOlderRunThatWaitsOrIsKeptStays() {
        let store = SessionStore()
        defer { store.kept = [:] }
        store.runningAgents = ["claude-code"]
        store.applyAppStates([run("waits", task: "sweep", ago: 900), run("kept", task: "sweep", ago: 600)])
        store.apply(AgentEvent(agent: "claude-code", session: "waits", kind: .turnStart, ts: Date()))
        store.apply(AgentEvent(agent: "claude-code", session: "waits", kind: .permissionRequest, ts: Date()))
        store.keep(store.sessions["claude-code:kept"]!)
        store.applyAppStates([run("new", task: "sweep", ago: 60)])
        #expect(store.latestRuns["sweep"] == "claude-code:new")
        #expect(store.sessions["claude-code:waits"]?.status == .waiting)
        #expect(Set(store.shown.map(\.key)) == ["claude-code:waits", "claude-code:kept", "claude-code:new"])
    }

    /// A task's dot means its last run failed, nothing else: a run that went fine has none.
    @Test func onlyAFailedRunIsMarked() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        store.applyAppStates([run("ok", task: "sweep", ago: 60)])
        #expect(store.sessions["claude-code:ok"]?.status == .idle)
        #expect(store.lastRunNews("sweep") == nil)
        #expect(store.lastRunNews("never-ran") == nil)
        var e = AgentEvent(agent: "claude-code", session: "ok", kind: .turnError, ts: Date())
        e.message = "Tests failed"
        store.apply(e)
        #expect(store.lastRunNews("sweep") == .failed)
        // Opened: it is known, the dot goes out; the list still says it failed.
        var opened = run("ok", task: "sweep", ago: 60)
        opened.unread = false   // Claude records the opening
        store.applyAppStates([opened])
        #expect(store.lastRunNews("sweep") == nil)
        #expect(store.runs(of: "sweep").first?.result == .failed)
    }

    /// A run VibeNotch does not track (an older one) goes by Claude's own unread list, and when it was opened.
    @Test func aRunThatNeedsYouIsMarkedUntilOpened() {
        let store = SessionStore()
        var st = run("r", task: "sweep", ago: 3 * 86400)   // too old to be a row of its own
        st.hostId = "local_r"
        st.outcome = RunOutcome(needsYou: true, text: "Sign in again")
        store.claudeUnreadIds = ["local_r"]
        store.applyAppStates([st])
        #expect(store.sessions["claude-code:r"] == nil)
        #expect(store.lastRunNews("sweep") == .needsYou)
        st.focusedAt = Date().addingTimeInterval(1)
        store.applyAppStates([st])
        #expect(store.lastRunNews("sweep") == nil)
        #expect(store.runs(of: "sweep").first?.result == .needsYou)
    }
}

/// A task's runs, newest first, each with how it ended: Claude's own summary, or what VibeNotch saw.
@MainActor
@Suite struct ScheduledRunTests {
    @Test func outcomeFromClaudesSummary() {
        let done = RunOutcome(["status_category": "completed", "status_detail": "Report written", "needs_action": ""])
        #expect(done == RunOutcome(text: "Report written"))
        let blocked = RunOutcome(["status_category": "blocked", "status_detail": "Docs unsent", "needs_action": "Upload the docs"])
        #expect(blocked?.needsYou == true && blocked?.failed == false)
        #expect(RunOutcome(["status_category": "failed", "status_detail": "Crashed"])?.failed == true)
        #expect(RunOutcome(nil) == nil)
    }

    @Test func runsNewestFirstWithHowTheyEnded() {
        let store = SessionStore()
        let now = Date()
        func run(_ id: String, hoursAgo: Double, _ outcome: RunOutcome?) {
            var st = AppChatState(agent: "claude-code", sessionId: id, title: "Nightly")
            st.scheduledTaskId = "nightly"
            st.turnEndedAt = now.addingTimeInterval(-hoursAgo * 3600)
            st.outcome = outcome
            store.appStates["claude-code:\(id)"] = st
        }
        run("a", hoursAgo: 48, RunOutcome(text: "All green"))
        run("b", hoursAgo: 24, RunOutcome(needsYou: true, text: "Needs your OK"))
        run("c", hoursAgo: 1, nil)
        store.apply(AgentEvent(agent: "claude-code", session: "c", kind: .turnStart, ts: now, cwd: "/p"))   // running now
        let runs = store.runs(of: "nightly")
        #expect(runs.map(\.id) == ["claude-code:c", "claude-code:b", "claude-code:a"])
        #expect(runs.map(\.result) == [.running, .needsYou, .done])
        #expect(runs[2].text == "All green")
        #expect(store.runs(of: "nightly", limit: 2).count == 2)
        // The turn fails: the run failed, and so did the task's last run.
        store.apply(AgentEvent(agent: "claude-code", session: "c", kind: .turnError, ts: now.addingTimeInterval(5), cwd: "/p"))
        #expect(store.runs(of: "nightly").first?.result == .failed)
        #expect(store.lastRunNews("nightly") == .failed)
    }

    /// A run that waits for you right now says what for (the action, not its arguments), timed as its chat's row.
    @Test func aWaitingRunSaysWhatItWaitsFor() {
        let store = SessionStore()
        let start = Date().addingTimeInterval(-600)
        var st = AppChatState(agent: "claude-code", sessionId: "w", title: "Nightly")
        st.scheduledTaskId = "nightly"
        store.appStates["claude-code:w"] = st
        store.apply(AgentEvent(agent: "claude-code", session: "w", kind: .turnStart, ts: start, cwd: "/p"))
        var p = AgentEvent(agent: "claude-code", session: "w", kind: .permissionRequest, ts: start.addingTimeInterval(5), cwd: "/p")
        p.tool = .init(name: "mcp__scheduled-tasks__update_scheduled_task", summary: "x")
        p.detail = "enabled: false"
        store.apply(p)
        let run = store.runs(of: "nightly").first
        #expect(run?.result == .waiting)
        #expect(run?.text == L.action("mcp__scheduled-tasks__update_scheduled_task"))
        #expect(run?.at == start.addingTimeInterval(5))   // since it waits
        #expect(store.lastRunNews("nightly") == .waiting)
    }

    /// In the chat list too, a run that needs you is amber until opened, and then says why in grey; a summary
    /// of an earlier answer says nothing of this one.
    @Test func aRunThatNeedsYouIsAmberInTheListUntilOpened() {
        func record(about: String, focused: Double = 0) -> AppChatState {
            let ms = Date().addingTimeInterval(-60).timeIntervalSince1970 * 1000
            return ClaudeChatStateSource.state(Data("""
            {"cliSessionId":"r","sessionId":"local_r","title":"Report","scheduledTaskId":"report","createdAt":\(ms),"lastActivityAt":\(ms),
             "lastTurnEdgeAt":\(ms),"lastFocusedAt":\(focused),"lastAssistantUuid":"u2",
             "postTurnSummary":{"status_category":"blocked","status_detail":"store asks to sign in","needs_action":"Sign in to the store","summarizes_uuid":"\(about)"}}
            """.utf8))!
        }
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        store.applyAppStates([record(about: "u1")])
        let s = store.sessions["claude-code:r"]!
        #expect(store.attention(s) == .done)
        store.applyAppStates([record(about: "u2")])
        #expect(store.attention(s) == .needsYou)
        #expect(s.needsYou == "Sign in to the store")
        #expect(store.providerGroups.first?.dots.first?.status == .waiting)
        store.applyAppStates([record(about: "u2", focused: Date().timeIntervalSince1970 * 1000)])
        #expect(store.attention(s) == .read)
        #expect(s.needsYou == "Sign in to the store")
    }

    /// The agent itself failed (no login, the API down): still red after VibeNotch restarts, unless a later
    /// turn went fine.
    @Test(arguments: [false, true]) func aFailedTurnIsReadBack(thenFine: Bool) {
        let iso = ISO8601DateFormatter()
        func at(_ ago: TimeInterval) -> Date { Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - ago).rounded()) }
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        var st = AppChatState(agent: "claude-code", sessionId: "f", title: "Report")
        st.scheduledTaskId = "report"
        st.turnEndedAt = at(thenFine ? 60 : 599)
        st.activityAt = at(30)
        st.unread = true
        store.applyAppStates([st])
        var lines = [#"{"parentUuid":"a","type":"assistant","isApiErrorMessage":true,"timestamp":"\#(iso.string(from: at(600)))","message":{"stop_reason":"stop_sequence","content":[{"type":"text","text":"Failed to authenticate"}]}}"#]
        if thenFine {
            lines.append(#"{"parentUuid":"b","type":"user","timestamp":"\#(iso.string(from: at(100)))","message":{"content":"try again"}}"#)
            lines.append(#"{"parentUuid":"c","type":"assistant","timestamp":"\#(iso.string(from: at(60)))","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"All good."}]}}"#)
        }
        let src = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        for l in lines { store.apply(src.parse(Data(l.utf8), session: "f", cutoff: History.cutoff), replay: true, create: false) }
        #expect(store.attention(store.sessions["claude-code:f"]!) == (thenFine ? .done : .error))
        #expect(store.runs(of: "report").first?.result == (thenFine ? .done : .failed))
    }
}
