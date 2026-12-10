import Foundation
import VibeNotchKit

/// Installs / removes VibeNotch's hook entries in Claude's settings (Codex needs none: it is read from
/// its own files). Rules: back up first, merge (never overwrite other hooks), write atomically,
/// and on removal touch only entries whose command mentions `vibenotch-hook`.
enum HookInstaller {
    static var configURL: URL { VibeNotchPaths.claudeHome.appendingPathComponent("settings.json") }

    static let events = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                         "PostToolUseFailure", "PermissionRequest", "Notification", "Stop", "StopFailure", "SubagentStop"]

    static var isAgentPresent: Bool { FileManager.default.fileExists(atPath: VibeNotchPaths.claudeHome.path) }

    struct InstallError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static let marker = "vibenotch-hook"

    /// Stable location for the helper, independent of where VibeNotch.app lives.
    static var helperURL: URL { VibeNotchPaths.bin.appendingPathComponent("vibenotch-hook") }

    /// Does nothing, silently and with exit code 0, when the helper is gone (VibeNotch removed):
    /// leftover entries never show an error in the agent or slow it down.
    static func command(helper: String = helperURL.path) -> String {
        "[ -x '\(helper)' ] && '\(helper)' claude 2>/dev/null || true"
    }

    static func isInstalled() -> Bool {
        guard let root = try? load(configURL), let hooks = root["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { groups in
            ((groups as? [[String: Any]]) ?? []).contains { group in
                ((group["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String)?.contains(marker) == true }
            }
        }
    }

    static func install() throws {
        try installHelper()
        var root = try load(configURL) ?? [:]
        try backup()
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        hooks = strip(hooks)
        for event in events {
            var groups = (hooks[event] as? [[String: Any]]) ?? []
            groups.append(["hooks": [handler(event: event)]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        try save(root, to: configURL)
    }

    static func uninstall() throws {
        guard var root = try load(configURL) else { return }
        guard let hooks = root["hooks"] as? [String: Any] else { return }
        try backup()
        let cleaned = strip(hooks)
        root["hooks"] = cleaned.isEmpty ? nil : cleaned
        // If a backup taken before VibeNotch touched the file has exactly this content, put that file
        // back byte for byte (original formatting and key order); otherwise write the cleaned config.
        if let original = matchingBackup(content: root) {
            try original.write(to: configURL.resolvingSymlinksInPath(), options: .atomic)
        } else {
            try save(root, to: configURL)
        }
    }

    private static func matchingBackup(content: [String: Any]) -> Data? {
        let fm = FileManager.default
        let prefix = "claude-"
        let names = ((try? fm.contentsOfDirectory(atPath: VibeNotchPaths.backups.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }.sorted(by: >)
        for name in names {
            guard let data = fm.contents(atPath: VibeNotchPaths.backups.appendingPathComponent(name).path),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            var a = obj, b = content
            // An empty "hooks" object and no "hooks" key mean the same thing.
            if (a["hooks"] as? [String: Any])?.isEmpty == true { a["hooks"] = nil }
            if (b["hooks"] as? [String: Any])?.isEmpty == true { b["hooks"] = nil }
            if NSDictionary(dictionary: a).isEqual(to: b) { return data }
        }
        return nil
    }

    /// Every hook is async (never delays the agent) except PermissionRequest: an answer from the notch
    /// can only be returned by a synchronous hook. It waits at most ~61 s and exits at once when
    /// VibeNotch is not running.
    static func handler(event: String) -> [String: Any] {
        if event == "PermissionRequest" {
            return ["type": "command", "command": command(), "timeout": 90]
        }
        return ["type": "command", "command": command(), "async": true, "timeout": 5]
    }

    /// True when the installed entries differ from what this version writes (then they are refreshed).
    static func isOutdated() -> Bool {
        guard let root = try? load(configURL), let hooks = root["hooks"] as? [String: Any] else { return false }
        return isOutdated(hooks: hooks)
    }

    /// Any of our entries missing, duplicated or not exactly what this version writes (command, async, timeout).
    static func isOutdated(hooks: [String: Any]) -> Bool {
        for event in events {
            let ours = ((hooks[event] as? [[String: Any]]) ?? []).flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
                .filter { ($0["command"] as? String)?.contains(marker) == true }
            guard ours.count == 1, let h = ours.first else { return true }
            if !NSDictionary(dictionary: h).isEqual(to: handler(event: event)) { return true }
        }
        return false
    }

    // MARK: Internals

    private static func strip(_ hooks: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { out[event] = value; continue }
            let kept: [[String: Any]] = groups.compactMap { group in
                guard let hs = group["hooks"] as? [[String: Any]] else { return group }
                let remaining = hs.filter { ($0["command"] as? String)?.contains(marker) != true }
                if remaining.isEmpty { return nil }
                var g = group; g["hooks"] = remaining; return g
            }
            if !kept.isEmpty { out[event] = kept }
        }
        return out
    }

    private static func load(_ url: URL) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let obj = try? JSONSerialization.jsonObject(with: data), let dict = obj as? [String: Any] else {
            throw InstallError(message: "\(url.path) is not valid JSON; left untouched.")
        }
        return dict
    }

    private static func save(_ root: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Through a symlink (dotfiles): write the file it points to, keeping the link. The rest of the file
        // keeps its key order and text: only VibeNotch's own entries change.
        let target = url.resolvingSymlinksInPath()
        let old = (try? Data(contentsOf: target)).flatMap(OrderedJSON.parse)
        var data = Data(OrderedJSON.make(root, like: old).text().utf8)
        data.append(0x0A)
        try data.write(to: target, options: .atomic)
    }

    private static func backup() throws {
        let src = configURL
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: VibeNotchPaths.backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let base = "claude-\(src.lastPathComponent.replacingOccurrences(of: ".json", with: ""))-\(f.string(from: Date()))"
        // Never overwrite an earlier backup (two changes within the same moment get distinct names).
        var dst = VibeNotchPaths.backups.appendingPathComponent(base + ".json")
        var n = 1
        while fm.fileExists(atPath: dst.path) {
            dst = VibeNotchPaths.backups.appendingPathComponent("\(base)-\(n).json"); n += 1
        }
        // The file itself: copying a symlink (dotfiles) would only point back at the live config.
        try fm.copyItem(at: src.resolvingSymlinksInPath(), to: dst)
    }

    /// Copies the bundled helper to Application Support so hooks keep working if the app moves.
    static func installHelper() throws {
        let fm = FileManager.default
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/vibenotch-hook")
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("vibenotch-hook")
        guard let src = [bundled, sibling].first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            throw InstallError(message: "vibenotch-hook helper not found next to the app.")
        }
        try fm.createDirectory(at: VibeNotchPaths.bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = VibeNotchPaths.bin.appendingPathComponent("vibenotch-hook.tmp")
        try? fm.removeItem(at: tmp)
        try fm.copyItem(at: src, to: tmp)
        unquarantine(tmp)
        if fm.fileExists(atPath: helperURL.path) {
            _ = try fm.replaceItemAt(helperURL, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: helperURL)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)
    }

    /// Homebrew quarantines what it installs, and nobody approves an update the panel made: macOS then checks
    /// VibeNotch again on every launch, and at login, before the check can be made, refuses to open it.
    /// Running, VibeNotch has passed that check, so what it runs from stops being quarantined.
    static func unquarantine(_ url: URL) {
        let name = "com.apple.quarantine"
        guard getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0 else { return }
        let inside = FileManager.default.enumerator(atPath: url.path)?.compactMap { $0 as? String } ?? []
        for path in [url.path] + inside.map({ url.path + "/" + $0 }) { removexattr(path, name, XATTR_NOFOLLOW) }
    }

    /// Keeps the installed helper in sync with the running app version.
    /// Also puts the helper back if it was deleted while the hooks stayed.
    static func refreshHelperIfInstalled() {
        guard isInstalled() else { return }
        try? installHelper()
        // Entries written by an older version: rewrite only ours (with a backup, like any change).
        if isOutdated() { try? install() }
    }
}
