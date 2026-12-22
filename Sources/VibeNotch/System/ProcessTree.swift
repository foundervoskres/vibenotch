import Darwin
import Foundation

/// Read-only questions about processes, answered with libproc (no subprocesses).
enum ProcessTree {
    static func children(of pid: pid_t) -> [pid_t] {
        var buf = [pid_t](repeating: 0, count: 256)
        let n = proc_listchildpids(pid, &buf, Int32(buf.count * MemoryLayout<pid_t>.size))
        return n > 0 ? Array(buf.prefix(Int(n))).filter { $0 > 0 } : []
    }

    /// The process and everything under it (bounded).
    static func tree(_ root: pid_t, limit: Int = 64) -> [pid_t] {
        var out = [root], i = 0
        while i < out.count, out.count < limit {
            out.append(contentsOf: children(of: out[i]).prefix(limit - out.count))
            i += 1
        }
        return out
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let p = pid_t(info.pbi_ppid)
        return p > 1 ? p : nil
    }

    /// The folder a process runs in.
    static func cwd(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// The command line a process was started with (`KERN_PROCARGS2`); nil for other users' processes.
    static func arguments(_ pid: pid_t) -> [String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }       // the executable's path
        while i < size, buf[i] == 0 { i += 1 }       // its padding
        var args: [String] = []
        while i < size, args.count < min(argc, 32) {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args.isEmpty ? nil : args
    }

    static func startTime(_ pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
    }

    /// Memory in bytes, as Activity Monitor counts it (`phys_footprint`).
    static func footprint(_ pid: pid_t) -> Double {
        var usage = rusage_info_v2()
        let r = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return r == 0 ? Double(usage.ri_phys_footprint) : 0
    }

    /// Path of the file a process writes its standard output to.
    static func stdoutPath(_ pid: pid_t) -> String? {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, 1, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvip.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// Claude Code runs a background command as a direct child of the agent's process, with its
    /// output going to `…/tasks/<task id>.output`.
    static func taskProcess(agent: pid_t, taskId: String) -> pid_t? {
        let suffix = "/tasks/\(taskId).output"
        return children(of: agent).first { stdoutPath($0)?.hasSuffix(suffix) == true }
    }

    /// The background commands an agent's process runs now, by task id.
    static func taskIds(agent: pid_t) -> [String] {
        children(of: agent).compactMap(stdoutPath).filter { $0.contains("/tasks/") && $0.hasSuffix(".output") }
            .map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
    }

    /// TCP ports the process listens on.
    static func listeningPorts(_ pid: pid_t) -> [Int] {
        let fdSize = MemoryLayout<proc_fdinfo>.size
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / fdSize + 8)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * fdSize))
        guard got > 0 else { return [] }
        var ports: [Int] = []
        for fd in fds.prefix(Int(got) / fdSize) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var si = socket_fdinfo()
            let r = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, Int32(MemoryLayout<socket_fdinfo>.size))
            guard r == Int32(MemoryLayout<socket_fdinfo>.size), si.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = si.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            if port > 0, !ports.contains(port) { ports.append(port) }
        }
        return ports
    }

    /// Ports anything in the process's tree listens on.
    static func treePorts(_ root: pid_t) -> [Int] {
        Array(Set(tree(root).flatMap(listeningPorts))).sorted()
    }
}
