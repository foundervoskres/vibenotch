import CoreServices
import Foundation
import VibeNotchKit

/// Reads Codex rollout files: `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`.
/// Works for the ChatGPT desktop app and the CLI alike. FSEvents-driven, no polling.
final class CodexSource {
    typealias Deliver = (_ events: [AgentEvent], _ replay: Bool) -> Void

    private let queue = DispatchQueue(label: "vibenotch.codex", qos: .utility)
    private let deliver: Deliver
    private let tail = TailReader()
    private var watcher: FSEventWatcher?
    private let startedAt = Date()

    private var root: String { VibeNotchPaths.codexHome.appendingPathComponent("sessions").path }
    /// One empty `<thread id>.lock` per thread the app (or CLI) has loaded right now.
    private var locksDir: String { VibeNotchPaths.codexHome.appendingPathComponent("thread-writer-locks").path }

    /// Codex keeps a loaded thread's rollout open and appends to it; FSEvents only reports such a
    /// file when it is closed. Active rollouts are therefore watched with kqueue (one event per write).
    private struct Watch { var source: DispatchSourceFileSystemObject; var touched: Date; var pending = false }
    private var watches: [String: Watch] = [:]
    private let maxWatches = 24

    private struct FileInfo {
        var session: String
        var cwd: String?
        var parent: String?
        /// Automatic reviewer threads (`guardian_review`) are not the user's chats: no session for them.
        var isInternal = false
    }
    private var files: [String: FileInfo] = [:]

    init(deliver: @escaping Deliver) { self.deliver = deliver }

    func start() {
        queue.async { [self] in
            initialRead()
            watchLoadedThreads()
            watcher = FSEventWatcher(paths: [root, locksDir], latency: 0.25, queue: queue) { [weak self] batch in
                self?.handle(batch)
            }
            if watcher == nil {
                let home = VibeNotchPaths.codexHome
                let parent = FileManager.default.fileExists(atPath: home.path) ? home.path : home.deletingLastPathComponent().path
                watcher = FSEventWatcher(paths: [parent], latency: 2, queue: queue) { [weak self] batch in
                    guard let self, batch.contains(where: { $0.path.hasPrefix(self.root) }) else { return }
                    self.watcher = nil
                    self.start()
                }
            }
        }
    }

    private func initialRead() {
        let fm = FileManager.default
        let cal = Calendar.current
        let now = Date()
        let cutoff = now.addingTimeInterval(-History.window)
        defer { malloc_zone_pressure_relief(nil, 0) }
        // A session started yesterday keeps writing into yesterday's folder (older threads opened again
        // are found through their lock files).
        for back in (0...1).reversed() {
            guard let day = cal.date(byAdding: .day, value: -back, to: now) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let dir = String(format: "%@/%04d/%02d/%02d", root, c.year!, c.month!, c.day!)
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".jsonl") {
                let path = dir + "/" + name
                guard let attrs = try? fm.attributesOfItem(atPath: path) else { continue }
                let mtime = attrs[.modificationDate] as? Date ?? .distantPast
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                if mtime >= cutoff {
                    readHistory(path, size: size)
                    if files[path]?.isInternal != true { watch(path) }
                } else {
                    tail.setOffset(path, size)
                }
            }
        }
    }

    /// An older rollout, replayed silently: its first line (session id, folder, parent thread) and the
    /// end of the file (see `History`).
    private func readHistory(_ path: String, size: UInt64) {
        if size > History.tailBytes, let fh = FileHandle(forReadingAtPath: path) {
            let head = (try? fh.read(upToCount: 512 << 10)) ?? Data()
            try? fh.close()
            if let nl = head.firstIndex(of: 0x0A), let events = parse(head[head.startIndex..<nl], path: path) {
                deliver(events, true)
            }
        }
        tail.startNearEnd(path, size: size)
        read(path, replay: true, cutoff: History.cutoff)
    }

    private func handle(_ batch: [(path: String, flags: FSEventStreamEventFlags)]) {
        var changed = Set<String>()
        var loaded = Set<String>()
        for (path, _) in batch {
            if path.hasSuffix(".jsonl"), path.hasPrefix(root) { changed.insert(path) }
            if path.hasSuffix(".lock"), path.hasPrefix(locksDir), FileManager.default.fileExists(atPath: path) {
                loaded.insert(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
            }
        }
        for path in changed.sorted() {
            if tail.knows(path) {
                read(path, replay: false)
            } else {
                // First sight of this file: older files are replayed silently (tokens of today still count).
                let created = (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date ?? .distantPast
                if created < startedAt {
                    let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber
                    readHistory(path, size: size?.uint64Value ?? 0)
                } else {
                    read(path, replay: false)
                }
            }
            if files[path]?.isInternal != true { watch(path) }
        }
        for id in loaded { watchThread(id) }
    }

    // MARK: Active rollouts (kqueue)

    /// Threads loaded when VibeNotch starts: their rollouts may be written to at any moment.
    private func watchLoadedThreads() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: locksDir)) ?? []
        for name in names where name.hasSuffix(".lock") && !name.hasPrefix(".") {
            watchThread(String(name.dropLast(5)))
        }
    }

    /// A thread was opened in Codex (possibly an old one, whose rollout lives in an older day's folder).
    private func watchThread(_ id: String) {
        guard let path = rolloutPath(for: id) else { return }
        if !tail.knows(path) {
            let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber
            readHistory(path, size: size?.uint64Value ?? 0)
        }
        if files[path]?.isInternal != true { watch(path) }
    }

    private func rolloutPath(for id: String) -> String? {
        let suffix = "-\(id).jsonl"
        if let known = tail.offsets.keys.first(where: { $0.hasSuffix(suffix) }) { return known }
        // Rare (once per opened thread): walk the dated folders, newest first.
        let fm = FileManager.default
        let years = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted(by: >)
        for y in years {
            for m in ((try? fm.contentsOfDirectory(atPath: "\(root)/\(y)")) ?? []).sorted(by: >) {
                for d in ((try? fm.contentsOfDirectory(atPath: "\(root)/\(y)/\(m)")) ?? []).sorted(by: >) {
                    let dir = "\(root)/\(y)/\(m)/\(d)"
                    if let name = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).first(where: { $0.hasSuffix(suffix) }) {
                        return dir + "/" + name
                    }
                }
            }
        }
        return nil
    }

    private func watch(_ path: String) {
        if watches[path] != nil { watches[path]?.touched = Date(); return }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: queue)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            if !src.data.intersection([.delete, .rename]).isEmpty { self.unwatch(path); return }
            guard var w = self.watches[path], !w.pending else { return }
            // Coalesce a burst of appends into one read.
            w.pending = true
            w.touched = Date()
            self.watches[path] = w
            self.queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self else { return }
                self.watches[path]?.pending = false
                self.read(path, replay: false)
            }
        }
        src.setCancelHandler { close(fd) }
        watches[path] = Watch(source: src, touched: Date())
        src.resume()
        if watches.count > maxWatches, let oldest = watches.min(by: { $0.value.touched < $1.value.touched })?.key {
            unwatch(oldest)
        }
    }

    private func unwatch(_ path: String) {
        watches[path]?.source.cancel()
        watches[path] = nil
    }

    private func read(_ path: String, replay: Bool, cutoff: [UInt8]? = nil) {
        var events: [AgentEvent] = []
        tail.readNew(path) { line in
            // session_meta / turn_context must always be seen: they carry the session id and cwd.
            if let cutoff, JSONLine.isOlder(line, than: cutoff, searchLimit: 64),
               !JSONLine.contains(line.prefix(200), Self.tSessionMeta), !JSONLine.contains(line.prefix(200), Self.tTurnContext) { return }
            if let e = parse(line, path: path) { events.append(contentsOf: e) }
            if events.count >= 256 { deliver(events, replay); events.removeAll(keepingCapacity: true) }
        }
        if !events.isEmpty { deliver(events, replay) }
    }

    private static func tag(_ s: String) -> [UInt8] { Array("\"type\":\"\(s)\"".utf8) }
    private static let tEventMsg = tag("event_msg")
    private static let tSessionMeta = tag("session_meta")
    private static let tTurnContext = tag("turn_context")
    private static let tResponseItem = tag("response_item")
    private static let userInput = Array("request_user_input".utf8)
    private static let planCall = Array(#""name":"update_plan""#.utf8)
    private static let skipItems = [tag("Reasoning"), tag("UserMessage")]
    private static let agentMessage = tag("AgentMessage")
    private static let checkbox = Array("- [".utf8)

    private func sessionFromFilename(_ path: String) -> String {
        let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        // rollout-2026-11-20T23-41-03-<uuid>
        if base.count > 36 { return String(base.suffix(36)) }
        return base
    }

    private func parse(_ line: Data, path: String) -> [AgentEvent]? {
        let events = parseLine(line, path: path)
        // Automatic reviewer threads are not the user's chats.
        return files[path]?.isInternal == true ? nil : events
    }

    func parseLine(_ line: Data, path: String) -> [AgentEvent]? {
        let head = line.prefix(200)
        var info = files[path] ?? FileInfo(session: sessionFromFilename(path))
        let agent = AgentInfo.codex

        if JSONLine.contains(head, Self.tSessionMeta) {
            guard let j = JSONLine.object(line), let p = j["payload"] as? [String: Any] else { return nil }
            if let id = (p["id"] as? String) ?? (p["session_id"] as? String) { info.session = id }
            info.cwd = p["cwd"] as? String
            info.parent = p["parent_thread_id"] as? String
            info.isInternal = (p["thread_source"] as? String) == "guardian_review"
            files[path] = info
            if info.isInternal { return nil }
            var e = AgentEvent(agent: agent, session: info.session, kind: .sessionStart, ts: JSONLine.date(j["timestamp"]), cwd: info.cwd)
            e.parent = info.parent
            return [e]
        }
        if JSONLine.contains(head, Self.tTurnContext) {
            guard let j = JSONLine.object(line), let p = j["payload"] as? [String: Any] else { return nil }
            if let cwd = p["cwd"] as? String { info.cwd = cwd }
            files[path] = info
            return nil
        }
        if JSONLine.contains(head, Self.tResponseItem) {
            // The plan: `update_plan` with its arguments as a JSON string.
            if JSONLine.contains(line.prefix(600), Self.planCall) {
                guard let j = JSONLine.object(line), let p = j["payload"] as? [String: Any],
                      let args = (p["arguments"] as? String)?.data(using: .utf8),
                      let a = (try? JSONSerialization.jsonObject(with: args)) as? [String: Any],
                      let u = AgentPlan.update(tool: "update_plan", input: a) else { return nil }
                files[path] = info
                var e = AgentEvent(agent: agent, session: info.session, kind: .heartbeat, ts: JSONLine.date(j["timestamp"]), cwd: info.cwd)
                e.plan = u
                return [e]
            }
            guard JSONLine.contains(line.prefix(600), Self.userInput), let j = JSONLine.object(line),
                  let p = j["payload"] as? [String: Any], (p["name"] as? String)?.hasPrefix("request_user_input") == true else { return nil }
            files[path] = info
            return [AgentEvent(agent: agent, session: info.session, kind: .inputRequest, ts: JSONLine.date(j["timestamp"]), cwd: info.cwd)]
        }
        guard JSONLine.contains(head, Self.tEventMsg) else { return nil }
        let head2 = line.prefix(500)
        // The Codex app's task list: a Markdown checklist in its message, sent again as it moves on.
        if JSONLine.contains(head2, Self.agentMessage) {
            guard JSONLine.contains(line, Self.checkbox), let j = JSONLine.object(line), let p = j["payload"] as? [String: Any],
                  let item = p["item"] as? [String: Any],
                  let text = (item["content"] as? [[String: Any]])?.compactMap({ $0["text"] as? String }).joined(separator: "\n"),
                  let steps = AgentPlan.checklist(text) else { return nil }
            files[path] = info
            var e = AgentEvent(agent: agent, session: info.session, kind: .heartbeat, ts: JSONLine.date(j["timestamp"]), cwd: info.cwd)
            e.plan = .replace(steps)
            return [e]
        }
        if Self.skipItems.contains(where: { JSONLine.contains(head2, $0) }) { return nil }
        guard let j = JSONLine.object(line), let p = j["payload"] as? [String: Any], let type = p["type"] as? String else { return nil }
        files[path] = info
        let ts = JSONLine.date(j["timestamp"])
        func ev(_ k: AgentEvent.Kind) -> AgentEvent { AgentEvent(agent: agent, session: info.session, kind: k, ts: ts, cwd: info.cwd) }

        switch type {
        case "task_started":
            return [ev(.turnStart)]
        case "task_complete" where p["error"] is [String: Any]:
            // The turn failed (no such model, the API down): its end carries the error, and no answer.
            var e = ev(.turnError)
            e.message = ((p["error"] as? [String: Any])?["message"] as? String).map { String($0.prefix(200)) }
            return [e]
        case "task_complete", "turn_aborted":
            var e = ev(.turnEnd)
            e.message = (p["last_agent_message"] as? String).map { String($0.prefix(2000)) }
            return [e]
        case "item_completed":
            guard let item = p["item"] as? [String: Any], let itype = item["type"] as? String else { return nil }
            var e = ev(.toolEnd)
            switch itype {
            case "CommandExecution":
                let parsed = (item["parsed_cmd"] as? [[String: Any]])?.first
                let cmd = (parsed?["cmd"] as? String) ?? ToolSummary.commandString(item["command"]) ?? "shell"
                e.tool = .init(name: "Bash", summary: ToolSummary.summarize(tool: "Bash", input: ["command": cmd], cwd: info.cwd))
            case "FileChange":
                let changes = item["changes"] as? [String: Any] ?? [:]
                if let first = changes.keys.sorted().first {
                    e.tool = .init(name: "Edit", summary: "Edit " + ToolSummary.relativePath(first, cwd: info.cwd))
                }
            case "McpToolCall":
                let server = item["server"] as? String ?? "mcp"
                let tool = item["tool"] as? String ?? "tool"
                e.tool = .init(name: "mcp", summary: "\(server).\(tool)")
            default:
                return nil
            }
            return [e]
        default:
            return nil
        }
    }
}
