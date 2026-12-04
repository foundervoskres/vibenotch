import Foundation

/// Opt-in counters for profiling (`VIBENOTCH_STATS=1`): printed to stderr once a minute.
enum Stats {
    static let enabled = ProcessInfo.processInfo.environment["VIBENOTCH_STATS"] == "1"
    nonisolated(unsafe) private static var counters: [String: Int] = [:]
    private static let lock = NSLock()

    static func add(_ key: String, _ n: Int = 1) {
        guard enabled else { return }
        lock.lock(); counters[key, default: 0] += n; lock.unlock()
    }

    static func flush() {
        guard enabled else { return }
        lock.lock(); let c = counters; counters = [:]; lock.unlock()
        let line = c.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        FileHandle.standardError.write(Data("[stats \(Date())] \(line)\n".utf8))
    }
}
