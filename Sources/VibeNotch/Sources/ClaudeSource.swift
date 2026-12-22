import CoreServices
import Foundation
import VibeNotchKit

/// Reads Claude Code's own files (desktop Code tab and CLI alike):
///  - `~/.claude/sessions/<pid>.json` — live session registry (status, name, cwd, pid)
///  - `~/.claude/projects/<slug>/<session>.jsonl` — transcripts (tools, end of turn, answers)
/// Nothing is polled: FSEvents wakes us when Claude writes.
final class ClaudeSource {
    typealias Deliver = (_ events: [AgentEvent], _ replay: Bool) -> Void
    typealias DeliverRegistry = (_ entries: [SessionStore.RegistryEntry], _ replay: Bool) -> Void

    private let queue = DispatchQueue(label: "vibenotch.claude", qos: .utility)
    private let deliver: Deliver
    private let deliverRegistry: DeliverRegistry
    private let tail = TailReader()
    private var watcher: FSEventWatcher?

    private let home = VibeNotchPaths.claudeHome
    private var sessionsDir: String { home.appendingPathComponent("sessions").path }
    private var projectsDir: String { home.appendingPathComponent("projects").path }

    private var lastRegistry: [SessionStore.RegistryEntry] = []

    init(deliver: @escaping Deliver, deliverRegistry: @escaping DeliverRegistry) {
        self.deliver = deliver
        self.deliverRegistry = deliverRegistry
    }

    func start() {
        queue.async { [self] in
            scanRegistry(replay: true)
            initialRead()
            scanRegistry(replay: true)   // again, after the history: what it says of chats without a process is over
            watcher = FSEventWatcher(paths: [sessionsDir, projectsDir], latency: 0.25, queue: queue) { [weak self] batch in
                self?.handle(batch)
            }
            if watcher == nil {
                // ~/.claude does not exist yet: watch the home folder for it to appear.
                watcher = FSEventWatcher(paths: [home.deletingLastPathComponent().path], latency: 2, queue: queue) { [weak self] batch in
                    guard let self, batch.contains(where: { $0.path.hasPrefix(self.home.path) }) else { return }
                    self.watcher = nil
                    self.start()
                }
            }
        }
    }

    // MARK: Registry

    @discardableResult
    private func scanRegistry(replay: Bool) -> [SessionStore.RegistryEntry] {
        let fm = FileManager.default
        var entries: [SessionStore.RegistryEntry] = []
        for name in (try? fm.contentsOfDirectory(atPath: sessionsDir)) ?? [] where name.hasSuffix(".json") {
            let path = sessionsDir + "/" + name
            guard let data = fm.contents(atPath: path), data.count < 256 << 10,
                  let j = JSONLine.object(data),
                  let pid = (j["pid"] as? NSNumber)?.int32Value,
                  let sid = j["sessionId"] as? String else {
                // Read while Claude rewrites it (e.g. the chat moved to another folder): its process did not
                // end, so the last entry read for it stands (files are named after the pid).
                if let old = lastRegistry.first(where: { "\($0.pid).json" == name }), kill(old.pid, 0) == 0 || errno == EPERM {
                    entries.append(old)
                }
                continue
            }
            guard kill(pid, 0) == 0 || errno == EPERM else { continue }
            let ms = (j["statusUpdatedAt"] as? NSNumber) ?? (j["updatedAt"] as? NSNumber) ?? (j["startedAt"] as? NSNumber)
            let host = j["hostSessionId"] as? String
            entries.append(.init(pid: pid, sessionId: sid, hostId: host, parentHostId: host.flatMap(parentHostId),
                                 cwd: j["cwd"] as? String, name: j["name"] as? String,
                                 status: j["status"] as? String,
                                 updatedAt: ms.map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? Date()))
        }
        entries.sort { $0.pid < $1.pid }
        if entries != lastRegistry || replay {
            lastRegistry = entries
            deliverRegistry(entries, replay)
        }
        return entries
    }

    // MARK: Nesting (Claude desktop)

    private var parentCache: [String: String?] = [:]

    /// Claude desktop records side sessions as `spawnedFrom.sessionId` (the parent's `local_…` id)
    /// in `~/Library/Application Support/Claude/claude-code-sessions/<…>/<…>/<local id>.json`. Read-only, cached.
    private func parentHostId(_ host: String) -> String? {
        if let cached = parentCache[host] { return cached }
        let fm = FileManager.default
        let root = VibeNotchPaths.home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions").path
        for a in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            for b in (try? fm.contentsOfDirectory(atPath: root + "/" + a)) ?? [] {
                let path = "\(root)/\(a)/\(b)/\(host).json"
                guard let data = fm.contents(atPath: path) else { continue }
                let parent = ((JSONLine.object(data)?["spawnedFrom"] as? [String: Any])?["sessionId"] as? String)
                parentCache[host] = .some(parent)
                return parent
            }
        }
        return nil  // not written yet: try again on the next registry change
    }

    // MARK: Transcripts

    private func transcriptFiles() -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        for slug in (try? fm.contentsOfDirectory(atPath: projectsDir)) ?? [] {
            let dir = projectsDir + "/" + slug
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".jsonl") {
                out.append(dir + "/" + f)
            }
        }
        return out
    }

    private func initialRead() {
        let since = Date().addingTimeInterval(-History.window)
        let cutoff = History.cutoff
        defer { malloc_zone_pressure_relief(nil, 0) }  // hand the parsing scratch memory back to the OS
        for path in transcriptFiles() {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { continue }
            let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            let mtime = attrs[.modificationDate] as? Date ?? .distantPast
            if mtime >= since {
                readHistory(path, size: size, cutoff: cutoff)
            } else {
                tail.setOffset(path, size)
            }
        }
    }

    private func handle(_ batch: [(path: String, flags: FSEventStreamEventFlags)]) {
        var registryTouched = false
        var files = Set<String>()
        for (path, flags) in batch {
            if path.hasPrefix(sessionsDir) { registryTouched = true; continue }
            guard path.hasSuffix(".jsonl"), path.hasPrefix(projectsDir), !path.contains("/subagents/") else { continue }
            if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved) != 0, !FileManager.default.fileExists(atPath: path) {
                tail.forget(path); continue
            }
            files.insert(path)
        }
        // Transcripts first: the end of a turn should find its recap / question already read.
        for f in files.sorted() { readChanged(f) }
        if registryTouched { scanRegistry(replay: false) }
    }

    /// The panel opened: catch anything FSEvents did not report. Metadata of recent transcripts only;
    /// a file is read only if it grew, and then only its new bytes.
    func refresh() {
        queue.async { [self] in
            scanRegistry(replay: false)
            let since = Date().addingTimeInterval(-History.window)
            for path in transcriptFiles() {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                      (attrs[.modificationDate] as? Date ?? .distantPast) >= since,
                      let size = (attrs[.size] as? NSNumber)?.uint64Value, size != tail.offsets[path] else { continue }
                readChanged(path)
            }
        }
    }

    /// A file seen for the first time (a new chat, or a copy of an older one) is read like history:
    /// its end only, quietly. Known files: the new lines, live.
    private func readChanged(_ path: String) {
        guard !tail.knows(path) else { read(path, replay: false); return }
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
        readHistory(path, size: size, cutoff: History.cutoff)
    }

    /// The end of a file, quietly; first the plan of a turn that began before it (see `planLines`).
    private func readHistory(_ path: String, size: UInt64, cutoff: [UInt8]) {
        tail.startNearEnd(path, size: size)
        if size > History.tailBytes {
            let session = sessionId(for: path)
            let events = Self.planLines(path, before: size - History.tailBytes).flatMap { parse($0, session: session, cutoff: cutoff) }
            if !events.isEmpty { deliver(events, true) }
        }
        read(path, replay: true, cutoff: cutoff)
        // Work that still runs, whose start may be out of reach too: a command's process says so, a subagent's
        // own transcript (one that just ended is known from the end of the file).
        let session = sessionId(for: path)
        guard let pid = lastRegistry.first(where: { $0.sessionId == session })?.pid else { return }
        let ids = ProcessTree.taskIds(agent: pid) + Self.activeSubagents(path)
        let events = Self.taskLines(path, before: size, ids: ids).flatMap { parse($0, session: session) }
            .filter { $0.kind == .toolEnd && $0.task != nil }
        if !events.isEmpty { deliver(events, true) }
    }

    /// Subagents of a chat that wrote in the last ten minutes: `<session>/subagents/agent-<id>.jsonl`.
    static func activeSubagents(_ path: String) -> [String] {
        let dir = (path as NSString).deletingPathExtension + "/subagents"
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).compactMap { f in
            guard f.hasPrefix("agent-"), f.hasSuffix(".jsonl"),
                  let written = (try? FileManager.default.attributesOfItem(atPath: dir + "/" + f))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(written) < 600 else { return nil }
            return String(f.dropFirst("agent-".count).dropLast(".jsonl".count))
        }
    }

    private static let planTool = Array(#""name":"mcp__ccd_turn__update_plan""#.utf8)
    private static let todoTool = Array(#""name":"TodoWrite""#.utf8)
    private static let fullList = Array(#""items":["#.utf8)

    /// History starts near the end of a big file (screenshots grow a transcript by megabytes), so a running
    /// turn's plan may have been set before it, out of reach: then the notch shows no plan after a restart.
    /// Going back from `end` (32 MB at most), the plan's lines since its last full list, in order; nothing
    /// else is parsed. None without a full list in reach.
    static func planLines(_ path: String, before end: UInt64) -> [Data] {
        var found: [Data] = []
        var complete = false
        scanBack(path, from: end) { p in
            guard JSONLine.contains(p, assistantTag) else { return true }
            let full = JSONLine.contains(p, todoTool)
            guard full || JSONLine.contains(p, planTool) else { return true }
            found.append(p)
            complete = full || JSONLine.contains(p, fullList)
            return !complete
        }
        return complete ? found.reversed() : []
    }

    /// The lines that started this background work (the call, then the result naming the task), in order.
    static func taskLines(_ path: String, before end: UInt64, ids: [String]) -> [Data] {
        var results = ids.flatMap { id in [backgroundTaskKey, monitorTaskKey, agentIdKey].map { (id: id, key: $0, bytes: $0 + Array("\(id)\"".utf8)) } }
        var calls: [[UInt8]] = []
        var found: [Data] = []
        guard !ids.isEmpty else { return [] }
        scanBack(path, from: end) { p in
            if let r = results.first(where: { JSONLine.contains(p, $0.bytes) && ($0.key != agentIdKey || JSONLine.contains(p, asyncLaunched)) }),
               let call = JSONLine.stringValue(toolUseIdKey, in: p) {
                results.removeAll { $0.id == r.id }
                calls.append(Array("\"id\":\"\(call)\"".utf8))
                found.append(p)
            } else if let i = calls.firstIndex(where: { JSONLine.contains(p, $0) }) {
                calls.remove(at: i)
                found.append(p)
            }
            return !(results.isEmpty && calls.isEmpty)
        }
        return found.reversed()
    }

    /// The transcript's lines from `end` back (32 MB at most), newest first, until `visit` says false.
    private static func scanBack(_ path: String, from end: UInt64, visit: (Data) -> Bool) {
        guard end > 0, let fh = FileHandle(forReadingAtPath: path) else { return }
        defer { try? fh.close() }
        let limit = end > 32 << 20 ? end - (32 << 20) : 0
        var pos = end
        var carry = Data()   // the start of a line that began in the chunk read next
        while pos > limit {
            let size = min(UInt64(1 << 20), pos - limit)
            pos -= size
            // In a pool of its own, so the chunks do not pile up.
            guard (try? fh.seek(toOffset: pos)) != nil,
                  var chunk = autoreleasepool(invoking: { try? fh.read(upToCount: Int(size)) }) else { break }
            chunk.append(carry)
            var parts = chunk.split(separator: 0x0A, omittingEmptySubsequences: false)
            // The first piece began before this chunk (unless the file starts here); a huge line is skipped.
            if pos > 0 { carry = parts.isEmpty ? Data() : Data(parts.removeFirst()); if carry.count > 8 << 20 { carry = Data() } }
            for p in parts.reversed() {
                // The app's records (`{"type":"api-request-blob"…`) carry copies of the whole conversation.
                if !JSONLine.hasPrefix(p, metaPrefix), !visit(Data(p)) { return }
            }
        }
    }

    private func sessionId(for path: String) -> String {
        // .../projects/<slug>/<session>.jsonl
        URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private func read(_ path: String, replay: Bool, cutoff: [UInt8]? = nil) {
        let session = sessionId(for: path)
        var events: [AgentEvent] = []
        tail.readNew(path) { line in
            events.append(contentsOf: parse(line, session: session, cutoff: cutoff))
            if events.count >= 256 { deliver(events, replay); events.removeAll(keepingCapacity: true) }
        }
        if !events.isEmpty { deliver(events, replay) }
    }

    // Byte patterns for cheap pre-filtering of lines before JSON parsing.
    private static let metaPrefix = Array(#"{"type":""#.utf8)
    private static let assistantTag = Array(#""type":"assistant""#.utf8)
    private static let userTag = Array(#""type":"user""#.utf8)
    private static let toolUseIdKey = Array(#""tool_use_id":""#.utf8)
    private static let timestampKey = Array(#""timestamp":""#.utf8)
    private static let enqueuePrefix = Array(#"{"type":"queue-operation","operation":"enqueue""#.utf8)
    private static let dequeuePrefix = Array(#"{"type":"queue-operation","operation":"dequeue""#.utf8)
    private static let notificationTag = Array("<task-notification>".utf8)
    /// A Monitor's last word ("[Monitor expired …]", "[Monitor … ended]"): its end, with no status of its own.
    private static let monitorEnd = Array("<event>[Monitor ".utf8)
    private static let monitorTaskKey = Array(#""taskId":""#.utf8)
    private static let backgroundTaskKey = Array(#""backgroundTaskId":""#.utf8)
    private static let asyncLaunched = Array(#""status":"async_launched""#.utf8)
    private static let agentIdKey = Array(#""agentId":""#.utf8)
    private static let finishedStatuses: Set<String> = ["completed", "failed", "killed", "stopped", "cancelled", "error"]

    /// What background tool calls said they do (tool_use id → description), until their result names the task.
    private var backgroundCalls: [String: (description: String, type: String)] = [:]

    /// Chats whose queue holds the notice of a command cut off with the previous process ("stopped"). Claude
    /// writes it when an old chat is merely opened, and takes it from the queue at once: no turn starts.
    private var cutOffNotices: Set<String> = []

    /// A prompt the user typed in the main chat (not a tool result, a note the app added, a command's
    /// output or a subagent's prompt): the start of a turn.
    static func typedPrompt(_ line: Data, session: String) -> [AgentEvent] {
        guard let j = JSONLine.object(line), (j["isMeta"] as? Bool) != true, (j["isSidechain"] as? Bool) != true,
              let msg = j["message"] as? [String: Any] else { return [] }
        let text = (msg["content"] as? String)
            ?? ((msg["content"] as? [[String: Any]]) ?? []).first { ($0["type"] as? String) == "text" }?["text"] as? String
        // The app's own notes are tags too, but pasted text is the user's.
        guard let start = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !start.hasPrefix("<") || start.hasPrefix("<pasted_content") else { return [] }
        // The user stopped the agent: the app notes it as a prompt, and no hook ends the turn.
        let stopped = start.hasPrefix("[Request interrupted by user")
        return [AgentEvent(agent: AgentInfo.claude, session: session, kind: stopped ? .turnEnd : .turnStart,
                           ts: JSONLine.date(j["timestamp"]) ?? Date(), cwd: j["cwd"] as? String)]
    }

    private static func taskEnd(_ id: String, session: String, at ts: Date) -> AgentEvent {
        var e = AgentEvent(agent: AgentInfo.claude, session: session, kind: .taskEnd, ts: ts)
        e.task = .init(id: id, description: "", type: "shell")
        return e
    }

    func parse(_ line: Data, session: String, cutoff: [UInt8]? = nil) -> [AgentEvent] {
        // A background task finished: Claude queues a notification for the agent (the line that wakes it).
        if JSONLine.hasPrefix(line, Self.enqueuePrefix), JSONLine.contains(line, Self.notificationTag) {
            if let cutoff, JSONLine.isOlder(line, than: cutoff) { return [] }
            // Finished with a status; a Monitor's own events (no status) are not its end, its last notice is.
            guard let id = JSONLine.tagValue("task-id", in: line),
                  JSONLine.tagValue("status", in: line).map(Self.finishedStatuses.contains) ?? JSONLine.contains(line, Self.monitorEnd)
            else { return [] }
            let ts = JSONLine.date(JSONLine.stringValue(Self.timestampKey, in: line)) ?? Date()
            var ids = [id]
            if JSONLine.tagValue("status", in: line) == "stopped" {
                cutOffNotices.insert(session)
                // One notice for everything that was cut off.
                ids = String(decoding: line, as: UTF8.self).components(separatedBy: "<task-id>").dropFirst()
                    .map { String($0.prefix { $0 != "<" }) }
            }
            return ids.map { Self.taskEnd($0, session: session, at: ts) }
        }
        // Queued input goes to the agent (a timer fired, a message or a finished task's notice came): a turn
        // starts that no hook reports.
        if JSONLine.hasPrefix(line, Self.dequeuePrefix) {
            if let cutoff, JSONLine.isOlder(line, than: cutoff) { return [] }
            if cutOffNotices.remove(session) != nil { return [] }
            var e = AgentEvent(agent: AgentInfo.claude, session: session, kind: .turnStart,
                               ts: JSONLine.date(JSONLine.stringValue(Self.timestampKey, in: line)) ?? Date())
            e.queued = true
            return [e]
        }
        if JSONLine.hasPrefix(line, Self.metaPrefix) { return [] }
        let isAssistant = JSONLine.contains(line, Self.assistantTag)
        let isUser = !isAssistant && JSONLine.contains(line, Self.userTag)
        guard isAssistant || isUser else { return [] }
        if let cutoff, JSONLine.isOlder(line, than: cutoff) { return [] }
        if isUser {
            // Tool results are most of a transcript's bytes, and all they mean here is "tool finished":
            // no JSON parsing for them.
            guard let callId = JSONLine.stringValue(Self.toolUseIdKey, in: line) else {
                // History only (live, the prompt hook says it at once): a prompt the user typed starts a
                // turn, so what an earlier turn asked or planned does not outlive it.
                return cutoff != nil ? Self.typedPrompt(line, session: session) : []
            }
            let ts = JSONLine.date(JSONLine.stringValue(Self.timestampKey, in: line)) ?? Date()
            var e = AgentEvent(agent: AgentInfo.claude, session: session, kind: .toolEnd, ts: ts)
            // A background command or subagent: its result names the task.
            if let call = backgroundCalls.removeValue(forKey: callId) {
                if call.type == "shell", let id = JSONLine.stringValue(Self.backgroundTaskKey, in: line) {
                    e.task = .init(id: id, description: call.description, type: "shell")
                } else if call.type == "monitor", let id = JSONLine.stringValue(Self.monitorTaskKey, in: line) {
                    e.task = .init(id: id, description: call.description, type: "monitor")
                } else if call.type == "subagent", JSONLine.contains(line, Self.asyncLaunched),
                          let id = JSONLine.stringValue(Self.agentIdKey, in: line) {
                    e.task = .init(id: id, description: call.description, type: "subagent")
                }
            }
            return [e]
        }
        guard let j = JSONLine.object(line) else { return [] }

        let ts = JSONLine.date(j["timestamp"]) ?? Date()
        let cwd = j["cwd"] as? String
        let agent = AgentInfo.claude
        var out: [AgentEvent] = []

        let type = j["type"] as? String
        // The turn failed (no login, the API down): the app writes the error as the answer. The hook says it
        // live; read back after a restart, the chat is still red.
        if cutoff != nil, (j["isApiErrorMessage"] as? Bool) == true {
            guard (j["isSidechain"] as? Bool) != true else { return [] }
            var e = AgentEvent(agent: agent, session: session, kind: .turnError, ts: ts, cwd: cwd)
            let text = (((j["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []).first { ($0["type"] as? String) == "text" }?["text"] as? String
            e.message = text.flatMap { ReplyText.firstLine($0) }.map { String($0.prefix(200)) }
            return [e]
        }
        if type == "assistant", let msg = j["message"] as? [String: Any] {
            for block in (msg["content"] as? [[String: Any]]) ?? [] where (block["type"] as? String) == "tool_use" {
                guard let name = block["name"] as? String else { continue }
                let input = block["input"] as? [String: Any]
                // Claude desktop: the turn's summary card — a recap, maybe a question with answer buttons.
                if name == "mcp__ccd_turn__wrap_up", let input, (j["isSidechain"] as? Bool) != true {
                    var e = AgentEvent(agent: agent, session: session, kind: .turnRecap, ts: ts, cwd: cwd)
                    e.message = (input["recap"] as? String).map { String($0.prefix(600)) }
                    if let ask = input["ask"] as? String, !ask.isEmpty { e.ask = String(ask.prefix(300)) }
                    if e.message != nil || e.ask != nil { out.append(e) }
                }
                // Background work: a command or subagent started with `run_in_background`, any subagent
                // (Claude may run one in the background by itself; its result then says "async_launched"),
                // or a Monitor the agent set to watch something (it wakes on each event).
                let isAgent = name == "Agent" || name == "Task", isMonitor = name == "Monitor"
                if isAgent || isMonitor || (input?["run_in_background"] as? Bool) == true, let id = block["id"] as? String {
                    let type = isAgent ? "subagent" : isMonitor ? "monitor" : "shell"
                    let text = (input?["description"] as? String)
                        ?? ToolSummary.commandString(input?["command"]).flatMap { ReplyText.firstLine($0) } ?? ""
                    if backgroundCalls.count > 200 { backgroundCalls.removeAll() }
                    backgroundCalls[id] = (String(text.prefix(120)), type)
                }
                var e = AgentEvent(agent: agent, session: session, kind: .toolStart, ts: ts, cwd: cwd)
                e.tool = .init(name: name, summary: ToolSummary.summarize(tool: name, input: input, cwd: cwd))
                e.detail = ToolSummary.detail(tool: name, input: input)
                // The chat's plan (app: update_plan, terminal: TodoWrite); a subagent's own list is not it.
                if let input, (j["isSidechain"] as? Bool) != true { e.plan = AgentPlan.update(tool: name, input: input) }
                out.append(e)
                // Stopped by the agent itself: mostly no notice follows, and a Monitor has no other end.
                if name == "TaskStop", let id = input?["task_id"] as? String { out.append(Self.taskEnd(id, session: session, at: ts)) }
            }
            // A subagent finishing (sidechain) is not the end of the parent's turn.
            // Nor are the agent's last thoughts: a line of their own, marked as the end too, before the answer's.
            if (msg["stop_reason"] as? String) == "end_turn", (j["isSidechain"] as? Bool) != true {
                let text = ((msg["content"] as? [[String: Any]]) ?? []).compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
                if !text.isEmpty {
                    var e = AgentEvent(agent: agent, session: session, kind: .turnEnd, ts: ts, cwd: cwd)
                    e.message = ReplyText.kept(text)
                    out.append(e)
                }
            }
        }
        return out
    }
}
