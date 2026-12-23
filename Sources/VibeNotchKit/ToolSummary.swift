import Foundation

/// Builds a short, secret-free label for a tool call, e.g. "Edit src/auth.ts" or "Bash: npm test".
public enum ToolSummary {
    /// `AskUserQuestion`'s input: the first question (and "+N" for the others).
    public static func question(_ input: Any?) -> String? {
        let qs = ((input as? [String: Any])?["questions"] as? [[String: Any]]) ?? []
        guard var text = qs.first?["question"] as? String, !text.isEmpty else { return nil }
        if qs.count > 1 { text += "  +\(qs.count - 1)" }
        return text
    }

    public static func summarize(tool: String, input: [String: Any]?, cwd: String?) -> String {
        let input = input ?? [:]
        func rel(_ p: String) -> String { relativePath(p, cwd: cwd) }

        if tool.hasPrefix("mcp__") {
            let parts = tool.split(separator: "_", omittingEmptySubsequences: true)
            // mcp__server__tool → ["mcp", "server", "tool"] (servers/tools may contain "_")
            let comps = tool.components(separatedBy: "__")
            if comps.count >= 3 { return clip("\(comps[1]).\(comps[2...].joined(separator: "__"))") }
            return clip(parts.dropFirst().joined(separator: "."))
        }
        switch tool {
        case "AskUserQuestion":
            // What is asked, not the tool's name: a row waiting on it reads as the question.
            return question(input).map { clip($0, 300) } ?? tool
        case "ExitPlanMode":
            // A plan waiting for approval: its title (the first line, without the heading's #).
            let title = (input["plan"] as? String)?.split(separator: "\n").lazy
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces)) }
                .first { !$0.isEmpty }
            return title.map { clip("Plan: " + $0) } ?? "Plan"
        case "Bash", "BashOutput", "PowerShell", "shell", "exec_command", "local_shell", "unified_exec":
            if let c = commandString(input["command"] ?? input["cmd"]) { return clip("Bash: " + firstLine(c), 60 + 6) }
            return tool
        case "Edit", "Write", "MultiEdit", "Read", "NotebookEdit", "NotebookRead":
            if let p = (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String { return clip("\(tool) \(rel(p))") }
            return tool
        case "Grep", "Glob":
            if let p = input["pattern"] as? String { return clip("\(tool) \(firstLine(p))") }
            return tool
        case "WebFetch":
            if let u = input["url"] as? String, let host = URL(string: u)?.host { return "WebFetch \(host)" }
            return tool
        case "WebSearch":
            return "WebSearch"
        case "Task", "Agent":
            if let d = input["description"] as? String { return clip("Agent: \(d)") }
            return "Agent"
        case "apply_patch":
            if let patch = (input["input"] ?? input["patch"] ?? input["command"]) as? String,
               let file = PatchStats.files(in: patch).first { return clip("Edit \(rel(file))") }
            return "Edit"
        default:
            return clip(tool)
        }
    }

    /// The exact thing a permission request is about, in full: the command, the path, the URL, or else
    /// the plain values of the input as "key: value" lines — never raw JSON.
    public static func detail(tool: String, input: [String: Any]?) -> String? {
        guard let input else { return nil }
        if tool == "ExitPlanMode", let plan = input["plan"] as? String { return plan }
        if let c = commandString(input["command"] ?? input["cmd"]) { return c }
        if let p = (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String { return p }
        if let u = input["url"] as? String { return u }
        // Keys starting with "_" are the agent app's own (Claude adds "_approval"), not what the agent asked.
        let values = input.keys.sorted().filter { !$0.hasPrefix("_") }.compactMap { k -> (String, String)? in
            switch input[k] {
            case let s as String where !s.isEmpty: return (k, firstLine(s))
            case let n as NSNumber: return (k, CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : "\(n)")
            default: return nil
            }
        }
        // A single value speaks for itself; several are told apart by their keys.
        if values.count == 1 { return String(values[0].1.prefix(600)) }
        let lines = values.map { "\($0.0): \($0.1)" }
        return lines.isEmpty ? nil : String(lines.prefix(4).joined(separator: "\n").prefix(600))
    }

    public static func commandString(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let a = v as? [String] {
            // ["bash", "-lc", "npm test"] → "npm test"
            if a.count >= 3, ["-lc", "-c"].contains(a[1]) { return a[2...].joined(separator: " ") }
            return a.joined(separator: " ")
        }
        return nil
    }

    public static func relativePath(_ p: String, cwd: String?) -> String {
        var path = p
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? path }
        if let cwd, !cwd.isEmpty {
            let base = cwd.hasSuffix("/") ? cwd : cwd + "/"
            if path.hasPrefix(base) { return String(path.dropFirst(base.count)) }
        }
        let home = NSHomeDirectory() + "/"
        if path.hasPrefix(home) { return "~/" + path.dropFirst(home.count) }
        return path
    }

    static func firstLine(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(t.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first ?? Substring(t))
    }

    static func clip(_ s: String, _ n: Int = 80) -> String {
        s.count <= n ? s : String(s.prefix(n - 1)) + "…"
    }
}

public enum ReplyText {
    /// The first line of an agent's message that says something, without markdown decoration: headings
    /// ("## Summary"), lines that are bold all through ("**What changes:**") and checklist items are
    /// skipped — unless there is nothing else.
    public static func firstLine(_ text: String) -> String? {
        var fallback: String?
        for raw in text.split(separator: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { continue }
            guard let l = clean(trimmed) else { continue }
            // A checklist item ("- [x] Ran the tests") is a status, not the answer: used only if there is nothing else.
            let checklist = trimmed.range(of: #"^[-*] \[[ xX]\] "#, options: .regularExpression) != nil
            let heading = checklist || trimmed.hasPrefix("#")
                || (trimmed.hasPrefix("**") && (trimmed.hasSuffix("**") || trimmed.hasSuffix("**:")) && trimmed.count > 4
                    && !trimmed.dropFirst(2).dropLast(3).contains("**"))
            if !heading { return l }
            if fallback == nil { fallback = l }
        }
        return fallback
    }

    /// What is kept of an answer: its beginning and, of a long one, also its last line, where it may ask something.
    public static func kept(_ text: String) -> String {
        guard text.count > 2000 else { return text }
        let last = text.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return text.prefix(2000) + "\n" + last.suffix(300)
    }

    /// The question a message ends with, if its last line asks one ("Which colour should the button be?"):
    /// the agent is waiting for an answer. Nil otherwise.
    public static func endingQuestion(_ text: String) -> String? {
        guard let last = text.split(separator: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              let l = clean(last.trimmingCharacters(in: .whitespaces)), l.hasSuffix("?") || l.hasSuffix("？") else { return nil }
        return l
    }

    private static func clean(_ line: String) -> String? {
        var l = line
        while let f = l.first, "#>*-•".contains(f) { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
        // A checklist item: "[x] Done thing" → "Done thing".
        for box in ["[ ] ", "[x] ", "[X] "] where l.hasPrefix(box) { l = String(l.dropFirst(4)) }
        if let dot = l.firstIndex(of: "."), l[..<dot].allSatisfy(\.isNumber), !l[..<dot].isEmpty {
            l = String(l[l.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
        }
        for m in ["**", "__", "`"] { l = l.replacingOccurrences(of: m, with: "") }
        // [text](url) → text
        l = l.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        return l.isEmpty ? nil : String(l.prefix(300))
    }
}

/// Reads Codex-style and unified patches.
public enum PatchStats {
    /// Files mentioned in a Codex `apply_patch` envelope or a unified diff.
    public static func files(in patch: String) -> [String] {
        var out: [String] = []
        for line in patch.split(separator: "\n") {
            for prefix in ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "+++ b/"] where line.hasPrefix(prefix) {
                out.append(String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
            }
        }
        return out
    }
}
