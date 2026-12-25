import Foundation

/// Translates native agent hook payloads into protocol events.
/// Diffs, tests and token usage are deliberately *not* produced here: the app reads
/// them from the agents' own files, so producing them twice would double-count.
public enum HookAdapters {
    public static func claude(_ j: [String: Any]) -> AgentEvent? {
        guard let session = j["session_id"] as? String, let name = j["hook_event_name"] as? String else { return nil }
        let cwd = j["cwd"] as? String
        func ev(_ k: AgentEvent.Kind) -> AgentEvent { AgentEvent(agent: AgentInfo.claude, session: session, kind: k, ts: Date(), cwd: cwd) }

        switch name {
        case "SessionStart":
            var e = ev(.sessionStart); e.title = j["session_title"] as? String; return e
        case "SessionEnd":
            return ev(.sessionEnd)
        case "UserPromptSubmit":
            var e = ev(.turnStart); e.title = j["session_title"] as? String
            // Not only the user's words: a Monitor's event or a finished command comes as a prompt too, in a tag.
            e.message = (j["prompt"] as? String).flatMap { $0.hasPrefix("<") ? nil : String($0.prefix(300)) }
            return e
        case "PreToolUse":
            // Tools of a subagent (it may run in the background) are not the parent chat working.
            guard let tool = j["tool_name"] as? String, j["agent_id"] == nil else { return nil }
            if let q = question(ev(.inputRequest), tool, j["tool_input"]) { return q }
            var e = ev(.toolStart)
            e.tool = .init(name: tool, summary: ToolSummary.summarize(tool: tool, input: j["tool_input"] as? [String: Any], cwd: cwd))
            return e
        case "PostToolUse", "PostToolUseFailure":
            guard j["agent_id"] == nil else { return nil }
            var e = ev(.toolEnd)
            if let tool = j["tool_name"] as? String { e.tool = .init(name: tool, summary: tool) }
            if name == "PostToolUse" { e.task = claudeTask(j) }
            return e
        case "SubagentStop":
            guard let id = j["agent_id"] as? String else { return nil }
            var e = ev(.taskEnd)
            e.task = .init(id: id, description: "", type: "subagent")
            return e
        case "PermissionRequest":
            // A question is answered in the app, never with Allow / Deny: the chat just waits for the user.
            if let tool = j["tool_name"] as? String, let q = question(ev(.inputRequest), tool, j["tool_input"]) { return q }
            // The app allows this by itself at once, to ask in its own dialog.
            if let tool = j["tool_name"] as? String, asksInItsApp(tool) { return nil }
            var e = ev(.permissionRequest)
            if let tool = j["tool_name"] as? String {
                let input = j["tool_input"] as? [String: Any]
                e.tool = .init(name: tool, summary: ToolSummary.summarize(tool: tool, input: input, cwd: cwd))
                e.message = e.tool?.summary
                e.detail = ToolSummary.detail(tool: tool, input: input)
            }
            return e
        case "Notification":
            let type = j["notification_type"] as? String ?? ""
            switch type {
            case "permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input":
                var e = ev(type == "permission_prompt" ? .permissionRequest : .inputRequest)
                e.message = j["message"] as? String
                return e
            default:
                return nil
            }
        case "Stop":
            // The parent's Stop ends the turn; it lists what is still running in the background.
            // Only work the agent waits for counts: the list's monitors include the app's own (e.g. an
            // artifact's live updates), which may stay open for hours after the chat is done. A Monitor the
            // agent started itself is known from its tool call and ends with its own notice.
            var e = ev(.turnEnd)
            e.message = (j["last_assistant_message"] as? String).map(ReplyText.kept)
            if let list = j["background_tasks"] as? [[String: Any]] {
                e.tasks = list.filter { !finished.contains(($0["status"] as? String) ?? "") && awaited.contains(($0["type"] as? String) ?? "shell") }.prefix(50).compactMap { t in
                    guard let id = AgentEvent.string(t["id"] as Any) else { return nil }
                    let type = (t["type"] as? String) ?? "shell"
                    // A command reads as itself (first line); other work by its description.
                    let command = (t["command"] as? String).map(ToolSummary.firstLine)
                    let desc = t["description"] as? String
                    let text = (type == "shell" ? command ?? desc : desc ?? command) ?? ""
                    return .init(id: id, description: String(text.prefix(120)), type: type)
                }
            }
            // Timers that will wake the session (CronCreate, ScheduleWakeup, /loop); their prompts are not kept.
            if let list = j["session_crons"] as? [[String: Any]] { e.wakeups = list.prefix(50).compactMap(AgentEvent.wakeup) }
            return e
        case "StopFailure":
            var e = ev(.turnError)
            e.message = (j["error"] as? String).map { $0.replacingOccurrences(of: "_", with: " ") }
            return e
        default:
            return nil
        }
    }

    /// A script's run (`claude -p`, the SDK): nobody can open it or answer it, and the chat that started it shows
    /// as working anyway. Started from a chat, it takes over the app's entrypoint, but Claude's registry names no
    /// desktop chat for it.
    public static func isScriptRun(entrypoint: String?, hostId: String?) -> Bool {
        entrypoint?.hasPrefix("sdk-") == true || (entrypoint == "claude-desktop" && hostId == nil)
    }

    /// The same for the hook, from the environment Claude gives it: its registry entry, or else (none any more, at
    /// the end) the entrypoint alone.
    public static func isScriptRun(environment env: [String: String], sessions: URL = VibeNotchPaths.claudeHome.appendingPathComponent("sessions")) -> Bool {
        let entry = env["CLAUDE_PID"].flatMap { try? Data(contentsOf: sessions.appendingPathComponent("\($0).json")) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        guard let entry, let entrypoint = entry["entrypoint"] as? String else { return env["CLAUDE_CODE_ENTRYPOINT"]?.hasPrefix("sdk-") == true }
        return isScriptRun(entrypoint: entrypoint, hostId: entry["hostSessionId"] as? String)
    }

    /// Claude Code asks for a permission in its own dialog (the desktop app) or prompt (a terminal) while the
    /// hook waits, and takes whichever answer comes first. Elsewhere (`claude -p` in a script) nobody would be
    /// asked, and the hook would only hold the run up.
    public static func canAnswer(entrypoint: String?) -> Bool { entrypoint == "claude-desktop" || entrypoint == "cli" }

    /// What the hook prints for an answer from the notch; nil decides nothing.
    public static func permissionOutput(_ answer: String?, to request: [String: Any]) -> String? {
        var decision: [String: Any]
        switch answer {
        case "allow":
            decision = ["behavior": "allow"]
            // A plan is approved only with its input handed back; other tools keep theirs (one that must be
            // allowed in the app itself would fail with it, instead of still asking there).
            if request["tool_name"] as? String == "ExitPlanMode" { decision["updatedInput"] = request["tool_input"] ?? [String: Any]() }
        case "deny":
            decision = ["behavior": "deny", "message": "Denied by the user from the VibeNotch notch."]
        default:
            return nil
        }
        let output = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision] as [String: Any]]
        return (try? JSONSerialization.data(withJSONObject: output, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Claude desktop's own tools that ask the user for access (to an app, the screen, a site) in the app's
    /// dialog: to Claude Code they are tools at work, so no hook says that the chat waits.
    public static func asksInItsApp(_ tool: String) -> Bool {
        tool.hasPrefix("mcp__") && ["request_access", "request_full_control"].contains(tool.components(separatedBy: "__").last)
    }

    /// `AskUserQuestion`: the first question (and "+N" for the others).
    static func question(_ e: AgentEvent, _ tool: String, _ input: Any?) -> AgentEvent? {
        guard tool == "AskUserQuestion" else { return nil }
        var e = e
        e.ask = ToolSummary.question(input).map { String($0.prefix(300)) }
        return e
    }

    private static let awaited: Set<String> = ["shell", "subagent", "workflow"]
    private static let finished: Set<String> = ["completed", "failed", "killed", "stopped", "cancelled", "error"]

    /// A background command (`run_in_background`), a background subagent or a Monitor started by this tool call.
    static func claudeTask(_ j: [String: Any]) -> AgentEvent.Task? {
        let input = j["tool_input"] as? [String: Any] ?? [:]
        let response = j["tool_response"] as? [String: Any] ?? [:]
        let desc = input["description"] as? String
        switch j["tool_name"] as? String {
        case "Bash", "PowerShell":
            guard let id = response["backgroundTaskId"] as? String else { return nil }
            // Named as Claude names it: its description, else the command.
            let text = desc ?? ToolSummary.commandString(input["command"]).map(ToolSummary.firstLine) ?? ""
            return .init(id: id, description: String(text.prefix(120)), type: "shell")
        case "Agent", "Task":
            guard (response["status"] as? String) == "async_launched", let id = response["agentId"] as? String else { return nil }
            return .init(id: id, description: String((desc ?? "").prefix(120)), type: "subagent")
        case "Monitor":
            // The agent watches something and wakes on each event: work it waits for, like a command.
            guard let id = response["taskId"] as? String else { return nil }
            return .init(id: id, description: String((desc ?? "").prefix(120)), type: "monitor")
        default:
            return nil
        }
    }
}
