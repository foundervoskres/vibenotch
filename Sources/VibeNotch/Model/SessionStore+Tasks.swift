import Foundation
import VibeNotchKit

/// Background work of a chat: commands run with `run_in_background`, background subagents, Monitors.
/// A chat whose turn ended while such work runs is "in the background", not done: the agent
/// continues by itself when the work ends. Servers (a task listening on a port) are not waited for.
extension SessionStore {
    /// How long a chat whose last task ended may take to wake up before it counts as done.
    static let wakeGrace: TimeInterval = 4

    /// `replay`: read back from history at startup — a chat whose turn is already over goes straight
    /// to "in the background" (and back to done when the history says the task ended), with no events.
    func taskStarted(_ s: AgentSession, _ t: AgentEvent.Task, at ts: Date, replay: Bool = false) {
        guard !s.finishedTasks.contains(t.id), !s.tasks.contains(where: { $0.id == t.id }) else { return }
        let task = RunningTask(id: t.id, description: t.description, type: t.type, startedAt: ts)
        s.tasks.append(task)
        onTaskStarted?(s.key, task)
        if replay, s.status == .idle { setStatus(s, .background, at: s.statusSince, replay: true) }
    }

    func taskEnded(_ s: AgentSession, id: String, replay: Bool = false) {
        s.finishedTasks.insert(id)
        guard s.tasks.contains(where: { $0.id == id }) else { return }
        s.tasks.removeAll { $0.id == id }
        if replay {
            if s.status == .background, !waitsInBackground(s) { setStatus(s, .idle, at: s.statusSince, replay: true) }
        } else {
            settle(s)
        }
    }

    func taskEnded(key: String, id: String) {
        if let s = sessions[key] { taskEnded(s, id: id) }
    }

    /// A command whose process is not among the agent's children: it is not running (ended long ago,
    /// or before the agent restarted). Removed quietly — nothing just finished.
    func dropTask(key: String, id: String) {
        if let s = sessions[key] { taskEnded(s, id: id, replay: true) }
    }

    /// The agent's own list at the end of a turn is the truth: tasks missing from it are over,
    /// tasks VibeNotch had not seen start are added.
    /// Monitors are left out of that list (see `HookAdapters`): theirs is their own end notice.
    func reconcileTasks(_ s: AgentSession, _ list: [AgentEvent.Task], at ts: Date) {
        let ids = Set(list.map(\.id))
        let judged = { (t: RunningTask) in t.type != "monitor" }
        for t in s.tasks where judged(t) && !ids.contains(t.id) { s.finishedTasks.insert(t.id) }
        let kept = s.tasks.filter { !judged($0) || ids.contains($0.id) }
        if kept != s.tasks { s.tasks = kept }
        for t in list { taskStarted(s, t, at: ts) }
    }

    func setTaskProcess(key: String, id: String, pid: Int32) {
        guard let s = sessions[key], let i = s.tasks.firstIndex(where: { $0.id == id }), s.tasks[i].pid != pid else { return }
        s.tasks[i].pid = pid
    }

    /// The task's processes listen on ports: it is a server, shown with the ports, not waited for.
    func setTaskPorts(key: String, id: String, ports: [Int]) {
        guard let s = sessions[key], let i = s.tasks.firstIndex(where: { $0.id == id }), s.tasks[i].ports != ports else { return }
        s.tasks[i].ports = ports
        settle(s)
    }

    /// Chats by the pids of their running task processes (labels for the ports a task listens on).
    var taskOwners: [Int32: (key: String, id: String, title: String)] {
        var out: [Int32: (key: String, id: String, title: String)] = [:]
        for s in sessions.values { for t in s.tasks { if let p = t.pid { out[p] = (s.key, t.id, s.displayTitle) } } }
        return out
    }

    /// Chats by the pids of their agent processes: whatever runs under one was started by that chat.
    var processOwners: [Int32: ProcessMonitor.Owner] {
        var out: [Int32: ProcessMonitor.Owner] = [:]
        for s in sessions.values where s.live {
            if let p = s.pid { out[p] = .init(key: s.key, title: s.displayTitle, agent: s.agent) }
        }
        return out
    }

    /// Nothing left to wait for: the agent normally wakes at once (and is "working" again);
    /// if it does not within a few seconds, the chat is done.
    func settle(_ s: AgentSession) {
        guard s.status == .background, !waitsInBackground(s) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.wakeGrace) { [weak self, weak s] in
            guard let self, let s else { return }
            self.finishIfQuiet(s)
        }
    }

    func finishIfQuiet(_ s: AgentSession, now: Date = Date()) {
        guard s.status == .background, !waitsInBackground(s, now: now) else { return }
        setStatus(s, .idle, at: now, replay: false)
    }

    // MARK: Wake-ups

    /// Background work to wait for, or a timer that will wake the chat (until a minute after it was due).
    func waitsInBackground(_ s: AgentSession, now: Date = Date()) -> Bool {
        !s.waitedTasks.isEmpty || (s.wakeAt.map { now.timeIntervalSince($0) < 60 } ?? false)
    }

    /// The agent's whole list of timers (from the end of its turn): the earliest next firing is kept.
    /// A "done" already shown for this turn (another source reported its end first) is taken back.
    func setWakeups(_ s: AgentSession, _ list: [AgentEvent.Wakeup], now: Date = Date()) {
        // A one-off timer names one moment; once past, its cron would fire again a year later: whatever
        // is more than a month away is such a leftover, not a wake-up.
        let next = list.compactMap { w in Cron(w.schedule).flatMap { c in c.next(after: now).map { ($0, c) } } }
            .filter { $0.0.timeIntervalSince(now) < 31 * 86400 }
            .min { $0.0 < $1.0 }
        let every = next.flatMap { $0.1.text }.map { $0.prefix(1).lowercased() + $0.dropFirst() }
        if s.wakeAt != next?.0 { s.wakeAt = next?.0 }
        if s.wakeEvery != every { s.wakeEvery = every }
        if next != nil, s.status == .idle {
            onResolved?(s.key)
            setStatus(s, .background, at: max(s.statusSince, now), replay: true)
        }
    }

    /// Called once a minute: a timer that was due over a minute ago and did not wake the chat is
    /// forgotten; with nothing else to wait for, the chat is done (quietly: nothing just happened).
    func expireWakeups(now: Date) {
        for s in sessions.values {
            guard let at = s.wakeAt, now.timeIntervalSince(at) >= 60 else { continue }
            s.wakeAt = nil
            s.wakeEvery = nil
            if s.status == .background, s.waitedTasks.isEmpty { setStatus(s, .idle, at: now, replay: true) }
        }
    }
}
