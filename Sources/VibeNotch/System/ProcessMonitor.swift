import Darwin
import Foundation
import Observation

/// What loads the Mac, in one list: chats (everything an agent started, summed up per chat) and apps
/// (all their processes, like Activity Monitor; at most three) — each only from 5 % of the Mac's CPU or
/// 0.5 GB of memory, at most six lines, heaviest first. Read with libproc only while
/// the panel is open (a few ms), at the system monitor's own samples.
/// The order is sticky: a line takes a neighbour's place only when clearly ahead.
@MainActor
@Observable
final class ProcessMonitor {
    struct Group: Identifiable, Equatable {
        /// The app's name, or the chat's title.
        var name: String
        /// A chat: its session key (a click opens it) and agent (its icon).
        var chat: String? = nil
        var agent: String? = nil
        /// An app: its bundle, for its icon.
        var appPath: String? = nil
        /// A chat: the names of its processes, heaviest first ("node, swift-frontend").
        var processes: [String] = []
        var count: Int
        /// Share of the whole Mac's CPU, 0…1.
        var cpu: Double
        /// Bytes (`phys_footprint`, Activity Monitor's "Memory").
        var memory: Double
        var id: String { chat ?? "app\u{1}" + name }
        /// How heavy, on either axis: 1 at a floor.
        var load: Double { max(cpu / ProcessMonitor.cpuFloor, memory / ProcessMonitor.memoryFloor) }
    }

    /// A chat whose agent's processes are watched.
    struct Owner: Equatable { var key: String; var title: String; var agent: String }

    /// From this share of the whole Mac's CPU (the ring's scale, 5-second average), or this much memory,
    /// a chat or an app is worth a line. What is shown stays down to 80 % of it.
    nonisolated static let cpuFloor = 0.05
    nonisolated static let memoryFloor = 0.5 * 1_073_741_824

    private(set) var top: [Group] = []
    /// Load summed up: the user's processes outside `top` (`others`), and all of them (`mine`). The rest
    /// of what the Mac reports is macOS itself, whose processes cannot be read.
    struct Sum: Equatable { var count = 0; var cpu = 0.0; var memory = 0.0 }
    private(set) var others = Sum()
    private(set) var mine = Sum()
    /// What uses the most CPU right now (the process name for a chat): named when the Mac runs hot.
    private(set) var hottest: String?
    /// Chats' agent processes by pid: whatever runs under one was started by that chat.
    @ObservationIgnored var owners: () -> [Int32: Owner] = { [:] }
    @ObservationIgnored private var running = false
    @ObservationIgnored private let queue = DispatchQueue(label: "vibenotch.processes", qos: .utility)
    @ObservationIgnored private let sampler = ProcessSampler()
    @ObservationIgnored private var sampling = false
    @ObservationIgnored private var demo = false

    func showDemo() {
        demo = true
        stop()
        let gb = 1_073_741_824.0
        top = [Group(name: "Checkout redesign", chat: "claude-code:r1", agent: "claude-code", processes: ["swift-frontend", "swift-build"],
                     count: 5, cpu: 0.31, memory: 0.9 * gb),
               Group(name: "Claude", appPath: "/Applications/Claude.app", count: 9, cpu: 0.06, memory: 1.9 * gb),
               Group(name: "Safari", appPath: "/System/Cryptexes/App/System/Applications/Safari.app", count: 6, cpu: 0.01, memory: 1.4 * gb),
               Group(name: "Payments migration", chat: "claude-code:r4", agent: "claude-code", processes: ["node"],
                     count: 2, cpu: 0.07, memory: 0.4 * gb)]
        hottest = "swift-frontend"
        others = Sum(count: 14, cpu: 0.03, memory: 3.1 * gb)
        mine = Sum(count: 18, cpu: 0.48, memory: 7.7 * gb)
    }

    func start() {
        guard !demo, !running else { return }
        running = true
    }

    /// The system monitor took a sample.
    func tick() { if running { sample() } }

    func stop() {
        guard running else { return }
        running = false
        let sampler = sampler
        queue.async { sampler.reset() }
        // Numbers from minutes ago are not shown next time.
        if !demo { top = []; hottest = nil; others = Sum(); mine = Sum() }
    }

    private func sample() {
        guard !sampling else { return }
        sampling = true
        Stats.add("procSamples")
        let owners = owners(), sampler = sampler
        queue.async {
            let groups = sampler.sample(owners: owners)
            DispatchQueue.main.async {
                self.sampling = false
                guard self.running else { return }
                let top = Self.pick(groups, after: self.top)
                if top != self.top { self.top = top }
                let shown = Set(top.map(\.id))
                func sum(_ gs: [Group]) -> Sum { Sum(count: gs.count, cpu: gs.reduce(0) { $0 + $1.cpu }, memory: gs.reduce(0) { $0 + $1.memory }) }
                let others = sum(groups.filter { !shown.contains($0.id) }), mine = sum(groups)
                if others != self.others { self.others = others }
                if mine != self.mine { self.mine = mine }
                let hot = groups.max { $0.cpu < $1.cpu }.map { $0.processes.first ?? $0.name }
                if hot != self.hottest { self.hottest = hot }
            }
        }
    }
}

extension ProcessMonitor {
    /// The list: chats and up to three apps, each from a floor; at most six lines — the lightest go,
    /// apps first. Heaviest first, without shuffling on noise: what was shown keeps its place unless
    /// another one is clearly ahead (10 % per place, for the first three places).
    nonisolated static func pick(_ groups: [Group], after shown: [Group]) -> [Group] {
        func place(_ g: Group) -> Int? { shown.firstIndex { $0.id == g.id } }
        var apps = 0
        var list = groups.filter { $0.load >= (place($0) != nil ? 0.8 : 1) }
            .map { g in (g, g.load * (1 + 0.1 * (place(g).map { Double(max(0, 3 - $0)) } ?? 0))) }
            .sorted { $0.1 > $1.1 }.map(\.0)
            .filter { g in
                guard g.chat == nil else { return true }
                apps += 1
                return apps <= 3
            }
        while list.count > 6 {
            if let i = list.lastIndex(where: { $0.chat == nil }) { list.remove(at: i) } else { list.removeLast() }
        }
        return list
    }
}

/// The libproc part; used only on the monitor's queue (and in tests).
final class ProcessSampler: @unchecked Sendable {
    private struct Key: Hashable { var pid: pid_t; var start: UInt64 }
    /// CPU time so far: the process's own, and what its children that have ended used.
    private struct Used { var ppid: pid_t; var own: UInt64; var ended: UInt64 }
    private var last: [Key: Used] = [:]
    private var lastAt: UInt64 = 0
    /// App (or process) name and app bundle by process: paths are read once per process.
    private var names: [Key: (name: String, app: String?)] = [:]
    private let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var t = mach_timebase_info()
        mach_timebase_info(&t)
        return (UInt64(max(1, t.numer)), UInt64(max(1, t.denom)))
    }()

    func reset() { last = [:]; names = [:]; lastAt = 0 }

    func sample(owners: [Int32: ProcessMonitor.Owner]) -> [ProcessMonitor.Group] {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }

        struct Proc { var key: Key; var name: String; var used: Used; var memory: UInt64 }
        var procs: [Proc] = []
        var parent: [pid_t: pid_t] = [:]
        for pid in pids.prefix(Int(count)) where pid > 0 {
            // Processes of other users (root, system daemons) cannot be read: left out.
            var usage = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard ok == 0 else { continue }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            let key = Key(pid: pid, start: info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec)
            var name = withUnsafeBytes(of: &info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if name.isEmpty { name = withUnsafeBytes(of: &info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
            func ns(_ ticks: UInt64) -> UInt64 { ticks &* timebase.numer / timebase.denom }
            procs.append(Proc(key: key, name: name,
                              used: Used(ppid: pid_t(info.pbi_ppid), own: ns(usage.ri_user_time &+ usage.ri_system_time),
                                         ended: ns(usage.ri_child_user_time &+ usage.ri_child_system_time)),
                              memory: usage.ri_phys_footprint))
            parent[pid] = pid_t(info.pbi_ppid)
        }

        let now = DispatchTime.now().uptimeNanoseconds
        let wall = lastAt > 0 && now > lastAt ? Double(now - lastAt) * cores : 0
        lastAt = now
        let before = last
        last = Dictionary(procs.map { ($0.key, $0.used) }, uniquingKeysWith: { a, _ in a })
        let counted = Self.endedBeforeNow(before: before.map { ($0.key.pid, $0.value.ppid, $0.value.own &+ $0.value.ended, last[$0.key] != nil) },
                                          alive: Set(procs.map(\.key.pid)))
        var groups: [String: ProcessMonitor.Group] = [:]
        var chatLoad: [String: [String: Double]] = [:]
        for p in procs {
            // A process not seen before started since: all its time is new.
            let was = before[p.key]
            func share(_ now: UInt64, _ then: UInt64) -> Double { wall > 0 && now > then ? Double(now - then) / wall : 0 }
            let cpu = share(p.used.own, was?.own ?? 0)
            // Children that ran and ended between two samples (compilers) are never seen: their time is in the
            // process that started them, less what was counted while they were seen.
            let ended = share(p.used.ended, (was?.ended ?? 0) &+ (counted[p.key.pid] ?? 0))
            // A chat: all its processes in one line. Else the app they belong to.
            var g: ProcessMonitor.Group
            if let o = owners.isEmpty ? nil : owner(p.key.pid, parent, owners) {
                g = groups[o.key] ?? .init(name: o.title, chat: o.key, agent: o.agent, count: 0, cpu: 0, memory: 0)
                chatLoad[o.key, default: [:]][p.name, default: 0] += cpu * 100 + Double(p.memory) / 1_073_741_824
            } else {
                let app = appName(p.key, p.name)
                g = groups["app\u{1}" + app.name] ?? .init(name: app.name, appPath: app.app, count: 0, cpu: 0, memory: 0)
            }
            g.count += 1
            g.cpu += cpu
            g.memory += Double(p.memory)
            // What an agent's children used is the chat's, like the children themselves.
            if ended > 0, let o = owners[p.key.pid], g.chat != o.key {
                groups[o.key, default: .init(name: o.title, chat: o.key, agent: o.agent, count: 0, cpu: 0, memory: 0)].cpu += ended
            } else {
                g.cpu += ended
            }
            groups[g.id] = g
        }
        for (key, byName) in chatLoad { groups[key]?.processes = byName.sorted { $0.value > $1.value }.map(\.key) }
        names = names.filter { last[$0.key] != nil }
        return Array(groups.values)
    }

    /// Processes seen last time and gone now, summed up by the nearest process above them still alive: their
    /// time up to then was counted already, and has now moved into that one's "ended children".
    static func endedBeforeNow(before: [(pid: pid_t, ppid: pid_t, cpu: UInt64, alive: Bool)], alive: Set<pid_t>) -> [pid_t: UInt64] {
        let parent = Dictionary(before.map { ($0.pid, $0.ppid) }, uniquingKeysWith: { a, _ in a })
        var out: [pid_t: UInt64] = [:]
        for p in before where !p.alive {
            var up = p.ppid
            for _ in 0..<16 where up > 1 && !alive.contains(up) { up = parent[up] ?? 0 }
            if up > 1 { out[up, default: 0] &+= p.cpu }
        }
        return out
    }

    /// The chat whose agent this process runs under.
    /// The agent itself is not something it started: the walk begins at the parent.
    private func owner(_ pid: pid_t, _ parent: [pid_t: pid_t], _ owners: [Int32: ProcessMonitor.Owner]) -> ProcessMonitor.Owner? {
        guard var p = parent[pid], p > 1 else { return nil }
        for _ in 0..<16 {
            if let o = owners[p] { return o }
            guard let up = parent[p], up > 1 else { return nil }
            p = up
        }
        return nil
    }

    /// The outermost app bundle the executable lives in ("Claude" for all its helpers), else the process name.
    private func appName(_ key: Key, _ fallback: String) -> (name: String, app: String?) {
        if let n = names[key] { return n }
        var buf = [CChar](repeating: 0, count: 4096)
        var found: (name: String, app: String?) = (fallback, nil)
        if proc_pidpath(key.pid, &buf, UInt32(buf.count)) > 0, let app = Self.app(path: String(cString: buf)) { found = app }
        names[key] = found
        return found
    }

    /// The app an executable belongs to: one an app keeps in its Application Support folder (Claude's
    /// agents: `…/Application Support/Claude/claude-code/…/claude.app`) is that app's, when it is in
    /// /Applications; Claude Code in a terminal (its file is named after the version); else the outermost app
    /// bundle it lives in.
    static func app(path: String, installed: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> (name: String, app: String?)? {
        if let r = path.range(of: "/Library/Application Support/") {
            let folder = String(path[r.upperBound...].prefix { $0 != "/" })
            let bundle = "/Applications/\(folder).app"
            if !folder.isEmpty, installed(bundle) { return (folder, bundle) }
        }
        if path.contains("/claude/versions/") { return ("Claude Code", nil) }
        guard let r = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<r.lowerBound]) + ".app"
        let app = URL(fileURLWithPath: bundle).deletingPathExtension().lastPathComponent
        return app.isEmpty ? nil : (app, bundle)
    }
}
