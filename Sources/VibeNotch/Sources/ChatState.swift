import CoreServices
import Foundation
import VibeNotchKit
import SQLite3

/// What the agent's own app knows about a chat: title, read / unread, archived, starred.
/// The app is the source of truth; VibeNotch only reads it (never writes).
struct AppChatState: Equatable {
    var agent: String
    var sessionId: String
    var title: String?
    var firstPrompt: String?
    /// nil when the app does not say (then the fallback rule applies).
    var unread: Bool?
    var archived = false
    var starred: Bool?
    /// When the user last selected this chat in the app (Claude only).
    var focusedAt: Date?
    /// Claude only: enough to show a finished, unread chat whose process has already exited
    /// (or that finished while VibeNotch was not running).
    var hostId: String?
    var parentHostId: String?
    /// Claude only: the chat's earlier sessions (`priorCliSessionIds`). Claude moves a chat to a new session,
    /// e.g. when a message is cancelled and sent again; the old one is not a chat of its own.
    var priorSessionIds: [String] = []
    var cwd: String?
    var turnEndedAt: Date?
    /// Last activity the app recorded (Claude: the last turn's edge; Codex: the last prompt). A floor for
    /// the chat's last activity when VibeNotch has not read its history.
    var activityAt: Date?
    /// Claude only: the scheduled task this chat is a run of.
    var scheduledTaskId: String?
    /// A scheduled run: when it started.
    var startedAt: Date? = nil
    /// Claude only: what it wrote about how the last turn ended.
    var outcome: RunOutcome? = nil
    /// Codex only: a thread an agent started for itself.
    var subagent = false
}

/// How a chat's last turn (a scheduled run) ended, in Claude's own summary of it (`postTurnSummary`).
struct RunOutcome: Equatable {
    /// It stopped on something only the user can do (`blocked`, or an action asked of them).
    var needsYou = false
    var failed = false
    /// One line: what the user has to do, when it needs them; else what came of it.
    var text = ""

    init(needsYou: Bool = false, failed: Bool = false, text: String = "") {
        self.needsYou = needsYou; self.failed = failed; self.text = text
    }

    init?(_ summary: [String: Any]?) {
        guard let summary else { return nil }
        let category = (summary["status_category"] as? String ?? "").lowercased()
        let action = (summary["needs_action"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        failed = category.contains("fail") || category.contains("error")
        needsYou = !failed && (category == "blocked" || category.contains("need") || !action.isEmpty)
        text = String((needsYou && !action.isEmpty ? action : summary["status_detail"] as? String ?? "").prefix(200))
    }
}

/// Claude desktop: `~/Library/Application Support/Claude/claude-code-sessions/*/*/local_*.json`.
/// Unread: on the sidebar's list, else `lastTurnEdgeAt > lastFocusedAt`. Watched with FSEvents; only changed files are read.
/// The scheduled tasks (`*/*/scheduled-tasks.json`) come from the same folders and the same watch.
final class ClaudeChatStateSource {
    private let queue = DispatchQueue(label: "vibenotch.claude-state", qos: .utility)
    private var watcher: FSEventWatcher?
    private let deliver: ([AppChatState]) -> Void
    private var mtimes: [String: Date] = [:]
    /// The scheduled tasks, all accounts together.
    var deliverTasks: (([ScheduledTask]) -> Void)?
    private var tasksByFile: [String: [ScheduledTask]] = [:]
    /// The app's own unread list (every chat whose turn ended while it was not on screen, and chats
    /// marked unread): what its sidebar shows. Nil when it cannot be read.
    var deliverUnread: ((Set<String>?) -> Void)?
    private var unreadWatcher: FSEventWatcher?
    private let unreadStore = LevelDBValue(dir: ClaudeChatStateSource.localStorage, keySuffix: "epitaxy-unread-v1")
    private var unreadIds: Set<String>??

    static var root: String {
        VibeNotchPaths.home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions").path
    }
    /// The app's Local Storage (LevelDB), where its sidebar keeps the unread chats.
    static var localStorage: String {
        VibeNotchPaths.home.appendingPathComponent("Library/Application Support/Claude/Local Storage/leveldb").path
    }

    init(deliver: @escaping ([AppChatState]) -> Void) { self.deliver = deliver }

    func start() {
        queue.async { [self] in
            readUnread()
            unreadWatcher = FSEventWatcher(paths: [Self.localStorage], latency: 1, queue: queue) { [weak self] _ in self?.readUnread() }
            scanAll()
            watcher = FSEventWatcher(paths: [Self.root], latency: 0.5, queue: queue) { [weak self] batch in
                let paths = batch.map(\.path)
                let files = Set(paths.filter { $0.hasSuffix(".json") && ($0 as NSString).lastPathComponent.hasPrefix("local_") })
                self?.read(Array(files))
                let taskFiles = Set(paths.filter { $0.hasSuffix("/scheduled-tasks.json") })
                if !taskFiles.isEmpty { self?.readTasks(Array(taskFiles)) }
            }
        }
    }

    /// The panel opened: catch anything FSEvents did not report (only changed files are read).
    func refresh() { queue.async { [self] in readUnread(); scanAll() } }

    /// The sidebar's unread list: `{"state":{"unreadIds":["local_…"], "explicitUnreadIds":[…]}}`.
    /// The ids are the chats' `sessionId` (our `hostId`). Unknown shape or no value: nil (fallback rule).
    private func readUnread() {
        let ids = unreadStore.read().flatMap(Self.unreadIds)
        guard unreadIds == nil || unreadIds! != ids else { return }
        unreadIds = .some(ids)
        DispatchQueue.main.async { self.deliverUnread?(ids) }
    }

    static func unreadIds(_ value: [UInt8]) -> Set<String>? {
        // Chromium stores a Local Storage value as Latin-1 (first byte 1) or UTF-16LE (first byte 0).
        guard let first = value.first else { return nil }
        let body = value.dropFirst()
        let text: String? = first == 1 ? String(bytes: body, encoding: .isoLatin1)
            : first == 0 ? String(bytes: body, encoding: .utf16LittleEndian) : nil
        guard let data = text?.data(using: .utf8), let j = JSONLine.object(data), let st = j["state"] as? [String: Any],
              let unread = st["unreadIds"] as? [String] else { return nil }
        return Set(unread + ((st["explicitUnreadIds"] as? [String]) ?? []))
    }

    private func scanAll() {
        let fm = FileManager.default
        var files: [String] = [], taskFiles: [String] = []
        for a in (try? fm.contentsOfDirectory(atPath: Self.root)) ?? [] {
            for b in (try? fm.contentsOfDirectory(atPath: Self.root + "/" + a)) ?? [] {
                let dir = "\(Self.root)/\(a)/\(b)"
                taskFiles.append(dir + "/scheduled-tasks.json")
                for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasPrefix("local_") && f.hasSuffix(".json") {
                    files.append(dir + "/" + f)
                }
            }
        }
        read(files)
        readTasks(taskFiles)
    }

    /// A tasks file that is gone, unreadable or of an unknown shape adds no tasks (nothing breaks).
    private func readTasks(_ paths: [String]) {
        var changed = false
        for path in paths {
            let mtime = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if let mtime, mtimes[path] == mtime { continue }
            mtimes[path] = mtime
            let tasks = FileManager.default.contents(atPath: path).flatMap(ScheduledTask.tasks) ?? []
            if tasksByFile[path] != tasks { tasksByFile[path] = tasks; changed = true }
        }
        guard changed else { return }
        var seen = Set<String>()
        let all = tasksByFile.keys.sorted().flatMap { tasksByFile[$0] ?? [] }.filter { seen.insert($0.id).inserted }
        DispatchQueue.main.async { self.deliverTasks?(all) }
    }

    private func read(_ paths: [String]) {
        var out: [AppChatState] = []
        for path in paths {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let mtime = attrs[.modificationDate] as? Date else { continue }
            if mtimes[path] == mtime { continue }
            mtimes[path] = mtime
            autoreleasepool {
                if let data = FileManager.default.contents(atPath: path), let st = Self.state(data) { out.append(st) }
            }
        }
        if !out.isEmpty { DispatchQueue.main.async { self.deliver(out) } }
    }

    /// One `local_*.json`: what the app knows about the chat.
    static func state(_ data: Data) -> AppChatState? {
        guard let j = JSONLine.object(data), let sid = j["cliSessionId"] as? String else { return nil }
        func ms(_ k: String) -> Double? { (j[k] as? NSNumber)?.doubleValue }
        func date(_ k: String) -> Date? { ms(k).map { Date(timeIntervalSince1970: $0 / 1000) } }
        var unread: Bool?
        if let edge = ms("lastTurnEdgeAt") { unread = edge > (ms("lastFocusedAt") ?? 0) }
        // The summary comes seconds after the answer and names the one it is about: an earlier turn's says
        // nothing of this one.
        let summary = j["postTurnSummary"] as? [String: Any]
        let current = summary?["summarizes_uuid"] as? String == j["lastAssistantUuid"] as? String
        // The chat it was started from; one moved out of it ("to top level") keeps the record and is marked detached.
        let parent = j["lineageDetached"] as? Bool == true ? nil : j["spawnedFrom"] as? [String: Any]
        return AppChatState(agent: AgentInfo.claude, sessionId: sid,
                            title: (j["title"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                            unread: unread,
                            archived: (j["isArchived"] as? Bool) ?? false,
                            starred: j["isStarred"] as? Bool,
                            focusedAt: date("lastFocusedAt"),
                            hostId: j["sessionId"] as? String,
                            parentHostId: parent?["sessionId"] as? String,
                            priorSessionIds: j["priorCliSessionIds"] as? [String] ?? [],
                            cwd: j["cwd"] as? String,
                            turnEndedAt: date("lastTurnEdgeAt"),
                            // Claude moves `lastActivityAt` when a chat is merely opened: only for one without a turn yet.
                            activityAt: date("lastTurnEdgeAt") ?? date("lastActivityAt") ?? date("createdAt"),
                            scheduledTaskId: j["scheduledTaskId"] as? String,
                            startedAt: date("createdAt"),
                            outcome: current ? RunOutcome(summary) : nil)
    }
}

/// Codex (ChatGPT app): `~/.codex/state_5.sqlite` — `threads` (title, archived, first user message)
/// and `thread_read_receipts` (`first_unread_turn` set ⇒ unread). Opened read-only; when Codex is
/// not running and the WAL side files are absent, an immutable snapshot is read instead.
final class CodexChatStateSource {
    private let queue = DispatchQueue(label: "vibenotch.codex-state", qos: .utility)
    private var observers: [FileObserver] = []
    private let deliver: ([AppChatState]) -> Void

    static var dbPath: String { VibeNotchPaths.codexHome.appendingPathComponent("state_5.sqlite").path }

    init(deliver: @escaping ([AppChatState]) -> Void) { self.deliver = deliver }

    func start() {
        queue.async { [self] in
            query()
            // Codex writes through its WAL (kept open, so FSEvents would not see the writes): kqueue on both
            // files catches every commit; while the WAL does not exist, FSEvents tells when it appears.
            observers = [Self.dbPath, Self.dbPath + "-wal"].map { FileObserver(path: $0, queue: queue) { [weak self] in self?.query() } }
        }
    }

    /// The panel opened: one cheap query, in case a commit was missed.
    func refresh() { queue.async { [self] in query() } }

    private func open() -> OpaquePointer? {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        for uri in ["file:\(Self.dbPath)?mode=ro", "file:\(Self.dbPath)?immutable=1"] {
            if sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK {
                sqlite3_busy_timeout(db, 200)
                var st: OpaquePointer?
                if sqlite3_prepare_v2(db, "select 1 from threads limit 1", -1, &st, nil) == SQLITE_OK {
                    sqlite3_finalize(st)
                    return db
                }
                sqlite3_finalize(st)
            }
            sqlite3_close(db)
            db = nil
            // An immutable read is only safe when nobody writes (no WAL file).
            if FileManager.default.fileExists(atPath: Self.dbPath + "-wal") { break }
        }
        return nil
    }

    private func query() {
        guard FileManager.default.fileExists(atPath: Self.dbPath), let db = open() else { return }
        defer { sqlite3_close(db) }
        // The last day, or further back for a chat put back from "Earlier" (it was at most a day old then).
        let kept = SessionStore.savedKept.filter { $0.key.hasPrefix(AgentInfo.codex + ":") }.values.min() ?? Date()
        let since = Int64((kept.timeIntervalSince1970 - 24 * 3600) * 1000)
        // The sidebar's title is `name` (`title` holds the start of the first message); `recency_at_ms` is the
        // last prompt; `thread_source` marks Codex's own reviewer threads, which are not the user's chats. All
        // exist in newer versions only: fall back to a query without them.
        func sql(_ title: String, _ recency: String, _ subagent: String, _ filter: String) -> String {
            """
            select t.id, \(title), t.archived, t.first_user_message, t.is_pinned,
                   (select r.first_unread_turn is not null from thread_read_receipts r where r.thread_id = t.id),
                   \(recency), \(subagent)
            from threads t where coalesce(t.updated_at_ms, t.updated_at * 1000) > ?\(filter)
            """
        }
        var st: OpaquePointer?
        if sqlite3_prepare_v2(db, sql("coalesce(nullif(t.name, ''), t.title)", "t.recency_at_ms", "t.thread_source = 'subagent'",
                                      " and coalesce(t.thread_source, '') != 'guardian_review'"), -1, &st, nil) != SQLITE_OK {
            sqlite3_finalize(st); st = nil
            guard sqlite3_prepare_v2(db, sql("t.title", "null", "0", ""), -1, &st, nil) == SQLITE_OK else { return }
        }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, since)
        func text(_ i: Int32) -> String? { sqlite3_column_text(st, i).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 } }
        var out: [AppChatState] = []
        while sqlite3_step(st) == SQLITE_ROW {
            guard let id = text(0) else { continue }
            let unread: Bool? = sqlite3_column_type(st, 5) == SQLITE_NULL ? nil : sqlite3_column_int(st, 5) != 0
            out.append(AppChatState(agent: AgentInfo.codex, sessionId: id, title: text(1),
                                    firstPrompt: text(3).map { String($0.prefix(300)) },
                                    unread: unread, archived: sqlite3_column_int(st, 2) != 0,
                                    starred: sqlite3_column_int(st, 4) != 0 ? true : nil,
                                    activityAt: sqlite3_column_type(st, 6) == SQLITE_NULL || sqlite3_column_int64(st, 6) == 0 ? nil
                                        : Date(timeIntervalSince1970: Double(sqlite3_column_int64(st, 6)) / 1000),
                                    subagent: sqlite3_column_int(st, 7) != 0))
        }
        if !out.isEmpty { DispatchQueue.main.async { self.deliver(out) } }
    }
}
