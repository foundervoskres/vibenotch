import AppKit
import Foundation
import VibeNotchKit

/// Watches one file with a kqueue vnode source (no polling). Survives atomic replace (rename + new file).
final class FileObserver {
    private let path: String
    private let queue: DispatchQueue
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var appearance: FSEventWatcher?
    private var pending = false

    init(path: String, queue: DispatchQueue, onChange: @escaping () -> Void) {
        self.path = path
        self.queue = queue
        self.onChange = onChange
        queue.async { self.arm() }
    }

    private func arm() {
        source?.cancel()
        source = nil
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { waitForFile(); return }
        // May run inside the appearance watcher's own callback: release it on the next turn of the queue.
        if let a = appearance { appearance = nil; queue.async { withExtendedLifetime(a) {} } }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete], queue: queue)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            let replaced = !src.data.intersection([.rename, .delete]).isEmpty
            self.schedule()
            if replaced { self.queue.asyncAfter(deadline: .now() + 0.5) { self.arm() } }
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    /// The file does not exist (yet): FSEvents on its folder says when it appears — no polling.
    private func waitForFile() {
        guard appearance == nil else { return }
        let dir = (path as NSString).deletingLastPathComponent
        appearance = FSEventWatcher(paths: [dir], latency: 1, queue: queue) { [weak self] batch in
            guard let self, batch.contains(where: { $0.path == self.path }),
                  FileManager.default.fileExists(atPath: self.path) else { return }
            self.arm()
            self.schedule()
        }
    }

    /// Coalesces bursts of writes into one callback.
    private func schedule() {
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.pending = false
            self?.onChange()
        }
    }
}

/// Chats pinned in Claude's sidebar (read-only). Codex pins come with its chat state (`threads.is_pinned`).
final class PinsSource {
    private let queue = DispatchQueue(label: "vibenotch.pins", qos: .utility)
    private var observers: [FileObserver] = []
    private var claude: Set<String> = []
    private let deliver: (Set<String>) -> Void

    static var claudeConfig: String {
        VibeNotchPaths.home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json").path
    }

    init(deliver: @escaping (Set<String>) -> Void) { self.deliver = deliver }

    func start() {
        queue.async { [self] in
            readClaude(); publish()
            observers = [FileObserver(path: Self.claudeConfig, queue: queue) { [weak self] in self?.readClaude(); self?.publish() }]
        }
    }

    private func publish() {
        let all = claude
        DispatchQueue.main.async { self.deliver(all) }
    }

    /// Claude's sidebar "Pinned" section: `preferences.epitaxyPrefs["starred-local-code-sessions"] = ["local_…"]`.
    private func readClaude() {
        guard let data = FileManager.default.contents(atPath: Self.claudeConfig),
              let j = JSONLine.object(data),
              let prefs = j["preferences"] as? [String: Any],
              let epitaxy = prefs["epitaxyPrefs"] as? [String: Any] else { claude = []; return }
        claude = Set((epitaxy["starred-local-code-sessions"] as? [String]) ?? [])
    }
}

/// Which agents' desktop apps are running — via NSWorkspace notifications, no polling.
@MainActor
final class AppPresence {
    private let onChange: (Set<String>) -> Void
    private var observers: [NSObjectProtocol] = []

    var onFront: ((Set<String>) -> Void)?

    /// Which agents' app is in front right now (activation notifications, no polling).
    func reportFront() {
        let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        onFront?(Set(AgentInfo.known.filter { a in id.map { AgentInfo.appBundleIds(a).contains($0) } ?? false }))
    }

    init(onChange: @escaping (Set<String>) -> Void) {
        self.onChange = onChange
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportFront() }
        })
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let id = app.bundleIdentifier, AgentInfo.allBundleIds.contains(id) else { return }
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    func refresh() {
        var running = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, !app.isTerminated else { continue }
            for agent in AgentInfo.known where AgentInfo.appBundleIds(agent).contains(id) { running.insert(agent) }
        }
        // Agents without a desktop app (other CLIs speaking the protocol) are always shown.
        onChange(running)
    }
}

/// Opens the exact chat in the agent's app, falling back to activating the app.
enum DeepLink {
    /// Set by the app: opening a chat from the notch counts as reading it (fallback read rule).
    @MainActor static var onOpen: ((AgentSession) -> Void)?
    /// Off in the gallery: its chats are made up.
    @MainActor static var opensApps = true

    @MainActor
    static func open(_ s: AgentSession) {
        onOpen?(s)
        guard opensApps else { return }
        if let url = url(for: s), NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
            return
        }
        for id in AgentInfo.appBundleIds(s.agent) {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                app.activate()
                return
            }
        }
    }

    /// A scheduled task's own page in Claude's Scheduled section (its schedule, settings and runs).
    @MainActor
    static func openScheduledTask(_ id: String) {
        guard opensApps, let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "claude://claude.ai/epitaxy/scheduled/\(encoded)") else { return }
        NSWorkspace.shared.open(url)
    }

    static func url(for s: AgentSession) -> URL? {
        switch s.agent {
        case AgentInfo.claude:
            guard let host = s.hostId ?? claudeHostId(forCLISession: s.sessionId) else { return nil }
            s.hostId = host
            return URL(string: "claude://claude.ai/epitaxy/\(host)")
        case AgentInfo.codex:
            return URL(string: "codex://threads/\(s.sessionId)")
        default:
            return nil
        }
    }

    /// Claude desktop keeps `claude-code-sessions/<…>/<…>/local_<id>.json` with `cliSessionId`.
    static func claudeHostId(forCLISession sid: String) -> String? {
        let root = VibeNotchPaths.home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }
        let needle = Data("\"cliSessionId\":\"\(sid)\"".utf8)
        for case let url as URL in e where url.lastPathComponent.hasPrefix("local_") && url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.range(of: needle) != nil else { continue }
            return url.deletingPathExtension().lastPathComponent
        }
        return nil
    }
}
