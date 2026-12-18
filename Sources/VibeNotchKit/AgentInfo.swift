/// The agents VibeNotch knows by name (the `agent` field of every event) and their desktop apps.
/// Events from any other agent name work too: shown always, under its own name.
public enum AgentInfo {
    public static let claude = "claude-code"
    public static let codex = "codex"
    public static let deepseek = "deepseek"
    public static let known = [claude, codex, deepseek]

    public static func shortName(_ agent: String) -> String {
        switch agent {
        case claude: return "Claude"
        case codex: return "Codex"
        case deepseek: return "DeepSeek"
        default: return agent.prefix(1).uppercased() + agent.dropFirst()
        }
    }

    /// Desktop apps that host each agent.
    public static func appBundleIds(_ agent: String) -> [String] {
        switch agent {
        case claude: return ["com.anthropic.claudefordesktop"]
        case codex: return ["com.openai.codex", "com.openai.chat"]
        case deepseek: return ["com.deepseek.dsh"]
        default: return []
        }
    }

    public static let allBundleIds: Set<String> = Set(known.flatMap(appBundleIds))

    /// Agents tied to a desktop app are only shown while that app runs; others always.
    public static func hasApp(_ agent: String) -> Bool { !appBundleIds(agent).isEmpty }
}
