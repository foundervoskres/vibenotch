import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Fire-and-forget writer for the VibeNotch event socket.
/// Never throws, never blocks for more than `timeoutMs`.
public enum SocketClient {
    @discardableResult
    public static func send(_ payload: Data, to path: String = VibeNotchPaths.socket.path, timeoutMs: Int32 = 200) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: timeoutMs * 1000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        // Unix-socket connect() is immediate: it fails at once when nobody listens.
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return false }

        var sent = 0
        let ok = payload.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Bool in
            guard let base = buf.baseAddress else { return false }
            while sent < buf.count {
                let n = write(fd, base + sent, buf.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
        return ok
    }

    /// Sends one event and waits for answers on the same connection:
    /// VibeNotch must say `hold` within `ackTimeout` (else nil — nobody is listening), then the final
    /// answer (`allow` / `deny` / `none`) within `answerTimeout`. Never longer.
    public static func request(_ event: AgentEvent, ackTimeout: Double = 1, answerTimeout: Double = 600,
                               path: String = VibeNotchPaths.socket.path) -> String? {
        guard let line = event.line() else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: bytes); raw[bytes.count] = 0 }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { return nil }
        let wrote = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard wrote == line.count else { return nil }

        var pending = ""
        func readLine(timeout: Double) -> String? {
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                if let nl = pending.firstIndex(of: "\n") {
                    let l = String(pending[..<nl]); pending = String(pending[pending.index(after: nl)...]); return l
                }
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { return nil }
                var tv = timeval(tv_sec: Int(left), tv_usec: Int32((left - Double(Int(left))) * 1_000_000))
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                var buf = [UInt8](repeating: 0, count: 256)
                let n = read(fd, &buf, buf.count)
                if n <= 0 { return nil }
                pending += String(decoding: buf[0..<n], as: UTF8.self)
            }
        }
        guard readLine(timeout: ackTimeout) == "hold" else { return nil }
        return readLine(timeout: answerTimeout)
    }

    @discardableResult
    public static func send(_ events: [AgentEvent]) -> Bool {
        var data = Data()
        for e in events { if let l = e.line() { data.append(l) } }
        guard !data.isEmpty else { return false }
        return send(data)
    }
}
