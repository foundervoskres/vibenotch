import Foundation
import VibeNotchKit

/// DeepSeek Harness: `~/.dsh/storages/session_projcache/sessions/<id>.json`, the app's own summary of each chat
/// (title, open turn, last answer, question, to-do list). The app replaces it at the end of a turn and at most
/// every 5 s while the chat works. Archived and pinned chats: `~/.dsh/storages/workspace.json`.
/// Not in there: permission requests (a chat waiting for one reads as working) and which chat is open.
final class DeepSeekSource {
    /// What VibeNotch needs of one chat's file.
    struct Snapshot: Equatable {
        var turn = 0
        /// The turn is going on.
        var open = false
        var startedAt: Date?
        /// The last answer, cut by the app to 120 characters.
        var reply: String?
        var firstPrompt: String?
        var title: String?
        var cwd: String?
        /// Asked mid-turn and not answered yet.
        var question: String?
        var plan: AgentPlan.Update?
    }

    private let queue = DispatchQueue(label: "vibenotch.deepseek", qos: .utility)
    private var watcher: FSEventWatcher?
    private var mtimes: [String: Date] = [:]
    private var known: [String: Snapshot] = [:]
    private var states: [String: AppChatState] = [:]
    private let deliver: ([AgentEvent], _ replay: Bool, [AppChatState]) -> Void

    static var storages: String { VibeNotchPaths.deepseekHome.appendingPathComponent("storages").path }
    private static var sessions: String { storages + "/session_projcache/sessions" }

    init(deliver: @escaping ([AgentEvent], _ replay: Bool, [AppChatState]) -> Void) { self.deliver = deliver }

    func start() { queue.async { [self] in scan(replay: true); watch() } }

    /// The panel opened: catch anything FSEvents did not report (only changed files are read).
    func refresh() { queue.async { [self] in scan(replay: false); watch() } }

    /// Nothing to watch until the app has run once.
    private func watch() {
        guard watcher == nil else { return }
        watcher = FSEventWatcher(paths: [Self.storages], latency: 0.5, queue: queue) { [weak self] _ in self?.scan(replay: false) }
    }

    private func scan(replay: Bool) {
        let fm = FileManager.default
        let lists = fm.contents(atPath: Self.storages + "/workspace.json").flatMap(JSONLine.object)?["global"] as? [String: Any]
        let archived = Set(lists?["archivedSessionIds"] as? [String] ?? []), pinned = Set(lists?["pinnedSessionIds"] as? [String] ?? [])
        let kept = SessionStore.savedKept, logs = replay ? Self.logTimes() : [:]
        var events: [AgentEvent] = []
        var now: [String: AppChatState] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: Self.sessions)) ?? [] where name.hasSuffix(".json") {
            let id = String(name.dropLast(5)), path = Self.sessions + "/" + name
            guard let mtime = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
            if mtimes[id] != mtime {
                mtimes[id] = mtime
                autoreleasepool {
                    guard let json = fm.contents(atPath: path).flatMap(JSONLine.object), let new = Self.snapshot(json) else { return }
                    let at = logs[id] ?? mtime
                    let recent = Date().timeIntervalSince(at) < 24 * 3600 || kept["\(AgentInfo.deepseek):\(id)"] != nil
                    if !replay || recent { events += Self.events(id, from: replay ? nil : known[id] ?? Snapshot(), to: new, at: at) }
                    known[id] = new
                }
            }
            guard let s = known[id] else { continue }
            now[id] = AppChatState(agent: AgentInfo.deepseek, sessionId: id, title: s.title, firstPrompt: s.firstPrompt,
                                   archived: archived.contains(id), starred: pinned.contains(id))
        }
        // Deleted in the app: gone here too.
        for (id, old) in states where now[id] == nil {
            var st = old
            st.archived = true
            now[id] = st
            known[id] = nil
            mtimes[id] = nil
        }
        let changed = now.values.filter { states[$0.sessionId] != $0 }
        states = now
        guard !events.isEmpty || !changed.isEmpty else { return }
        DispatchQueue.main.async { self.deliver(events, replay, changed) }
    }

    /// When each chat's own log last grew (`~/.dsh/sessions/<folder>/<id>/session.….jsonl…`). The app writes the
    /// summaries of old chats anew whenever it starts, so at launch their time says nothing.
    private static func logTimes() -> [String: Date] {
        let fm = FileManager.default, root = VibeNotchPaths.deepseekHome.appendingPathComponent("sessions").path
        func list(_ path: String) -> [String] { (try? fm.contentsOfDirectory(atPath: path)) ?? [] }
        var out: [String: Date] = [:]
        for folder in list(root) {
            for id in list("\(root)/\(folder)") {
                let dir = "\(root)/\(folder)/\(id)"
                out[id] = list(dir).filter { $0.contains(".jsonl") }
                    .compactMap { (try? fm.attributesOfItem(atPath: dir + "/" + $0))?[.modificationDate] as? Date }.max()
            }
        }
        return out
    }

    /// Nil: a format VibeNotch does not know, a chat nobody wrote in yet, or a subagent's.
    static func snapshot(_ json: [String: Any]) -> Snapshot? {
        guard let record = json["record"] as? [String: Any], let rows = record["rows"] as? [String: Any] else { return nil }
        func value(_ key: String) -> Any? { (rows[key] as? [String: Any])?["val"] }
        func object(_ key: String) -> [String: Any] { value(key) as? [String: Any] ?? [:] }
        func date(_ v: Any?) -> Date? { (v as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
        let boundary = object("turnBoundary")
        guard let turn = (boundary["lastTurn"] as? NSNumber)?.intValue, turn > 0, object("subagent")["identity"] == nil else { return nil }
        var s = Snapshot(turn: turn, open: boundary["openTurnStartSeq"] is NSNumber)
        s.startedAt = date(object("subagentTiming")["pendingTurnStart"]) ?? date(object("sessionListMetadata")["lastPromptAt"])
        func text(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let turns = object("turnOutline")["turns"] as? [[String: Any]] ?? []
        s.reply = text(turns.last?["response"])
        s.firstPrompt = text(turns.first?["prompt"])
        s.title = text(value("title"))
        s.cwd = text(value("workingDirectory")) ?? text((record["identity"] as? [String: Any])?["cwd"])
        let asked = (object("userQuestions")["questions"] as? [String: Any])?["active"] as? [[String: Any]] ?? []
        let open = asked.first { $0["state"] as? String == "open" }
        s.question = text((open?["questions"] as? [[String: Any]])?.first?["question"])
        s.plan = value("todos").flatMap { AgentPlan.update(tool: "TodoWrite", input: ["todos": $0]) }
        return s
    }

    /// What happened between two readings of a chat. `old` nil: read at launch, only where the chat stands now.
    static func events(_ id: String, from old: Snapshot?, to new: Snapshot, at mtime: Date) -> [AgentEvent] {
        func event(_ kind: AgentEvent.Kind, _ ts: Date) -> AgentEvent {
            AgentEvent(agent: AgentInfo.deepseek, session: id, kind: kind, ts: ts, cwd: new.cwd)
        }
        func ended(_ ts: Date, _ reply: String?) -> AgentEvent { var e = event(.turnEnd, ts); e.message = reply; return e }
        var out: [AgentEvent] = []
        let started = min(new.startedAt ?? mtime, mtime)
        if let old {
            let next = new.turn > old.turn
            if old.open, next || !new.open { out.append(ended(next ? started : mtime, next ? nil : new.reply)) }
            if next {
                out.append(event(.turnStart, started))
                if !new.open { out.append(ended(mtime, new.reply)) }
            }
        } else {
            // Left open by an app that quit mid-turn long ago: over.
            let live = new.open && Date().timeIntervalSince(mtime) < 30 * 60
            out.append(live ? event(.turnStart, started) : ended(mtime, new.reply))
            guard live else { return out }
        }
        guard new.open else { return out }
        let before = old?.turn == new.turn ? old : nil
        if let q = new.question, q != before?.question {
            var e = event(.inputRequest, mtime)
            e.ask = String(q.prefix(300))
            out.append(e)
        } else if new.question == nil, before?.question != nil {
            out.append(event(.toolEnd, mtime))
        }
        // It is alive; its list as it stands.
        var beat = event(.heartbeat, mtime)
        if new.plan != before?.plan { beat.plan = new.plan }
        out.append(beat)
        return out
    }
}
