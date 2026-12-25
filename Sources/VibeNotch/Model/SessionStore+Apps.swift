import Foundation
import VibeNotchKit

/// What the agents' apps report (read-only), Claude's live session registry, permission answers,
/// the user's own actions and housekeeping.
extension SessionStore {
    // MARK: App state

    func applyAppStates(_ states: [AppChatState]) {
        var agents = Set<String>()
        for raw in states {
            let key = "\(raw.agent):\(raw.sessionId)"
            if raw.scheduledTaskId != nil, appStates[key] != raw { runsChanged += 1 }
            appStates[key] = raw
            // Only when there is something new: `replaced` is observed, and every write redraws the list.
            let prior = Set(raw.priorSessionIds.map { "\(raw.agent):\($0)" })
            if !prior.isSubset(of: replaced) { replaced.formUnion(prior) }
            // Claude shows a chat unread exactly when it is on its sidebar's list (it lists a chat whose turn
            // ends while it is not on screen, and one marked unread). The chat's record ("answered after it
            // was last opened") is used only when the list cannot be read: it misses an answer read live.
            var st = raw
            if st.agent == AgentInfo.claude, claudeUnreadIds != nil {
                st.unread = onClaudeList(hostId: st.hostId, focusedAt: st.focusedAt)
            }
            if let task = st.scheduledTaskId, latestRuns[task] != key,
               latestRuns[task].flatMap({ appStates[$0] }).map({ Self.runTime(st) > Self.runTime($0) }) ?? true {
                latestRuns[task] = key
            }
            if let s = sessions[key] { applyAppState(st, to: s) } else { addFromApp(st, key: key) }
            if let f = st.focusedAt, f > (openFromApp[st.agent]?.at ?? .distantPast) {
                openFromApp[st.agent] = (key, f)
                agents.insert(st.agent)
            }
        }
        agents.forEach(updateOpenChat)
    }

    func applyAppState(_ st: AppChatState, to s: AgentSession) {
        if s.appTitle != st.title { s.appTitle = st.title }
        if s.appUnread != st.unread { s.appUnread = st.unread }
        if s.archived != st.archived { s.archived = st.archived }
        let starred = st.starred ?? false
        if s.appStarred != starred { s.appStarred = starred }
        if s.firstPrompt == nil, let p = st.firstPrompt { s.firstPrompt = p }
        if s.hostId == nil, let h = st.hostId { s.hostId = h }
        if s.cwd == nil, let c = st.cwd { s.cwd = c }
        if s.scheduledTask != st.scheduledTaskId { s.scheduledTask = st.scheduledTaskId }
        applyOutcome(st, to: s)
        if s.parentHostId != st.parentHostId { s.parentHostId = st.parentHostId }
        // The app's own record of the last turn: a chat whose history VibeNotch did not read (started
        // earlier, VibeNotch restarted) still appears and leaves on time.
        if let e = st.turnEndedAt, e > (s.turnEndedAt ?? .distantPast), s.status != .working, s.status != .waiting {
            s.turnEndedAt = e
        }
        if let a = [st.turnEndedAt, st.activityAt].compactMap({ $0 }).max(), a > s.lastActivityAt.addingTimeInterval(1) {
            s.lastActivityAt = a
        }
    }

    /// What Claude says of how the last turn ended, unless the user has written since. Not said (yet: Claude
    /// clears it when a turn starts): what it said before stands, only the user can have done it.
    private func applyOutcome(_ st: AppChatState, to s: AgentSession) {
        guard let outcome = st.outcome, let ended = st.turnEndedAt, ended > s.promptedAt else { return }
        let needs = outcome.needsYou && !outcome.text.isEmpty ? outcome.text : nil
        guard s.needsYou != needs else { return }
        s.needsYou = needs
        // Its command still runs, but the chat waits for the user, not for the command.
        if s.status == .background, !waitsInBackground(s) { setStatus(s, .idle, at: max(ended, s.statusSince), replay: false) }
    }

    /// A chat the app lists that VibeNotch has not heard of (no hook event, no process, its history not
    /// read): a new chat or a copy nobody wrote in yet, one renamed, unarchived or started earlier.
    /// It is listed by the same rule as any other: unread until read, read for a while after its last activity,
    /// then under "Earlier". A subagent's thread is not the user's chat.
    private func addFromApp(_ st: AppChatState, key: String) {
        guard !st.archived, !st.subagent, let last = [st.turnEndedAt, st.activityAt].compactMap({ $0 }).max(),
              Date().timeIntervalSince(last) < unreadLimit || kept[key] != nil else { return }
        let s = AgentSession(agent: st.agent, sessionId: st.sessionId, now: last)
        s.cwd = st.cwd
        s.parentHostId = st.parentHostId
        s.lastActivityAt = last
        s.turnEndedAt = st.turnEndedAt
        s.lastReply = untrackedReplies.removeValue(forKey: key)
        applyAppState(st, to: s)
        sessions[key] = s
    }

    // MARK: Scheduled tasks (Claude desktop)

    /// When a run last did something: its newest run is the one shown.
    static func runTime(_ st: AppChatState) -> Date { st.activityAt ?? st.turnEndedAt ?? .distantPast }

    /// A task's latest run: its chat if VibeNotch tracks it, else what the app recorded about it.
    func latestRun(_ task: String) -> (key: String, session: AgentSession?, state: AppChatState?)? {
        guard let key = latestRuns[task] else { return nil }
        return (key, sessions[key], appStates[key])
    }

    /// Its latest run is going on right now (working, waiting or in the background).
    func isRunning(_ task: String) -> Bool {
        guard let s = latestRun(task)?.session else { return false }
        return s.status == .working || s.status == .waiting || s.status == .background
    }

    /// The tasks worth showing (`ScheduledTask.isShown`): running ones first, then by the next run.
    func shownTasks(now: Date = Date()) -> [ScheduledTask] {
        let tasks = scheduledTasks.filter { $0.isShown(now: now, running: isRunning($0.id)) }
        let key = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, (isRunning($0.id), $0.next(after: now))) })
        return tasks.sorted { a, b in
            let (ra, na) = key[a.id]!, (rb, nb) = key[b.id]!
            if ra != rb { return ra }
            switch (na, nb) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        }
    }

    /// A run of a scheduled task as its row shows it.
    struct ScheduledRun: Identifiable, Equatable {
        /// `waiting`: the run is going on and waits for the user (a permission, a question) right now.
        enum Result: Equatable { case running, waiting, done, needsYou, failed }
        let id: String   // the chat's key
        let result: Result
        let text: String
        /// Running: when it started; waiting: since when it waits (as its chat's row); otherwise when it ended.
        let at: Date?
    }

    /// A task's latest runs, newest first: running, or how it ended — Claude's own summary, or what VibeNotch
    /// saw (a failed turn, a question), or its last answer.
    func runs(of task: String, limit: Int = 5) -> [ScheduledRun] {
        _ = runsChanged
        return appStates.values.filter { $0.scheduledTaskId == task }
            .sorted { Self.runTime($0) > Self.runTime($1) }
            .prefix(limit)
            .map { st in
                let key = "\(st.agent):\(st.sessionId)"
                let s = sessions[key]
                let result: ScheduledRun.Result
                switch s?.status {
                case .working?, .background?: result = .running
                case .waiting?: result = .waiting
                case .error?: result = .failed
                default: result = st.outcome?.failed == true ? .failed : st.outcome?.needsYou == true ? .needsYou : .done
                }
                let said = [st.outcome?.text, s?.question?.text, s?.ask, s?.message, s?.lastReply, s?.recap, st.title]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? ""
                let live = result == .running || result == .waiting
                return ScheduledRun(id: key, result: result, text: result == .running ? "" : result == .waiting ? s.flatMap(Self.waitingFor) ?? said : said,
                                    at: result == .waiting ? s?.statusSince : live ? (s?.turnStartedAt ?? st.startedAt) : (st.turnEndedAt ?? st.activityAt))
            }
    }

    /// What a waiting chat waits for, in one line: the question, or the action it asks permission for ("Update scheduled task").
    static func waitingFor(_ s: AgentSession) -> String? {
        s.question?.text ?? s.request?.name.map { L.action($0) }
    }

    /// What the Scheduled line's dot says of a task: its last run failed, or stopped on something only the
    /// user can do, and has not been opened since. Opened, it is known: the list still shows how it ended.
    func lastRunNews(_ task: String) -> ScheduledRun.Result? {
        guard let run = runs(of: task, limit: 1).first, run.result == .failed || run.result == .needsYou || run.result == .waiting,
              isUnseen(run.id) else { return nil }
        return run.result
    }

    /// A run's chat is unread, by the same rule as any chat (one waiting right now always asks for a look).
    private func isUnseen(_ key: String) -> Bool {
        if let s = sessions[key] { return !s.archived && (s.status == .waiting || isUnread(s)) }
        guard let st = appStates[key], !st.archived else { return false }
        return claudeUnreadIds != nil ? onClaudeList(hostId: st.hostId, focusedAt: st.focusedAt) : st.unread == true
    }

    /// Opens a run in Claude, like a click on its row.
    func openRun(_ key: String) {
        if let s = sessions[key] { DeepLink.open(s); return }
        guard let st = appStates[key] else { return }
        let s = AgentSession(agent: st.agent, sessionId: st.sessionId, now: Date())
        s.hostId = st.hostId
        DeepLink.open(s)
    }

    /// Demo mode only: mark a chat as open in its app without touching its read state.
    func demoOpen(_ key: String, agent: String) {
        openFromApp[agent] = (key, Date())
        updateOpenChat(agent)
    }

    /// Opening a chat from the notch reads it (fallback rule) and makes it the app's open chat right away.
    func markSeen(_ s: AgentSession) {
        s.seenAt = Date()
        if hidden[s.key] != nil { hidden[s.key] = nil }   // the user went back to it
        openFromNotch[s.agent] = (s.key, Date())
        updateOpenChat(s.agent)
    }

    // MARK: Registry (Claude Code ~/.claude/sessions)

    struct RegistryEntry: Equatable {
        var pid: Int32
        var sessionId: String
        var hostId: String?
        var cwd: String?
        var name: String?
        var status: String?
        var updatedAt: Date
    }

    func applyRegistry(_ entries: [RegistryEntry], replay: Bool) {
        let agent = AgentInfo.claude
        var liveKeys = Set<String>()
        for r in entries {
            let key = "\(agent):\(r.sessionId)"
            liveKeys.insert(key)
            var e = AgentEvent(agent: agent, session: r.sessionId, kind: .heartbeat, ts: r.updatedAt, cwd: r.cwd)
            e.title = r.name
            e.pid = r.pid
            if sessions[key] == nil {
                apply(AgentEvent(agent: agent, session: r.sessionId, kind: .sessionStart, ts: r.updatedAt, cwd: r.cwd), replay: true, real: false)
            }
            if let s = sessions[key], let h = r.hostId, s.hostId != h { s.hostId = h }
            // Every chat of Claude desktop names its desktop chat; one that names none runs in a terminal.
            if let s = sessions[key], s.inTerminal != (r.hostId == nil) { s.inTerminal = r.hostId == nil }
            let prev = registryStatus[key]
            if let st = r.status, st != prev {
                registryStatus[key] = st
                switch st {
                case "busy", "working", "running": e.kind = .turnStart
                case "idle", "ready": e.kind = .turnEnd
                default:
                    if Self.waits(st) { e.kind = .inputRequest }
                }
                // From "waiting" back to "busy": the request was answered (in Claude's own dialog too), so the
                // chat works on and the notch lets its hook go. Any other "busy" while it waits or works says nothing new.
                if e.kind == .turnStart {
                    if prev.map(Self.waits) == true { e.kind = .toolEnd }
                    else if sessions[key]?.status == .waiting || sessions[key]?.status == .working { e.kind = .heartbeat }
                }
            }
            apply(e, replay: replay || prev == nil, real: false)
            if let s = sessions[key], !s.live { s.live = true }
        }
        for (key, s) in sessions where s.agent == agent && s.live && !liveKeys.contains(key) {
            ended(s)
            registryStatus[key] = nil
        }
        // History read back at startup: a chat without a process runs nothing, whatever its last lines say.
        // One heard from since VibeNotch started is live: its registry entry may still be on its way.
        if replay {
            for s in sessions.values where s.agent == agent && !s.live && s.lastEventAt < startedAt { ended(s) }
        }
    }

    /// The agent's process `pid` exited. Only the chat's current process ends it: Claude desktop starts a
    /// new process for a chat (a new turn, a changed mode) and the old one may exit after the new one is
    /// already working or waiting for a permission.
    func processExited(key: String, pid: Int32) {
        guard let s = sessions[key], s.pid == pid else { return }
        ended(s)
    }

    /// The chat's process is gone. The chat itself stays (an unread answer must still be seen), unless the user
    /// left it in a terminal: there is nothing to go back to. A turn that was running cannot go on.
    private func ended(_ s: AgentSession) {
        s.live = false
        if !s.tasks.isEmpty { s.tasks = [] }
        if s.wakeAt != nil { s.wakeAt = nil; s.wakeEvery = nil }   // its timers went with the process
        if s.status == .working || s.status == .waiting || s.status == .background { setStatus(s, .idle, at: Date(), replay: true) }
        if s.over, appStates[s.key] == nil { sessions[s.key] = nil }
    }

    // MARK: Permissions

    /// Only an explicit click calls this.
    func answer(_ s: AgentSession, allow: Bool) {
        guard let asked = s.permission, let id = asked.replyId else { return }
        let others = s.heldPermissions
        s.permission = nil
        s.heldPermissions = []
        onAnswerPermission?(id, allow)
        s.tool = nil
        setStatus(s, .working, at: Date(), replay: true)
        s.heldPermissions = others
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak s] in
            if let self, let s { self.checkAnswered(s, asked) }
        }
    }

    /// A second after an answer: Claude's registry still says the chat waits. Another request is open too
    /// (tools called at once): it is next. Or Claude did not take the answer (some tools must be allowed in
    /// the app itself): the chat still waits for the user, there.
    func checkAnswered(_ s: AgentSession, _ asked: Permission) {
        guard s.status == .working else { return }   // a new request is shown already, or the turn is over
        guard registryWaits(s) else { return releaseHeld(s) }
        s.permission = s.heldPermissions.popLast() ?? Permission(tool: asked.tool, name: asked.name, detail: asked.detail)
        setStatus(s, .waiting, at: Date(), replay: false)
    }

    /// A held request is over when Claude's registry says so (a moment later), not when some other hook comes:
    /// hooks run side by side, and tools called at once end one by one.
    func staysHeld(_ s: AgentSession) -> Bool {
        guard s.status == .waiting, let id = s.permission?.replyId else { return false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak s] in
            guard let self, let s, s.status == .waiting, s.permission?.replyId == id, !registryWaits(s) else { return }
            setStatus(s, .working, at: Date(), replay: true)
        }
        return true
    }

    func releaseHeld(_ s: AgentSession) {
        for id in s.heldPermissions.compactMap(\.replyId) { onReleasePermission?(id) }
        s.heldPermissions = []
    }

    /// Claude's registry says the chat waits for the user (it says so until nothing in the chat does).
    func registryWaits(_ s: AgentSession) -> Bool { registryStatus[s.key].map(Self.waits) ?? false }
    static func waits(_ registry: String) -> Bool { ["wait", "permission", "input"].contains { registry.contains($0) } }

    /// The hook stopped waiting (gave up, or was released): the request is now only answerable in the app,
    /// and its event, which can no longer be answered, goes (the next one in line shows).
    func permissionReleased(_ replyId: String) {
        for s in sessions.values {
            s.heldPermissions.removeAll { $0.replyId == replyId }
            if s.permission?.replyId == replyId { s.permission?.replyId = nil; onResolved?(s.key) }
        }
    }

    // MARK: User actions

    func hide(_ s: AgentSession) {
        hidden[s.key] = Date()
        unkeep(s)
    }

    /// To stay in the list, also back from "Earlier" (see `kept`).
    func keep(_ s: AgentSession) {
        if hidden[s.key] != nil { hidden[s.key] = nil }
        kept[s.key] = Date()
    }

    /// Takes a chat off "Earlier", with the sub-chats under it there. The chat itself stays in its app.
    func remove(_ s: AgentSession) {
        let rows = earlier
        guard let i = rows.firstIndex(where: { $0.session.key == s.key }) else { return }
        let under = rows[(i + 1)...].prefix { $0.depth > rows[i].depth }
        removed.merge(([rows[i]] + under).map { ($0.session.key, Date()) }) { $1 }
    }

    func unkeep(_ s: AgentSession) { if kept[s.key] != nil { kept[s.key] = nil } }

    // MARK: Housekeeping

    /// Re-evaluates time-based visibility and forgets chats that can no longer be shown. Called once a minute.
    func tick(now: Date = Date()) {
        clock = now
        expireWakeups(now: now)
        let keep = max(unreadLimit, readLimit) + 3600
        for (key, s) in sessions where !s.live && kept[key] == nil {
            let quiet = now.timeIntervalSince(max(s.lastEventAt, s.lastActivityAt))
            // A turn nobody reports on any more (app quit mid-turn) is not "working" forever. One waiting
            // for the user stays: nothing is written while it waits (Codex has no process to watch).
            let limit: TimeInterval = (s.status == .working || s.status == .background) ? 30 * 60 : keep
            if quiet > limit { sessions[key] = nil }
        }
        for (k, t) in hidden where now.timeIntervalSince(t) > 24 * 3600 { hidden[k] = nil }
        for (k, t) in removed where now.timeIntervalSince(t) > 24 * 3600 { removed[k] = nil }
        // Kept, then deleted in the app.
        for (k, t) in kept where sessions[k] == nil && now.timeIntervalSince(t) > 30 * 24 * 3600 { kept[k] = nil }
        // Opened parents of chats that are gone: nothing is kept for ever.
        let alive = expandedParents.filter { sessions[$0] != nil }
        if alive != expandedParents { expandedParents = alive }
    }
}
