import AppKit
import Observation

/// Listening ports, scanned only while the panel is open (every 10 s).
@MainActor
@Observable
final class PortsModel {
    private(set) var ports: [ListeningPort] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let queue = DispatchQueue(label: "vibenotch.ports", qos: .utility)
    @ObservationIgnored private var scanning = false
    /// Chats' background task processes, so a server can say which chat started it.
    @ObservationIgnored var owners: () -> PortScanner.Owners = { [:] }
    /// Every scan's result (servers found under background tasks).
    @ObservationIgnored var onScan: (([ListeningPort]) -> Void)?

    @ObservationIgnored var demo = false
    func showDemoPorts() {
        demo = true
        stop()
        let now = Date()
        ports = [ListeningPort(port: 5173, pid: 1002, process: "node", chat: "Payments migration", taskKey: "claude-code:demo",
                               name: "web", project: "shop", command: "vite --port 5173", startedAt: now.addingTimeInterval(-19 * 60), memory: 95e6),
                 ListeningPort(port: 3000, pid: 1001, process: "node", name: "api", project: "shop", command: "node dist/main.js",
                               startedAt: now.addingTimeInterval(-3 * 3600), memory: 180e6),
                 ListeningPort(port: 6379, pid: 1003, process: "redis-server", name: "Redis", service: true, command: "redis-server 127.0.0.1:6379",
                               startedAt: now.addingTimeInterval(-4 * 86400), memory: 1.2e6)]
    }

    func start() {
        guard !demo else { return }
        refresh()
        guard timer == nil else { return }
        let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        guard !scanning, !demo else { return }
        scanning = true
        let owners = owners()
        queue.async {
            let found = PortScanner.scan(owners: owners)
            DispatchQueue.main.async {
                self.scanning = false
                guard !self.demo else { return }
                self.onScan?(found)
                if found != self.ports { self.ports = found }
            }
        }
    }

    func open(_ p: ListeningPort) {
        if let url = URL(string: "http://localhost:\(p.port)") { NSWorkspace.shared.open(url) }
    }

    func confirmStop(_ p: ListeningPort) {
        guard Self.ask(L.t("stop.confirm.title"), String(format: L.t("stop.confirm.body"), p.process, p.pid, p.port)) else { return }
        _ = PortScanner.terminate(p.pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.refresh() }
    }

    /// A chat's background command, stopped from its row after the same kind of question as a port:
    /// the command and everything it started (npm's node, a watcher's children), deepest first.
    static func confirmStop(command: String, pid: Int32) {
        guard ask(L.t("task.stop.title"), String(format: L.t("task.stop.body"), command, pid)) else { return }
        for p in ProcessTree.tree(pid).reversed() { _ = PortScanner.terminate(p) }
    }

    /// Stop or Cancel, asked from the open panel, which floats over ordinary windows and does not close
    /// while the question is open: so the question has to be above it.
    private static func ask(_ title: String, _ body: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.alertStyle = .warning
        alert.addButton(withTitle: L.t("stop"))
        alert.addButton(withTitle: L.t("cancel"))
        let window = alert.window
        let above = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        // `runModal` puts the window back on the ordinary alerts' level, under the panel: raised again
        // once it has, just before the window shows.
        let raised = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: nil) { _ in
            MainActor.assumeIsolated { if window.level != above { window.level = above } }
        }
        defer { NotificationCenter.default.removeObserver(raised) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
