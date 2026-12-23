import CoreServices
import Foundation

/// Thin wrapper over FSEvents with per-file events. The process sleeps until the kernel reports a change.
/// A folder that does not exist yet is fine: it is reported from the moment it appears.
final class FSEventWatcher {
    typealias Handler = ([(path: String, flags: FSEventStreamEventFlags)]) -> Void

    private var stream: FSEventStreamRef?
    private let handler: Handler
    private let queue: DispatchQueue

    init?(paths: [String], latency: TimeInterval, queue: DispatchQueue, handler: @escaping Handler) {
        self.handler = handler
        self.queue = queue

        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, pathsPtr, flagsPtr, _ in
            guard let info else { return }
            let me = Unmanaged<FSEventWatcher>.fromOpaque(info).takeUnretainedValue()
            let cfPaths = Unmanaged<CFArray>.fromOpaque(pathsPtr).takeUnretainedValue() as NSArray
            var batch: [(String, FSEventStreamEventFlags)] = []
            batch.reserveCapacity(count)
            for i in 0..<count {
                if let p = cfPaths[i] as? String { batch.append((p, flagsPtr[i])) }
            }
            me.handler(batch.map { (path: $0.0, flags: $0.1) })
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
    }

    deinit { stop() }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }
}

/// Reads only the bytes appended to files since the last read, line by line.
/// What is read of an agent's history when VibeNotch starts (or first sees an older file): a rolling
/// window, never "since midnight", and only the end of each file — the chat's last state and answer.
/// When and whether a chat is shown comes from the agent's app, so nothing depends on reading more.
enum History {
    static let window: TimeInterval = 12 * 3600
    static let tailBytes: UInt64 = 2 << 20
    static var cutoff: [UInt8] { JSONLine.cutoffBytes(Date().addingTimeInterval(-window)) }
}

final class TailReader {
    private(set) var offsets: [String: UInt64] = [:]
    private var partial: [String: Data] = [:]
    private var skip: Set<String> = []
    private let chunkSize = 1 << 20
    /// Lines longer than this are skipped (never interesting, and they would bloat memory).
    private let maxLine = 8 << 20

    func knows(_ path: String) -> Bool { offsets[path] != nil }

    func setOffset(_ path: String, _ offset: UInt64) {
        offsets[path] = offset
        partial[path] = nil
        skip.remove(path)
    }

    func forget(_ path: String) {
        offsets[path] = nil
        partial[path] = nil
        skip.remove(path)
    }

    /// Reads from near the end only: the last `History.tailBytes` (the line cut in half there is skipped).
    func startNearEnd(_ path: String, size: UInt64) {
        let start = size > History.tailBytes ? size - History.tailBytes : 0
        setOffset(path, start)
        if start > 0 { skip.insert(path) }
    }

    /// Calls `onLine` for each complete new line. Returns false if the file could not be opened.
    @discardableResult
    func readNew(_ path: String, onLine: (Data) -> Void) -> Bool {
        guard let fh = FileHandle(forReadingAtPath: path) else { forget(path); return false }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        var offset = offsets[path] ?? 0
        if size < offset { offset = 0; partial[path] = nil }  // truncated or replaced
        guard size > offset else { offsets[path] = offset; return true }
        try? fh.seek(toOffset: offset)

        var carry = partial[path] ?? Data()
        var skipping = skip.contains(path)
        while offset < size {
            let chunk: Data = autoreleasepool { (try? fh.read(upToCount: chunkSize)) ?? Data() }
            if chunk.isEmpty { break }
            offset += UInt64(chunk.count)
            var start = chunk.startIndex
            while let nl = chunk[start...].firstIndex(of: 0x0A) {
                if skipping {
                    skipping = false
                    carry.removeAll(keepingCapacity: false)
                } else if carry.isEmpty {
                    autoreleasepool { onLine(chunk[start..<nl]) }
                } else {
                    carry.append(chunk[start..<nl])
                    autoreleasepool { onLine(carry) }
                    carry.removeAll(keepingCapacity: false)
                }
                start = chunk.index(after: nl)
            }
            if start < chunk.endIndex, !skipping {
                carry.append(chunk[start...])
                if carry.count > maxLine { skipping = true; carry.removeAll(keepingCapacity: false) }
            }
        }
        Stats.add("bytesRead", Int(offset - (offsets[path] ?? 0)))
        offsets[path] = offset
        if skipping {
            skip.insert(path); partial[path] = nil
        } else {
            skip.remove(path); partial[path] = carry.isEmpty ? nil : carry
        }
        return true
    }
}

/// Watches process exit through kqueue (no polling).
final class ProcessWatcher {
    private var sources: [Int32: DispatchSourceProcess] = [:]
    /// One process may be the end of several chats (`/clear` in a terminal starts a new one in it).
    private var exits: [Int32: [() -> Void]] = [:]

    func watch(pid: Int32, onExit: @escaping () -> Void) {
        guard pid > 0 else { return }
        if kill(pid, 0) != 0 && errno == ESRCH { onExit(); return }
        exits[pid, default: []].append(onExit)
        guard sources[pid] == nil else { return }
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            sources.removeValue(forKey: pid)?.cancel()
            for exit in exits.removeValue(forKey: pid) ?? [] { exit() }
        }
        sources[pid] = src
        src.resume()
    }
}

enum JSONLine {
    @inline(__always)
    static func contains(_ line: Data, _ needle: [UInt8]) -> Bool {
        line.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress, raw.count >= needle.count else { return false }
            return needle.withUnsafeBytes { n in memmem(base, raw.count, n.baseAddress!, needle.count) != nil }
        }
    }

    @inline(__always)
    static func hasPrefix(_ line: Data, _ prefix: [UInt8]) -> Bool {
        guard line.count >= prefix.count else { return false }
        var i = line.startIndex
        for b in prefix { if line[i] != b { return false }; i = line.index(after: i) }
        return true
    }

    private static let timestampKey = Array(#""timestamp":""#.utf8)

    /// True when the line's ISO-8601 UTC `"timestamp"` is earlier than `cutoff`
    /// (bytes like "2026-11-26T16:00:00"). Compares bytes without parsing JSON.
    static func isOlder(_ line: Data, than cutoff: [UInt8], searchLimit: Int = .max) -> Bool {
        line.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            let window = min(raw.count, searchLimit)
            guard let hit = timestampKey.withUnsafeBytes({ memmem(base, window, $0.baseAddress!, timestampKey.count) }) else { return false }
            let start = UnsafeRawPointer(hit) - base + timestampKey.count
            guard start + cutoff.count <= raw.count else { return false }
            for i in 0..<cutoff.count {
                let b = raw[start + i]
                if b != cutoff[i] { return b < cutoff[i] }
            }
            return false
        }
    }

    /// Cutoff bytes for `isOlder`, in the UTC format agents write.
    static func cutoffBytes(_ date: Date) -> [UInt8] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return Array(f.string(from: date).utf8)
    }

    /// Value of the first `"key":"value"` string occurrence, found by byte search (no JSON parsing).
    static func stringValue(_ key: [UInt8], in line: Data, maxLength: Int = 128) -> String? {
        line.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress,
                  let hit = key.withUnsafeBytes({ memmem(base, raw.count, $0.baseAddress!, key.count) }) else { return nil }
            var i = UnsafeRawPointer(hit) - base + key.count
            let start = i
            while i < raw.count, raw[i] != 0x22, i - start < maxLength {
                if raw[i] == 0x5C { return nil }  // escapes: not worth handling here
                i += 1
            }
            guard i < raw.count, raw[i] == 0x22 else { return nil }
            return String(decoding: UnsafeRawBufferPointer(rebasing: raw[start..<i]), as: UTF8.self)
        }
    }

    /// Text between `<tag>` and `</tag>` (first occurrence, short values only), found by byte search.
    static func tagValue(_ tag: String, in line: Data, maxLength: Int = 128) -> String? {
        let open = Array("<\(tag)>".utf8), close = UInt8(ascii: "<")
        return line.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress,
                  let hit = open.withUnsafeBytes({ memmem(base, raw.count, $0.baseAddress!, open.count) }) else { return nil }
            let start = UnsafeRawPointer(hit) - base + open.count
            var i = start
            while i < raw.count, raw[i] != close, i - start < maxLength { i += 1 }
            guard i < raw.count, raw[i] == close, i > start else { return nil }
            return String(decoding: UnsafeRawBufferPointer(rebasing: raw[start..<i]), as: UTF8.self)
        }
    }

    static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// Parses "2026-11-27T06:36:39.393Z" (and "+00:00" offsets) without Foundation formatters / ICU.
    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        var u = Array(s.utf8)
        guard u.count >= 19, u[4] == 0x2D, u[7] == 0x2D, u[10] == 0x54 || u[10] == 0x20, u[13] == 0x3A, u[16] == 0x3A else { return nil }
        func num(_ a: Int, _ b: Int) -> Int? {
            var n = 0
            for i in a..<b { let d = Int(u[i]) - 48; guard (0...9).contains(d) else { return nil }; n = n * 10 + d }
            return n
        }
        guard let y = num(0, 4), let mo = num(5, 7), let d = num(8, 10), let h = num(11, 13), let mi = num(14, 16), let se = num(17, 19) else { return nil }
        var i = 19
        var frac = 0.0
        if i < u.count, u[i] == 0x2E {
            i += 1
            var scale = 0.1
            while i < u.count, (48...57).contains(u[i]) { frac += Double(u[i] - 48) * scale; scale /= 10; i += 1 }
        }
        var offset = 0
        if i < u.count, u[i] == 0x2B || u[i] == 0x2D {
            let sign = u[i] == 0x2B ? 1 : -1
            u.append(contentsOf: [0x30, 0x30, 0x30, 0x30, 0x30])
            let oh = num(i + 1, i + 3) ?? 0
            let om = (u[i + 3] == 0x3A ? num(i + 4, i + 6) : num(i + 3, i + 5)) ?? 0
            offset = sign * (oh * 3600 + om * 60)
        }
        var t = tm()
        t.tm_year = Int32(y - 1900); t.tm_mon = Int32(mo - 1); t.tm_mday = Int32(d)
        t.tm_hour = Int32(h); t.tm_min = Int32(mi); t.tm_sec = Int32(se)
        let secs = timegm(&t)
        return Date(timeIntervalSince1970: Double(secs - offset) + frac)
    }
}
