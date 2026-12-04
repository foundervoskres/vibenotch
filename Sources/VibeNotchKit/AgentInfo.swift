/// The agents VibeNotch knows by name (the `agent` field of every event) and their desktop apps.
/// Events from any other agent name work too: shown always, under its own name.
public enum AgentInfo {
    public static let claude = "claude-code"
    public static let codex = "codex"
    public static let known = [claude, codex]

    public static func shortName(_ agent: String) -> String {
        switch agent {
        case claude: return "Claude"
        case codex: return "Codex"
        default: return agent.prefix(1).uppercased() + agent.dropFirst()
        }
    }

    /// Desktop apps that host each agent.
    public static func appBundleIds(_ agent: String) -> [String] {
        switch agent {
        case claude: return ["com.anthropic.claudefordesktop"]
        case codex: return ["com.openai.codex", "com.openai.chat"]
        default: return []
        }
    }

    public static let allBundleIds: Set<String> = Set(known.flatMap(appBundleIds))

    /// Agents tied to a desktop app are only shown while that app runs; others always.
    public static func hasApp(_ agent: String) -> Bool { !appBundleIds(agent).isEmpty }
}
