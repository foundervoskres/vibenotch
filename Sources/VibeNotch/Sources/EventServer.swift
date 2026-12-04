import Darwin
import Foundation
import VibeNotchKit

/// Listens on `~/Library/Application Support/VibeNotch/events.sock` for NDJSON protocol events.
/// Fully event-driven: dispatch sources wake us only when a client connects or writes.
final class EventServer {
    private let queue = DispatchQueue(label: "vibenotch.socket", qos: .userInitiated)
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32: (DispatchSourceRead, Data)] = [:]
    private let deliver: ([AgentEvent]) -> Void
    private let maxLine = 64 << 10
    /// Clients waiting for an answer (permission requests): reply id → fd.
    private var waiting: [String: Int32] = [:]
    /// The waiting client went away (the hook gave up): reply id.
    var onReplyGone: ((String) -> Void)?

    init(deliver: @escaping ([AgentEvent]) -> Void) { self.deliver = deliver }

    func start() {
        queue.async { self.open() }
    }

    private func open() {
        VibeNotchPaths.ensureSupportDirectory()
        let path = VibeNotchPaths.socket.path
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: bytes); raw[bytes.count] = 0 }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let oldMask = umask(0o177)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(oldMask)
        guard ok == 0, listen(fd, 16) == 0 else { close(fd); return }
        chmod(path, 0o600)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listenFD = fd

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptAll() }
        src.resume()
        acceptSource = src
    }

    private func acceptAll() {
        while true {
            let c = accept(listenFD, nil, nil)
            if c < 0 { break }
            // Only accept peers running as the same user.
            var uid: uid_t = 0, gid: gid_t = 0
            if getpeereid(c, &uid, &gid) != 0 || uid != getuid() { close(c); continue }
            _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK)
            var on: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let src = DispatchSource.makeReadSource(fileDescriptor: c, queue: queue)
            src.setEventHandler { [weak self] in self?.readClient(c) }
            src.setCancelHandler { close(c) }
            clients[c] = (src, Data())
            src.resume()
            // Clients that never close get dropped after 5 s (90 s if they wait for an answer).
            queue.asyncAfter(deadline: .now() + 5) { [weak self, weak src] in
                guard let self, let src, let cur = self.clients[c], cur.0 === src else { return }
                if self.waiting.values.contains(c) {
                    self.queue.asyncAfter(deadline: .now() + 85) { [weak self, weak src] in
                        guard let self, let src, let cur = self.clients[c], cur.0 === src else { return }
                        self.drop(c)
                    }
                    return
                }
                self.drop(c)
            }
        }
    }

    private func readClient(_ c: Int32) {
        guard let (src, buf0) = clients[c] else { return }
        var buf = buf0
        var tmp = [UInt8](repeating: 0, count: 16 << 10)
        var eof = false
        while true {
            let n = read(c, &tmp, tmp.count)
            if n > 0 { buf.append(contentsOf: tmp[0..<n]) }
            else if n == 0 { eof = true; break }
            else { if errno != EAGAIN && errno != EWOULDBLOCK { eof = true }; break }
            if buf.count > maxLine * 4 { eof = true; break }
        }
        var events: [AgentEvent] = []
        while let nl = buf.firstIndex(of: 0x0A) {
            let line = buf[buf.startIndex..<nl]
            if line.count <= maxLine, let j = JSONLine.object(Data(line)), let e = AgentEvent(json: j) { events.append(e) }
            buf.removeSubrange(buf.startIndex...nl)
        }
        if eof, !buf.isEmpty, buf.count <= maxLine, let j = JSONLine.object(buf), let e = AgentEvent(json: j) { events.append(e) }
        for e in events { if let id = e.replyId { waiting[id] = c } }
        if !events.isEmpty { deliver(events) }
        if eof { drop(c) } else { clients[c] = (src, buf) }
        _ = src
    }

    private func drop(_ c: Int32) {
        guard let (src, _) = clients.removeValue(forKey: c) else { return }
        for (id, fd) in waiting where fd == c {
            waiting[id] = nil
            DispatchQueue.main.async { self.onReplyGone?(id) }
        }
        src.cancel()
    }

    /// Writes an answer line to a waiting client. `final` closes the connection.
    func reply(_ id: String, _ answer: String, final: Bool) {
        queue.async {
            guard let c = self.waiting[id] else { return }
            let line = Array((answer + "\n").utf8)
            _ = line.withUnsafeBytes { write(c, $0.baseAddress, $0.count) }
            if final {
                self.waiting[id] = nil
                self.drop(c)
            }
        }
    }
}
