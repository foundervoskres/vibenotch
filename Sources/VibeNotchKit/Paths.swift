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

    public static var claudeHome: URL {
        if let r = qaRoot { return r.appendingPathComponent("claude", isDirectory: true) }
        if let v = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !v.isEmpty { return URL(fileURLWithPath: v) }
        return home.appendingPathComponent(".claude", isDirectory: true)
    }
    public static var codexHome: URL {
        if let r = qaRoot { return r.appendingPathComponent("codex", isDirectory: true) }
        if let v = ProcessInfo.processInfo.environment["CODEX_HOME"], !v.isEmpty { return URL(fileURLWithPath: v) }
        return home.appendingPathComponent(".codex", isDirectory: true)
    }
    public static var deepseekHome: URL {
        if let r = qaRoot { return r.appendingPathComponent("deepseek", isDirectory: true) }
        return home.appendingPathComponent(".dsh", isDirectory: true)
    }

    public static func ensureSupportDirectory() {
        let fm = FileManager.default
        try? fm.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
    }
}
