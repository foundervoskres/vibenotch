import Foundation

/// The agent's plan for its turn (its task list), read from the tool call that sets it:
/// Claude app `mcp__ccd_turn__update_plan`, Claude Code `TodoWrite`, Codex `update_plan`, or a
/// Markdown checklist in a Codex message (the Codex app writes its task list that way).
public struct AgentPlan: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case pending, active, done }

    public struct Step: Equatable, Sendable {
        public var text: String
        /// What the agent says while doing it ("Running tests"), if it says.
        public var activeText: String?
        public var status: Status
        public init(_ text: String, _ status: Status, activeText: String? = nil) {
            self.text = text; self.status = status; self.activeText = activeText
        }
    }

    /// One call: the whole list, or a move along it (Claude app only).
    public enum Update: Equatable, Sendable {
        case replace([Step])
        /// Steps (0-based) done, the one that starts, then `advance`: the step in progress is done and the
        /// next pending one starts. By the app's own rules: a start leaves the other steps in progress.
        case move(done: [Int] = [], start: Int? = nil, advance: Bool = false)
    }

    public var steps: [Step]
    public init(steps: [Step] = []) { self.steps = steps }

    /// The step in progress, the first one when there are several.
    public var current: Int? { steps.firstIndex { $0.status == .active } }

    public func applying(_ u: Update) -> AgentPlan {
        var s = steps
        switch u {
        case .replace(let list):
            s = list
        case .move(let done, let start, let advance):
            for i in done where s.indices.contains(i) { s[i].status = .done }
            if let st = start, s.indices.contains(st) { s[st].status = .active }
            guard advance else { break }
            let i = s.firstIndex { $0.status == .active }
            if let i { s[i].status = .done }
            // The next one after it, else one skipped earlier.
            let after = i.map { $0 + 1 } ?? 0
            if let n = s[after...].firstIndex(where: { $0.status == .pending }) ?? s.firstIndex(where: { $0.status == .pending }) {
                s[n].status = .active
            }
        }
        return AgentPlan(steps: s)
    }

    /// The update a tool call makes, or nil (not a plan tool, or a format VibeNotch does not know).
    public static func update(tool: String, input: [String: Any]) -> Update? {
        switch tool {
        case "mcp__ccd_turn__update_plan":
            if let items = input["items"] as? [[String: Any]] { return steps(items, text: "content").map(Update.replace) }
            let done = (input["done"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue }.map { $0 - 1 } ?? []
            let start = (input["start"] as? NSNumber).map { $0.intValue - 1 }
            let advance = (input["advance"] as? Bool) == true
            return advance || start != nil || !done.isEmpty ? .move(done: done, start: start, advance: advance) : nil
        case "TodoWrite":
            return (input["todos"] as? [[String: Any]]).flatMap { steps($0, text: "content", active: "activeForm") }.map(Update.replace)
        case "update_plan":
            return (input["plan"] as? [[String: Any]]).flatMap { steps($0, text: "step") }.map(Update.replace)
        default:
            return nil
        }
    }

    /// A Markdown checklist (`- [ ] …` / `- [x] …`, two items or more): checked — done, the first
    /// unchecked — in progress, the rest — to do. Nil when the text has no such list.
    public static func checklist(_ text: String) -> [Step]? {
        var out: [Step] = []
        for line in text.split(separator: "\n").prefix(200) {
            let l = line.drop { $0 == " " || $0 == "\t" }
            guard l.count > 6, l.first == "-" || l.first == "*" else { continue }
            let rest = l.dropFirst().drop { $0 == " " }
            guard rest.count > 4, rest.first == "[", rest.dropFirst(2).first == "]" else { continue }
            let mark = rest.dropFirst().first!
            guard mark == " " || mark == "x" || mark == "X" else { continue }
            let t = rest.dropFirst(3).trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            out.append(Step(String(t.prefix(200)), mark == " " ? .pending : .done))
            if out.count == 40 { break }
        }
        guard out.count >= 2 else { return nil }
        if let i = out.firstIndex(where: { $0.status == .pending }) { out[i].status = .active }
        return out
    }

    private static func steps(_ items: [[String: Any]], text: String, active: String? = nil) -> [Step]? {
        var out: [Step] = []
        for item in items.prefix(40) {
            guard let t = item[text] as? String, !t.isEmpty, let raw = item["status"] as? String else { return nil }
            let status: Status
            switch raw {
            case "pending": status = .pending
            case "in_progress": status = .active
            case "completed": status = .done
            default: return nil
            }
            let a = active.flatMap { item[$0] as? String }.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
            out.append(Step(String(t.prefix(200)), status, activeText: a))
        }
        return out
    }
}
