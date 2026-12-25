import Foundation
import Observation
import VibeNotchKit

/// All chats VibeNotch knows about, and what is shown of them.
/// Rows and dots: SessionStore+Rows.swift. App state, registry, permissions: SessionStore+Apps.swift.
@MainActor
@Observable
final class SessionStore {
    var sessions: [String: AgentSession] = [:]

    /// Agents whose desktop app is running. Nothing about an agent is shown while its app is closed.
    var runningAgents: Set<String> = []
    /// Chats pinned inside the agents' own apps (session keys or host ids).
    var appPinned: Set<String> = []
    /// Claude's scheduled tasks (from the app's own list), and the key of each one's latest run.
    var scheduledTasks: [ScheduledTask] = []
    var latestRuns: [String: String] = [:]
    /// Sessions hidden by the user, with the time they were hidden; kept across restarts for a day.
    var hidden: [String: Date] = SessionStore.savedToday(Pref.hiddenChats) {
        didSet { UserDefaults.standard.set(hidden.mapValues { $0.timeIntervalSince1970 }, forKey: Pref.hiddenChats) }
    }

    /// Chats the user took off "Earlier", with the time: gone from there until something new happens in them.
    /// Kept across restarts for a day, as long as a chat stays there.
    var removed: [String: Date] = SessionStore.savedToday(Pref.removedChats) {
        didSet { UserDefaults.standard.set(removed.mapValues { $0.timeIntervalSince1970 }, forKey: Pref.removedChats) }
    }

    private static func savedToday(_ pref: String) -> [String: Date] {
        let raw = UserDefaults.standard.dictionary(forKey: pref) as? [String: Double] ?? [:]
        return raw.mapValues { Date(timeIntervalSince1970: $0) }.filter { Date().timeIntervalSince($0.value) < 24 * 3600 }
    }

    /// Chats the user keeps (in the list, or put back from "Earlier"), with the time: they stay in the list, read or not, until a new
    /// turn starts in them or they are hidden. Kept across restarts.
    var kept: [String: Date] = SessionStore.savedKept {
        didSet { UserDefaults.standard.set(kept.mapValues { $0.timeIntervalSince1970 }, forKey: Pref.keptChats) }
    }
    nonisolated static var savedKept: [String: Date] {
        (UserDefaults.standard.dictionary(forKey: Pref.keptChats) as? [String: Double] ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// An unread chat stays until it is read, for a day at most: an answer from last night is still
    /// there in the morning, a month-old thread never read in the app does not come back.
    let unreadLimit: TimeInterval = 24 * 3600
    /// Events older than this are history.
    @ObservationIgnored let startedAt = Date()
    /// A read chat stays this long after its last activity: half an hour unless set in the settings.
    var readLimit: TimeInterval {
        let v = UserDefaults.standard.double(forKey: Pref.readLimit)
        return v > 0 ? v : Self.defaultReadLimit
    }
    static let defaultReadLimit: TimeInterval = 1800
    /// The choices the settings offer.
    static let readLimits: [TimeInterval] = [900, 1800, 3600, 3 * 3600]

    /// After the panel's order changes it is held this long, so a busy list does not jump with every
    /// tool call; what each row says changes at once. The app sets it; 0 (tests, gallery): never held.
    @ObservationIgnored var orderHold: TimeInterval = 0
    /// The order last shown (chat key → position) and when it last changed.
    @ObservationIgnored var heldOrder: (index: [String: Int], at: Date) = ([:], .distantPast)
    @ObservationIgnored var orderRecheckDue = false
    /// Bumped when a held order runs out: the rows are sorted afresh.
    var orderTick = 0

    /// The latest state each agent's app reported, by session key (applied when the session appears too).
    @ObservationIgnored var appStates: [String: AppChatState] = [:]
    /// Sessions a chat in the agent's app has moved on from (`priorSessionIds`), by key: never shown.
    var replaced: Set<String> = []
    /// Grows when what Claude says of a scheduled run changes (how it ended, when it was opened): `appStates` is
    /// not observed, and the Scheduled rows must follow it at once.
    var runsChanged = 0
    /// Last answers of chats VibeNotch does not track (yet): used if the app later reports them unread.
    @ObservationIgnored var untrackedReplies: [String: String] = [:]

    /// The chat open in each agent's app: the app's own record (Claude: newest `lastFocusedAt`) or the chat
    /// last opened from the notch, whichever is newer. At most one per app. An app that keeps no record
    /// (Codex) has none: the notch cannot see chats opened inside it, so its own record would go stale.
    var openChat: [String: String] = [:]
    @ObservationIgnored var openFromApp: [String: (key: String, at: Date)] = [:]
    @ObservationIgnored var openFromNotch: [String: (key: String, at: Date)] = [:]
    /// Agents whose app is in front (highlight at full strength); others are dimmed.
    var frontAgents: Set<String> = [] {
        didSet { if frontAgents != oldValue { noteWatched() } }
    }

    /// The chat open in an app that is in front is being looked at right now.
    func noteWatched(at now: Date = Date()) {
        for agent in frontAgents {
            if agent == AgentInfo.deepseek {
                for s in sessions.values where s.agent == agent && s.watchedAt < now { s.watchedAt = now }
            }
            if let key = openChat[agent], let s = sessions[key], s.watchedAt < now { s.watchedAt = now }
        }
    }

    /// DeepSeek does not say which chat is open: with its app in front, any of them may be.
    func isWatched(_ s: AgentSession) -> Bool {
        frontAgents.contains(s.agent) && (openChat[s.agent] == s.key || s.agent == AgentInfo.deepseek)
    }

    func updateOpenChat(_ agent: String) {
        let a = openFromApp[agent], n = openFromNotch[agent]
        let key: String? = {
            switch (a, n) {
            case let (a?, n?): return a.at >= n.at ? a.key : n.key
            case let (a?, nil): return a.key
            default: return nil
            }
        }()
        if openChat[agent] != key { openChat[agent] = key; noteWatched() }
    }

    /// Parents whose sub-chats are shown. Collapsed by default; remembered across restarts.
    var expandedParents: Set<String> = Set(UserDefaults.standard.stringArray(forKey: Pref.expandedParents) ?? []) {
        didSet { UserDefaults.standard.set(Array(expandedParents), forKey: Pref.expandedParents) }
    }
    /// Last status Claude's registry reported per chat.
    @ObservationIgnored var registryStatus: [String: String] = [:]
    /// Order in which providers took a place in the collapsed notch.
    @ObservationIgnored var providerOrder: [String] = []

    /// Bumped once a minute so time-based filtering re-evaluates.
    var clock = Date()

    var onIsland: ((Island) -> Void)?
    /// A permission request stopped being answerable here (answered elsewhere, moved on): release its hook.
    var onReleasePermission: ((String) -> Void)?
    /// The user answered in the notch: (reply id, allow).
    var onAnswerPermission: ((String, Bool) -> Void)?
    /// A waiting chat moved on; its island can go.
    var onResolved: ((String) -> Void)?
    var onProcessToWatch: ((Int32, String) -> Void)?
    /// A background task appeared: find its process (session key, task).
    var onTaskStarted: ((String, RunningTask) -> Void)?

    // MARK: What is shown

    func isShown(_ agent: String) -> Bool { !AgentInfo.hasApp(agent) || runningAgents.contains(agent) }
    /// A chat is shown while its agent's app runs; a terminal session also without it. A session the app's
    /// chat has moved on from never: the chat is its new session.
    func isShown(_ s: AgentSession) -> Bool { (s.inTerminal || isShown(s.agent)) && !replaced.contains(s.key) }

    /// Pinned (starred) in the agent's own app: sorted first, with a pin.
    func isPinned(_ s: AgentSession) -> Bool {
        s.appStarred || appPinned.contains(s.key) || (s.hostId.map { appPinned.contains($0) } ?? false)
    }

    /// The states a chat can be in, as the user sees them. The order is what a group of chats
    /// shows: waiting > needs you > error > working > background > done — while anyone in it works, the group
    /// is not "done". `needsYou`: a scheduled run that is over, but stopped on something only the user can do;
    /// amber like a chat that waits, until it was opened.
    enum Attention: Int, Comparable {
        case waiting = 0, needsYou, error, working, background, done, read
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// Claude's sidebar list of unread chats (any chat whose turn ended off screen, marked unread), by `hostId`; nil until read
    /// or when it cannot be.
    var claudeUnreadIds: Set<String>? {
        didSet {
            guard claudeUnreadIds != oldValue else { return }
            let ids = claudeUnreadIds ?? []
            claudeListedAt = claudeListedAt.filter { ids.contains($0.key) }
            for id in ids where claudeListedAt[id] == nil { claudeListedAt[id] = Date() }
            applyAppStates(appStates.values.filter { $0.agent == AgentInfo.claude })
        }
    }
    /// When each chat on Claude's list was first seen there.
    @ObservationIgnored var claudeListedAt: [String: Date] = [:]

    /// On Claude's sidebar list and not opened since it got there. Chromium saves the list seconds late:
    /// a chat opened in Claude (its record says so at once) is read without waiting for the list.
    func onClaudeList(hostId: String?, focusedAt: Date?) -> Bool {
        guard let hostId, let listed = claudeListedAt[hostId] else { return false }
        return (focusedAt ?? .distantPast) <= listed
    }

    /// An answer that came while Claude had another chat open is unread at once: Claude says the same, but its
    /// list reaches the disk about a minute later. Until then this stands, unless the chat has been opened.
    private func isOffScreenAnswer(_ s: AgentSession) -> Bool {
        s.endedOffScreenAt > max(appStates[s.key]?.focusedAt ?? .distantPast, s.seenAt)
            && max(clock, Date()).timeIntervalSince(s.endedOffScreenAt) < 120
    }

    private func noteOffScreen(_ s: AgentSession, at ts: Date, replay: Bool) {
        guard !replay, s.agent == AgentInfo.claude, appStates[s.key] != nil, let open = openChat[s.agent], open != s.key else { return }
        s.endedOffScreenAt = max(s.endedOffScreenAt, ts)
    }

    /// Read / unread as the agent's app shows it: Codex's read receipts; Claude's sidebar list, or when it
    /// cannot be read, its chat record, answered after it was last opened. Claude records only
    /// the opening of a chat, not the time spent in it, so a chat open in an app that is in front is never
    /// unread by its record (nor an answer that arrived while it was so). Without an app record: the last
    /// answer against when the chat was seen.
    func isUnread(_ s: AgentSession) -> Bool {
        // Read first: what decides below is not observed, and this changes along with it, so the list and the
        // row follow at once.
        _ = s.appUnread
        if s.agent == AgentInfo.claude, onClaudeList(hostId: s.hostId, focusedAt: appStates[s.key]?.focusedAt) { return true }
        if isOffScreenAnswer(s) { return true }
        if s.agent == AgentInfo.codex, let u = s.appUnread { return u }
        if isWatched(s) { return false }
        let end = s.turnEndedAt ?? .distantPast
        if s.watchedAt >= end.addingTimeInterval(-1), s.turnEndedAt != nil { return false }
        if let u = s.appUnread { return u }
        return end > s.seenAt
    }

    func attention(_ s: AgentSession) -> Attention {
        switch s.status {
        case .waiting: return .waiting
        case .working: return .working
        case .background: return .background
        case .error: return isUnread(s) ? .error : .read
        // A turn that ended with a question is over like any other: the question only marks its row.
        // Read, with a timer set or work to wait for: in the background until it goes on, unless it asks
        // something: then the user is the one it waits for.
        case .idle: return isUnread(s) ? (s.needsYou != nil && s.scheduledTask != nil ? .needsYou : .done)
            : s.asksFor == nil && s.goesOn ? .background : .read
        }
    }

    /// The same rule for every chat, pinned or not (pinned ones only sort first):
    /// working or waiting — always; finished and unread — until read, at most `unreadLimit` (a day) after the
    /// last activity; read — for `readLimit`; archived in the app or hidden here — never (until new activity);
    /// kept by the user, or with a timer that will wake it — always.
    /// A sub-chat never stands without the chat it came from: while it is shown, so is that chat (and its
    /// own parent), however long ago that one was read — unless it was hidden or archived.
    var shown: [AgentSession] {
        let now = clock
        let own = sessions.values.filter { s in
            guard isShown(s), hidden[s.key] == nil, !s.archived else { return false }
            if s.status == .working || s.status == .waiting || s.status == .background || s.goesOn || kept[s.key] != nil { return true }
            if isOldRun(s) { return false }
            let quiet = now.timeIntervalSince(s.lastActivityAt)
            return quiet < (isUnread(s) ? unreadLimit : readLimit)
        }
        var keys = Set(own.map(\.key))
        var out = own
        for s in own {
            var parent = parentSession(of: s)
            while let p = parent, isShown(p), hidden[p.key] == nil, !p.archived, keys.insert(p.key).inserted {
                out.append(p)
                parent = parentSession(of: p)
            }
        }
        return out
    }

    /// Of a scheduled task's finished runs only the latest one is listed, here or in "Earlier"; the older ones
    /// are under the task in the Scheduled line.
    private func isOldRun(_ s: AgentSession) -> Bool {
        s.scheduledTask.flatMap { latestRuns[$0] }.map { $0 != s.key } ?? false
    }

    /// Chats of the last day that left the list — read and quiet, or hidden by the user, and not removed from here
    /// since — newest first, at most twenty top-level ones. A sub-chat stands under its chat when that one is here
    /// too, always open; otherwise on its own. Plain: they colour nothing and have no dot in the notch.
    var earlier: [Row] {
        let listed = Set(shown.map(\.key)), now = clock
        let list = sessions.values.filter { s in
            !listed.contains(s.key) && isShown(s) && !s.archived && !isOldRun(s)
                && now.timeIntervalSince(s.lastActivityAt) < unreadLimit
                && s.lastActivityAt > removed[s.key] ?? .distantPast
        }
        let keys = Set(list.map(\.key))
        var children: [String: [AgentSession]] = [:]
        var roots: [AgentSession] = []
        for s in list {
            if let p = parentSession(of: s), keys.contains(p.key) { children[p.key, default: []].append(s) } else { roots.append(s) }
        }
        // A group goes by its latest chat, so a chat whose sub-chat just finished is not buried.
        func latest(_ s: AgentSession, _ seen: Set<String>) -> Date {
            (children[s.key] ?? []).filter { !seen.contains($0.key) }
                .map { latest($0, seen.union([s.key])) }.reduce(s.lastActivityAt, max)
        }
        func newestFirst(_ l: [AgentSession]) -> [AgentSession] {
            l.map { ($0, latest($0, [])) }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        var out: [Row] = []
        var placed = Set<String>()
        func emit(_ s: AgentSession, _ depth: Int) {
            guard placed.insert(s.key).inserted else { return }
            out.append(Row(session: s, depth: depth))
            for c in newestFirst(children[s.key] ?? []) { emit(c, depth + 1) }
        }
        for r in newestFirst(roots).prefix(20) { emit(r, 0) }
        return Self.linked(out)
    }

    func session(_ key: String) -> AgentSession? { sessions[key] }

    /// The plan of a working chat, while it is live: set in this turn and with a step in progress.
    /// A finished plan or one from an earlier turn is not shown (the row reads as usual).
    func livePlan(_ s: AgentSession) -> AgentPlan? {
        guard s.status == .working, let p = s.plan, p.current != nil, let start = s.turnStartedAt,
              s.planAt >= start.addingTimeInterval(-1) else { return nil }
        return p
    }

    // MARK: Applying events

    func apply(_ events: [AgentEvent], replay: Bool = false, create: Bool = true) {
        for e in events { apply(e, replay: replay, create: create) }
    }

    /// `real: false` — bookkeeping from the session registry: updates status, never the activity time.
    func apply(_ e: AgentEvent, replay: Bool = false, create: Bool = true, real: Bool = true) {
        Stats.add("events")
        let ts = e.ts ?? Date()
        let key = "\(e.agent):\(e.session)"
        if e.kind == .sessionEnd {
            // A chat the app lists stays, with its answer: only its process is gone.
            if let s = sessions[key], appStates[key] == nil {
                if s.live { s.over = true } else { sessions[key] = nil }
            }
            return
        }
        if sessions[key] == nil, e.kind == .heartbeat { return }

        let s: AgentSession
        if let existing = sessions[key] {
            s = existing
        } else {
            // `create: false` (Claude transcripts): only chats the app itself lists, never its helper runs.
            guard create || appStates[key].map({ !$0.archived }) == true else {
                if e.kind == .turnEnd, let m = e.message, let line = ReplyText.firstLine(m) {
                    if untrackedReplies.count > 200 { untrackedReplies.removeAll() }
                    untrackedReplies[key] = line
                }
                return
            }
            s = AgentSession(agent: e.agent, sessionId: e.session, now: ts)
            sessions[key] = s
            if let st = appStates[key] { applyAppState(st, to: s) }
        }
        // Assign only real changes: every @Observable write invalidates the views that read it.
        if let cwd = e.cwd, !cwd.isEmpty, s.cwd != cwd { s.cwd = cwd }
        if let t = e.title, !t.isEmpty, s.title != t { s.title = t }
        if let pid = e.pid, s.pid != pid { s.pid = pid; onProcessToWatch?(pid, key) }
        if ts > s.lastEventAt.addingTimeInterval(1) { s.lastEventAt = ts }

        // Input taken from the queue is no activity yet: Claude also empties the queue when it closes a chat's
        // process. What the agent then does is.
        let isActivity: Bool
        switch e.kind {
        case .turnStart where e.queued: isActivity = false
        case .turnStart, .toolStart, .toolEnd, .permissionRequest, .inputRequest, .turnEnd, .turnError: isActivity = real
        default: isActivity = false
        }
        if isActivity {
            if ts > s.lastActivityAt.addingTimeInterval(1) { s.lastActivityAt = ts }
            // A hidden chat comes back by itself as soon as it does something new; the end of a turn is, if that
            // turn also began after it was hidden (its start came from the queue).
            let began = e.kind == .turnEnd ? (s.status == .working ? s.turnStartedAt : nil) : ts
            if e.kind != .toolEnd, let h = hidden[key], let began, began > h { hidden[key] = nil }
            // A kept one goes on as usual once a new turn starts in it.
            if e.kind != .toolEnd, let k = kept[key], let began, began > k { kept[key] = nil }
        }
        if let p = e.parent, s.parentId != p { s.parentId = p }
        if let u = e.plan {
            let plan = (s.plan ?? AgentPlan()).applying(u)
            if s.plan != plan { s.plan = plan }
            if ts > s.planAt { s.planAt = ts }
        }

        switch e.kind {
        case .sessionStart, .heartbeat, .sessionEnd: break
        case .turnStart: turnStarted(s, e, at: ts, replay: replay, real: real)
        case .toolStart: toolStarted(s, e, at: ts, replay: replay)
        case .toolEnd: toolEnded(s, e, at: ts, replay: replay, real: real)
        case .permissionRequest, .inputRequest: asked(s, e, at: ts, replay: replay)
        case .turnEnd: turnEnded(s, e, at: ts, replay: replay, real: real)
        case .taskEnd: if let t = e.task { taskEnded(s, id: t.id, replay: replay) }
        case .turnRecap: recapped(s, e)
        case .turnError: failed(s, e, at: ts, replay: replay)
        }
    }

    private func turnStarted(_ s: AgentSession, _ e: AgentEvent, at ts: Date, replay: Bool, real: Bool) {
        // Whose turn it is, Claude says only in its transcript; the other agents begin none by themselves.
        if real, !e.queued, e.typed || e.agent != AgentInfo.claude { userWrote(s, at: ts) }
        if e.typed, !replay { return }   // the prompt hook has started the turn
        // Queued input taken in while the chat works (or waits mid-turn) belongs to that turn; one older
        // than the last turn end, or than what the registry said since, is not a turn of now.
        if e.queued, s.status == .working || s.status == .waiting || ts < max(s.turnEndedAt ?? .distantPast, s.statusSince) { return }
        if s.tool != nil { s.tool = nil }
        if s.recap != nil { s.recap = nil }
        if s.lastReply != nil { s.lastReply = nil }   // the last turn's answer is not this one's
        // Woken by its timer (or the user wrote first): a turn of its own, timed from now.
        if s.wakeAt != nil { s.wakeAt = nil; s.wakeEvery = nil; if s.status == .background { s.turnStartedAt = ts } }
        if s.firstPrompt == nil, let m = e.message, !m.isEmpty { s.firstPrompt = m }
        if real, staysHeld(s) { return }
        setStatus(s, .working, at: ts, replay: replay)
    }

    /// The user wrote in the chat: what it asked is answered.
    private func userWrote(_ s: AgentSession, at ts: Date) {
        if s.ask != nil { s.ask = nil }
        s.announcedAsk = nil
        if ts > s.promptedAt { s.promptedAt = ts }
        // What Claude says of a later turn stands (history is read after its record).
        let said = appStates[s.key].flatMap { $0.outcome == nil ? nil : $0.turnEndedAt }
        if s.needsYou != nil, ts >= said ?? .distantPast { s.needsYou = nil }
        if ts > s.seenAt { s.seenAt = ts }
    }

    private func toolStarted(_ s: AgentSession, _ e: AgentEvent, at ts: Date, replay: Bool) {
        if let t = e.tool, s.tool != t.summary { s.tool = t.summary }
        if let t = e.tool { let c = Permission(tool: t.summary, name: t.name, detail: e.detail); if s.call != c { s.call = c } }
        // A tool record written just before a permission prompt must not hide the prompt, and one older
        // than the turn's end (read after the registry said "idle", e.g. a stopped turn) does not reopen it.
        if s.status == .working || (s.status != .waiting && ts > s.statusSince) { setStatus(s, .working, at: ts, replay: replay) }
        if let call = s.call, let name = e.tool?.name, HookAdapters.asksInItsApp(name), s.status == .working || s.status == .waiting {
            s.dialog = call
            watchDialog(s)
        }
    }

    /// Given before, the access comes at once; a call that goes on is a dialog that waits for the user.
    private func watchDialog(_ s: AgentSession) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak s] in
            if let self, let s { self.waitInItsApp(s) }
        }
    }

    func waitInItsApp(_ s: AgentSession, now: Date = Date()) {
        guard s.status == .working, let dialog = s.dialog else { return }
        s.permission = dialog
        setStatus(s, .waiting, at: now, replay: false)
    }

    private func toolEnded(_ s: AgentSession, _ e: AgentEvent, at ts: Date, replay: Bool, real: Bool) {
        if let t = e.task { taskStarted(s, t, at: ts, replay: replay) }
        if s.tool != nil { s.tool = nil }
        if let dialog = s.dialog, dialog.name == e.tool?.name { s.dialog = nil }
        if real, staysHeld(s) { return }
        // The app's dialog is still open: only its own call ends the wait, not another one next to it.
        if let dialog = s.dialog, s.status == .waiting, s.question == nil, s.permission?.replyId == nil {
            if s.permission != dialog { s.permission = dialog }
            return
        }
        // A tool record written before a question or a request answers nothing.
        if s.status == .waiting ? ts >= s.statusSince : s.status != .idle || ts > s.statusSince { setStatus(s, .working, at: ts, replay: replay) }
        if s.dialog != nil { watchDialog(s) }
    }

    /// A permission request, or a question for the user.
    private func asked(_ s: AgentSession, _ e: AgentEvent, at ts: Date, replay: Bool) {
        // The registry's word on the permission the app gives by itself: its dialog is seen by the call going on.
        if s.dialog != nil, s.status == .working, e.tool == nil, e.ask == nil { return }
        if let t = e.tool { s.tool = t.summary }
        s.message = e.message
        // A question asked mid-turn (AskUserQuestion): answered in the app, so no permission to hold.
        if let a = e.ask {
            let q = Question(text: a)
            if s.question != q { s.question = q }
        }
        // The generic notification that follows a question is not a permission request.
        if e.kind == .permissionRequest, !(s.question != nil && e.tool == nil && s.status == .waiting) {
            // A new request (another hook waiting): the old one's details do not carry over, so an answer
            // always goes to what is shown. The old one may still be open too: it is next.
            if let r = e.replyId, let old = s.permission, old.replyId != r {
                if old.replyId != nil { s.heldPermissions.append(old) }
                if old.replyId != nil || old == s.dialog { s.permission = nil }
            }
            // The later "permission_prompt" notification carries no detail: keep what the hook sent.
            var p = s.permission ?? Permission()
            if let t = e.tool?.summary { p.tool = t }
            if let n = e.tool?.name { p.name = n }
            if let d = e.detail { p.detail = d }
            if let r = e.replyId { p.replyId = r }
            if s.permission != p, p != Permission() { s.permission = p }
        }
        setStatus(s, .waiting, at: ts, replay: replay)
    }

    private func turnEnded(_ s: AgentSession, _ e: AgentEvent, at ts: Date, replay: Bool, real: Bool) {
        if s.tool != nil { s.tool = nil }
        if let line = e.message.flatMap(ReplyText.firstLine), s.lastReply != line { s.lastReply = line }
        // Without a question card of this turn (Codex, Claude Code): an answer whose last line asks something
        // asks the user all the same.
        if s.ask == nil || s.recap == nil, let q = e.message.flatMap(ReplyText.endingQuestion), s.ask != q { s.ask = q }
        if real, ts > (s.turnEndedAt ?? .distantPast) { s.turnEndedAt = ts }
        if isWatched(s) { s.watchedAt = max(s.watchedAt, ts, Date()) }
        if real { noteOffScreen(s, at: ts, replay: replay) }
        // History read at startup counts as seen (the fallback rule only marks new answers unread).
        if replay, ts > s.seenAt { s.seenAt = ts }
        if let list = e.tasks { reconcileTasks(s, list, at: ts) }
        if let w = e.wakeups { setWakeups(s, w) }
        let old = s.status
        if s.promptedAt > s.answeredAt {
            s.answeredAt = ts
            s.answered = true
        } else if old == .working, s.answered, s.answeredAt <= max(s.seenAt, s.watchedAt, appStates[s.key]?.focusedAt ?? .distantPast) {
            s.answered = false   // a turn the agent began by itself, its answer to the user read before
        }
        // Background work still running: the agent continues by itself, so this is not "done" yet.
        setStatus(s, waitsInBackground(s) ? .background : .idle, at: ts, replay: replay)
        // History read after the app already said "idle" (later than this end): its task had put the chat in the
        // background, its question takes it out.
        if replay, s.status == .background, !waitsInBackground(s) { setStatus(s, .idle, at: s.statusSince, replay: true) }
        // A turn whose start VibeNotch did not see (it began before launch, or the chat looked idle
        // or stuck waiting): its real end is still news. Within seconds of an end already announced,
        // it is that same end reported by another source.
        if real, old != .working, old != .background, s.status == .idle, ts > s.announcedEndAt.addingTimeInterval(15) {
            announceEnd(s, at: ts, replay: replay, duration: nil)
        }
    }

    private func recapped(_ s: AgentSession, _ e: AgentEvent) {
        if s.lastReply != nil { s.lastReply = nil }   // an earlier turn's: this one's answer follows its card
        let recap = e.message.flatMap(ReplyText.firstLine)
        if s.recap != recap { s.recap = recap }
        if s.ask != e.ask { s.ask = e.ask }
    }

    private func failed(_ s: AgentSession, _ e: AgentEvent, at ts: Date, replay: Bool) {
        s.tool = nil
        s.message = e.message
        // Read back from history, of the chat's last turn: the app's record or the registry already said "idle",
        // at a later time, which must not hide that it failed. What follows in the history still counts.
        if replay, s.status == .idle, ts > (s.turnEndedAt ?? .distantPast).addingTimeInterval(-5) {
            s.status = .error
            s.statusSince = ts
        }
        // The turn ended, in a failure: unread until seen, like any answer.
        if ts > (s.turnEndedAt ?? .distantPast) { s.turnEndedAt = ts }
        noteOffScreen(s, at: ts, replay: replay)
        setStatus(s, .error, at: ts, replay: replay)
    }

    func setStatus(_ s: AgentSession, _ new: SessionStatus, at ts: Date, replay: Bool) {
        let old = s.status
        guard old != new else { return }
        if ts < s.statusSince.addingTimeInterval(-1) { return }  // out-of-order event
        if old == .waiting {
            for id in (s.heldPermissions + [s.permission].compactMap { $0 }).compactMap(\.replyId) { onReleasePermission?(id) }
            s.heldPermissions = []
            s.permission = nil
            if s.question != nil { s.question = nil }
            onResolved?(s.key)
        }
        if new == .working, old == .idle || old == .error || s.turnStartedAt == nil { s.turnStartedAt = ts }
        if new == .idle, let start = s.turnStartedAt { s.lastTurnDuration = ts.timeIntervalSince(start) }
        // The turn is over, or another one begins: none of its dialogs is open.
        if ![.working, .waiting].contains(old) || ![.working, .waiting].contains(new) { s.dialog = nil }
        // Background work outlives the turn; a new turn keeps it, the end of the process clears it.
        s.status = new
        s.statusSince = ts
        guard !replay, Date().timeIntervalSince(ts) < 30, isShown(s), hidden[s.key] == nil else { return }
        // With the panel open, in its notch (and the row lights up).
        let show = { (i: Island) in self.onIsland?(i) }
        switch new {
        case .waiting:
            // The only automatic expansion: a sub-chat waiting for the user shows its request and buttons.
            var p = parentSession(of: s)
            var guardCount = 0
            while let parent = p, guardCount < 8 {
                if !expandedParents.contains(parent.key) { expandedParents.insert(parent.key) }
                p = parentSession(of: parent); guardCount += 1
            }
            if s.question != nil {
                show(Island(kind: .question, title: L.t("island.question"), subtitle: s.displayTitle,
                           sessionKey: s.key))
            } else {
                show(Island(kind: .permission, title: L.t("island.permission"), subtitle: s.displayTitle,
                           duration: s.permission?.replyId != nil ? 58 : 7, sessionKey: s.key))
            }
        case .idle where old == .working || old == .background:
            announceEnd(s, at: ts, replay: replay, duration: s.lastTurnDuration)
        case .error:
            show(Island(kind: .error, title: L.t("island.error"), subtitle: s.displayTitle, text: s.message, sessionKey: s.key))
        default:
            break
        }
    }

    /// The turn is over: "done" — any answer, however quick (the user may have gone elsewhere), but not for
    /// the chat the user is looking at right now (its answer is in front of them); the time only for long
    /// turns. A turn that ends by asking something is done too: the question is its text, like on its row.
    /// While its work still runs it only "answered": done comes when that is over.
    func announceEnd(_ s: AgentSession, at ts: Date, replay: Bool, duration: TimeInterval?) {
        guard !replay, Date().timeIntervalSince(ts) < 30, isShown(s), hidden[s.key] == nil else { return }
        let answer = s.answeredAt > s.announcedEndAt
        s.announcedEndAt = max(s.announcedEndAt, ts)
        // Woken by work that still runs, it asks the same as before, or its answer waits unread: said once.
        let ask = s.asksFor == nil ? nil : s.ask ?? ""
        let again = !answer && !s.waitedTasks.isEmpty && (ask == nil ? s.wakeAt == nil : ask == s.announcedAsk)
        s.announcedAsk = ask
        guard !again, !isWatched(s) else { return }
        let d = duration ?? 0
        onIsland?(Island(kind: .done, title: L.t(s.waitedTasks.isEmpty ? "island.done" : "island.answered") + (d >= 20 ? " · " + Fmt.duration(d) : ""),
                         subtitle: s.displayTitle, text: s.asksFor ?? s.lastReply ?? s.recap, sessionKey: s.key))
    }
}
