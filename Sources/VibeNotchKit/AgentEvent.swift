import Foundation

/// One event of the VibeNotch agent protocol: one NDJSON line on the events socket (README, "Other agents").
public struct AgentEvent: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case sessionStart = "session.start"
        case sessionEnd = "session.end"
        case turnStart = "turn.start"
        case toolStart = "tool.start"
        case toolEnd = "tool.end"
        case permissionRequest = "permission.request"
        case inputRequest = "input.request"
        case turnEnd = "turn.end"
        case turnError = "turn.error"
        case taskEnd = "task.end"
        /// How the agent sums up its turn: `message` (recap) and, if it ends on a question, `ask`.
        case turnRecap = "turn.recap"
        case heartbeat = "heartbeat"
    }

    /// A timer that will wake the session (Claude: CronCreate, ScheduleWakeup, /loop): a five-field cron,
    /// local time. A one-off one names a single time.
    public struct Wakeup: Equatable, Sendable {
        public var id: String
        public var schedule: String
        public init(id: String, schedule: String) { self.id = id; self.schedule = schedule }
    }

    public struct Tool: Equatable, Sendable {
        public var name: String
        public var summary: String
        public init(name: String, summary: String) { self.name = name; self.summary = summary }
    }

    /// Work the agent left running after a tool call (a background command, a background subagent).
    /// The agent continues by itself when it ends.
    public struct Task: Equatable, Sendable {
        public var id: String
        public var description: String
        /// "shell", "subagent", "monitor", …
        public var type: String
        public init(id: String, description: String, type: String) { self.id = id; self.description = description; self.type = type }
    }

    public var agent: String
    public var session: String
    public var kind: Kind
    public var ts: Date?
    public var cwd: String?
    public var title: String?
    public var tool: Tool?
    /// Session id of the chat this one was spawned from (same agent) — shown nested under it.
    public var parent: String?
    /// Full text of what a permission request asks for (command, path…), shown verbatim.
    public var detail: String?
    /// Set on a `permission.request` by a client that keeps the connection open for an answer.
    /// VibeNotch writes `hold` within 1 s if the user can answer from the notch, then one final line
    /// within 10 minutes: `allow`, `deny` (only from a click in the notch) or `none` (decide nothing).
    public var replyId: String?
    public var message: String?
    public var pid: Int32?
    /// `tool.end`: the tool started this background task. `task.end`: this task finished.
    public var task: Task?
    /// `turn.end`: every background task still running (nil — the agent did not say).
    public var tasks: [Task]?
    /// `turn.end`: every timer that will wake the session — the whole list, empty for none (nil — not said).
    public var wakeups: [Wakeup]?
    /// `turn.recap`: the question the turn ends with; `input.request`: the question asked mid-turn.
    public var ask: String?
    /// The plan the agent set or moved along with this call (read from its own files; not in the socket protocol).
    public var plan: AgentPlan.Update?
    /// `turn.start` read from the agent's input queue (a timer firing, a message, a finished background task):
    /// no hook reports such a turn. While the chat already works, it is the same turn (not in the socket protocol).
    public var queued = false
    /// `turn.start` read from Claude's transcript, which says that the user wrote it. The hook of a Claude turn
    /// comes for one it began by itself too (not in the socket protocol).
    public var typed = false

    public init(agent: String, session: String, kind: Kind, ts: Date? = nil, cwd: String? = nil) {
        self.agent = agent; self.session = session; self.kind = kind; self.ts = ts; self.cwd = cwd
    }

    // MARK: JSON

    public init?(json: [String: Any]) {
        guard let agent = json["agent"] as? String, !agent.isEmpty,
              let session = json["session"].flatMap(Self.string), !session.isEmpty,
              let kindRaw = json["event"] as? String, let kind = Kind(rawValue: kindRaw) else { return nil }
        self.init(agent: String(agent.prefix(64)), session: String(session.prefix(200)), kind: kind)
        if let t = json["ts"] as? Double { ts = Date(timeIntervalSince1970: t) }
        cwd = json["cwd"] as? String
        title = (json["title"] as? String).map { String($0.prefix(120)) }
        if let t = json["tool"] as? [String: Any], let name = t["name"] as? String {
            tool = Tool(name: name, summary: String(((t["summary"] as? String) ?? name).prefix(80)))
        }
        parent = json["parent"].flatMap(Self.string).map { String($0.prefix(200)) }
        detail = (json["detail"] as? String).map { String($0.prefix(4000)) }
        replyId = (json["reply_id"] as? String).map { String($0.prefix(64)) }
        message = (json["message"] as? String).map(ReplyText.kept)
        pid = (json["pid"] as? NSNumber)?.int32Value
        task = (json["task"] as? [String: Any]).flatMap(Self.task)
        tasks = (json["tasks"] as? [[String: Any]]).map { $0.prefix(50).compactMap(Self.task) }
        wakeups = (json["wakeups"] as? [[String: Any]]).map { $0.prefix(50).compactMap(Self.wakeup) }
        ask = (json["ask"] as? String).map { String($0.prefix(300)) }
    }

    static func wakeup(_ j: [String: Any]) -> Wakeup? {
        guard let id = j["id"].flatMap(string), !id.isEmpty, let schedule = j["schedule"] as? String, !schedule.isEmpty else { return nil }
        return Wakeup(id: String(id.prefix(100)), schedule: String(schedule.prefix(100)))
    }

    static func task(_ j: [String: Any]) -> Task? {
        guard let id = j["id"].flatMap(string), !id.isEmpty else { return nil }
        return Task(id: String(id.prefix(100)), description: String(((j["description"] as? String) ?? "").prefix(120)),
                    type: String(((j["type"] as? String) ?? "shell").prefix(32)))
    }

    public func toJSON() -> [String: Any] {
        var d: [String: Any] = ["v": 1, "agent": agent, "session": session, "event": kind.rawValue]
        d["ts"] = (ts ?? Date()).timeIntervalSince1970
        if let cwd { d["cwd"] = cwd }
        if let title { d["title"] = title }
        if let tool { d["tool"] = ["name": tool.name, "summary": tool.summary] }
        if let parent { d["parent"] = parent }
        if let detail { d["detail"] = detail }
        if let replyId { d["reply_id"] = replyId }
        if let message { d["message"] = message }
        if let pid { d["pid"] = Int(pid) }
        func json(_ t: Task) -> [String: Any] { ["id": t.id, "description": t.description, "type": t.type] }
        if let task { d["task"] = json(task) }
        if let tasks { d["tasks"] = tasks.map(json) }
        if let wakeups { d["wakeups"] = wakeups.map { ["id": $0.id, "schedule": $0.schedule] } }
        if let ask { d["ask"] = ask }
        return d
    }

    public func line() -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: toJSON(), options: []) else { return nil }
        data.append(0x0A)
        return data
    }

    static func string(_ v: Any) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
}
