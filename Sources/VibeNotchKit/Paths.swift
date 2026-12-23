import Foundation

public enum VibeNotchPaths {
    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// `make qa`: VibeNotch's own folder and the agents' folders live in this one, nothing real is touched.
    static var qaRoot: URL? {
        ProcessInfo.processInfo.environment["VIBENOTCH_ROOT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// ~/Library/Application Support/VibeNotch
    public static var support: URL {
        if let r = qaRoot { return r.appendingPathComponent("support", isDirectory: true) }
        return home.appendingPathComponent("Library/Application Support/VibeNotch", isDirectory: true)
    }
    public static var socket: URL { support.appendingPathComponent("events.sock") }
    public static var backups: URL { support.appendingPathComponent("backups", isDirectory: true) }
    public static var bin: URL { support.appendingPathComponent("bin", isDirectory: true) }

    public static var claudeHome: URL { agentHome("claude", ".claude", variable: "CLAUDE_CONFIG_DIR") }
    public static var codexHome: URL { agentHome("codex", ".codex", variable: "CODEX_HOME") }
    public static var deepseekHome: URL { agentHome("deepseek", ".dsh") }

    /// The real folder behind a link (dotfiles kept in git): file events name real paths.
    private static func agentHome(_ name: String, _ folder: String, variable: String? = nil) -> URL {
        let set = variable.flatMap { ProcessInfo.processInfo.environment[$0] }.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let url = qaRoot?.appendingPathComponent(name, isDirectory: true) ?? set ?? home.appendingPathComponent(folder, isDirectory: true)
        guard let real = realpath(url.path, nil) else { return url }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    public static func ensureSupportDirectory() {
        let fm = FileManager.default
        try? fm.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
    }
}
