import Darwin
import Foundation

struct ListeningPort: Identifiable, Hashable {
    var port: Int
    var pid: Int32
    var process: String
    /// The chat whose background task started this server, if any.
    var chat: String? = nil
    var taskKey: String? = nil
    var taskId: String? = nil
    /// What it is in words (see `PortScanner.label`): a service's name, or the folder it runs in.
    var name: String = ""
    /// The repository that folder is part of, when it is not the repository itself.
    var project: String? = nil
    /// A known database or cache: nothing to open in a browser.
    var service = false
    /// Not a service macOS itself runs (`brew services`): stopped, that one is started again at once.
    var stoppable = true
    /// The command line, for the tooltip.
    var command: String? = nil
    var startedAt: Date? = nil
    /// Bytes (`phys_footprint`, as in the Mac's load lines).
    var memory: Double = 0
    var id: String { "\(port)-\(pid)" }
}

/// Lists TCP listeners of development processes via libproc (no lsof subprocess): anything whose
/// executable is not inside an app bundle — dev servers, CLI databases — and not part of macOS.
/// Apps (Figma, MongoDB Compass, …) and system helpers are left out. Run only while the panel is open.
enum PortScanner {
    typealias Owners = [Int32: (key: String, id: String, title: String)]

    /// `owners`: pids of chats' background task processes; a listener under one of them is labelled with that chat.
    static func scan(owners: Owners = [:]) -> [ListeningPort] {
        let myPid = getpid()
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }

        var out: [ListeningPort] = []
        for pid in pids.prefix(Int(count)) where pid > 0 && pid != myPid {
            let ports = ProcessTree.listeningPorts(pid)
            guard !ports.isEmpty else { continue }
            // A server a chat started is shown whatever it is.
            let owner = owners.isEmpty ? nil : self.owner(of: pid, in: owners)
            guard owner != nil || isDevProcess(pid) else { continue }
            let name = processName(pid)
            let what = label(process: name, cwd: ProcessTree.cwd(pid)) { FileManager.default.fileExists(atPath: $0 + "/.git") }
            let command = ProcessTree.arguments(pid).map { args in
                ([URL(fileURLWithPath: args[0]).lastPathComponent] + args.dropFirst()).joined(separator: " ")
            }
            for port in ports {
                out.append(ListeningPort(port: port, pid: pid, process: name,
                                         chat: owner?.title, taskKey: owner?.key, taskId: owner?.id,
                                         name: what.name, project: what.project, service: what.service,
                                         stoppable: !what.service || ProcessTree.parent(of: pid) != nil,
                                         command: command.map { String($0.prefix(200)) },
                                         startedAt: ProcessTree.startTime(pid), memory: ProcessTree.footprint(pid)))
            }
        }
        // Several processes on one port (uvicorn --reload, gunicorn, nginx): the parent is the server.
        let held = Set(out.map(\.id))
        out.removeAll { p in ProcessTree.parent(of: p.pid).map { held.contains("\(p.port)-\($0)") } ?? false }
        // Servers started by chats first: they are the ones the user is working with.
        return out.sorted { ($0.chat == nil ? 1 : 0, $0.port) < ($1.chat == nil ? 1 : 0, $1.port) }
    }

    /// Databases and caches people run locally, by their process name.
    static let services = ["redis-server": "Redis", "mongod": "MongoDB", "postgres": "PostgreSQL", "mysqld": "MySQL",
                           "mariadbd": "MariaDB", "memcached": "Memcached"]

    /// What a listener is, in words: a known service by its name; else the folder it runs in, with the
    /// repository it belongs to when the folder is inside one (a monorepo's `backend`); else the process.
    static func label(process: String, cwd: String?, isRepo: (String) -> Bool) -> (name: String, project: String?, service: Bool) {
        if let s = services[process] { return (s, nil, true) }
        let home = NSHomeDirectory()
        guard let cwd, cwd != "/", cwd != home, !cwd.hasPrefix("/opt/homebrew"), !cwd.hasPrefix("/usr/") else { return (process, nil, false) }
        let url = URL(fileURLWithPath: cwd)
        var dir = url.deletingLastPathComponent()
        for _ in 0..<6 where dir.path != home && dir.path != "/" {
            if isRepo(dir.path) { return (url.lastPathComponent, dir.lastPathComponent, false) }
            dir = dir.deletingLastPathComponent()
        }
        return (url.lastPathComponent, nil, false)
    }

    /// The task process this one runs under (itself or an ancestor).
    static func owner(of pid: pid_t, in owners: Owners) -> (key: String, id: String, title: String)? {
        var p: pid_t? = pid
        for _ in 0..<10 {
            guard let cur = p else { return nil }
            if let o = owners[cur] { return o }
            p = ProcessTree.parent(of: cur)
        }
        return nil
    }

    /// Not inside a `.app` bundle and not a macOS binary.
    static func isDevProcess(_ pid: pid_t) -> Bool {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return false }
        let path = String(cString: buf)
        if path.contains(".app/"), !path.contains("/Python.app/") { return false }   // Python itself is one
        for system in ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"] where path.hasPrefix(system) {
            return false
        }
        return true
    }

    static func processName(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        if n > 0 { return String(cString: buf) }
        return "pid \(pid)"
    }

    /// Sends SIGTERM. Returns false if the process could not be signalled.
    static func terminate(_ pid: Int32) -> Bool { kill(pid, SIGTERM) == 0 }
}
