import Foundation

/// The latest value of one key in a LevelDB folder (Chromium's Local Storage), read without a library
/// and without the lock: the write-ahead `.log` files and the `.ldb` tables are scanned for the key and
/// the entry with the highest sequence number wins. Read-only; a file of an unknown shape is skipped.
/// Tables never change once written, so what each one holds is remembered by its name.
final class LevelDBValue {
    let dir: String
    private let key: [UInt8]
    private var tables: [String: Entry?] = [:]

    struct Entry: Equatable { var seq: UInt64; var value: [UInt8]? }   // nil value: deleted

    init(dir: String, keySuffix: String) {
        self.dir = dir
        self.key = Array(keySuffix.utf8)
    }

    /// The current value, or nil when the key is absent or deleted.
    func read() -> [UInt8]? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        var best: Entry?
        func take(_ e: Entry?) { if let e, e.seq >= (best?.seq ?? 0) { best = e } }
        for n in names where n.hasSuffix(".ldb") || n.hasSuffix(".sst") {
            if tables[n] == nil {
                let data = FileManager.default.contents(atPath: dir + "/" + n).map { [UInt8]($0) } ?? []
                // Read while it is being written, its end is not there yet: again next time.
                guard data.suffix(8).elementsEqual(Self.end) else { continue }
                tables[n] = .some(Self.table(data, key))
            }
            take(tables[n] ?? nil)
        }
        tables = tables.filter { names.contains($0.key) }
        for n in names where n.hasSuffix(".log") {
            if let d = FileManager.default.contents(atPath: dir + "/" + n) { take(Self.log([UInt8](d), key)) }
        }
        return best?.value
    }

    /// The last bytes of every finished table.
    private static let end: [UInt8] = [0x57, 0xfb, 0x80, 0x8b, 0x24, 0x75, 0x47, 0xdb]

    // MARK: Write-ahead log: 32 KB blocks of records (crc 4, length 2, type 1) carrying write batches.

    static func log(_ d: [UInt8], _ key: [UInt8]) -> Entry? {
        var best: Entry?
        var batch: [UInt8] = []
        var i = 0
        while i + 7 <= d.count {
            let left = 32768 - i % 32768
            if left < 7 { i += left; continue }
            let len = Int(d[i + 4]) | Int(d[i + 5]) << 8, type = d[i + 6]
            let start = i + 7
            guard start + len <= d.count else { break }
            if type == 0 { i += left; continue }   // zero padding
            let frag = d[start..<start + len]
            switch type {
            case 1: batch = Array(frag); best = newer(best, Self.batch(batch, key))
            case 2: batch = Array(frag)
            case 3: batch += frag
            case 4: batch += frag; best = newer(best, Self.batch(batch, key))
            default: break
            }
            i = start + len
        }
        return best
    }

    /// A write batch: sequence 8, count 4, then records (1 put / 0 delete, key, value).
    static func batch(_ b: [UInt8], _ key: [UInt8]) -> Entry? {
        guard b.count >= 12 else { return nil }
        var seq: UInt64 = 0
        for k in 0..<8 { seq |= UInt64(b[k]) << (8 * UInt64(k)) }
        var p = 12, best: Entry?, n: UInt64 = 0
        while p < b.count {
            let tag = b[p]; p += 1
            guard let k = slice(b, &p) else { break }
            var v: ArraySlice<UInt8>?
            if tag == 1 { guard let s = slice(b, &p) else { break }; v = s } else if tag != 0 { break }
            if k.elementsEqual(key) || k.reversed().starts(with: key.reversed()) {
                best = Entry(seq: seq + n, value: v.map(Array.init))
            }
            n += 1
        }
        return best
    }

    // MARK: Table: blocks (optionally snappy-compressed) found through the index block in the footer.

    static func table(_ d: [UInt8], _ key: [UInt8]) -> Entry? {
        guard d.count >= 48 else { return nil }
        var p = d.count - 48
        guard varint(d, &p) != nil, varint(d, &p) != nil,       // metaindex handle
              let io = varint(d, &p), let isz = varint(d, &p),
              let index = block(d, Int(io), Int(isz)) else { return nil }
        var best: Entry?
        for (_, handle) in entries(index) {
            var q = 0
            guard let o = varint(handle, &q), let s = varint(handle, &q), let data = block(d, Int(o), Int(s)) else { continue }
            for (k, v) in entries(data) where k.count >= 8 {
                let user = k.dropLast(8)
                guard user.reversed().starts(with: key.reversed()) else { continue }
                var tagged: UInt64 = 0
                for (j, x) in k.suffix(8).enumerated() { tagged |= UInt64(x) << (8 * UInt64(j)) }
                best = newer(best, Entry(seq: tagged >> 8, value: tagged & 0xff == 1 ? v : nil))
            }
        }
        return best
    }

    private static func block(_ d: [UInt8], _ off: Int, _ size: Int) -> [UInt8]? {
        guard off >= 0, size >= 0, off + size + 1 <= d.count else { return nil }
        let raw = Array(d[off..<off + size])
        switch d[off + size] {
        case 0: return raw
        case 1: return snappy(raw)
        default: return nil
        }
    }

    /// Key / value pairs of a block (prefix-compressed keys; the restart array at the end is skipped).
    private static func entries(_ b: [UInt8]) -> [([UInt8], [UInt8])] {
        guard b.count >= 4 else { return [] }
        let restarts = Int(b[b.count - 4]) | Int(b[b.count - 3]) << 8 | Int(b[b.count - 2]) << 16 | Int(b[b.count - 1]) << 24
        let end = b.count - 4 - 4 * restarts
        guard end >= 0 else { return [] }
        var out: [([UInt8], [UInt8])] = [], last: [UInt8] = [], p = 0
        while p < end {
            guard let shared = varint(b, &p), let own = varint(b, &p), let vlen = varint(b, &p),
                  Int(shared) <= last.count, p + Int(own) + Int(vlen) <= end else { break }
            last = Array(last.prefix(Int(shared))) + b[p..<p + Int(own)]
            p += Int(own)
            out.append((last, Array(b[p..<p + Int(vlen)])))
            p += Int(vlen)
        }
        return out
    }

    // MARK: Encoding helpers

    static func snappy(_ s: [UInt8]) -> [UInt8]? {
        var p = 0
        guard let n = varint(s, &p), n < 64 << 20 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(Int(n))
        while p < s.count {
            let tag = s[p]; p += 1
            if tag & 3 == 0 {
                var len = Int(tag >> 2) + 1
                if len > 60 {
                    let bytes = len - 60
                    guard p + bytes <= s.count else { return nil }
                    len = 0
                    for k in 0..<bytes { len |= Int(s[p + k]) << (8 * k) }
                    len += 1; p += bytes
                }
                guard p + len <= s.count else { return nil }
                out += s[p..<p + len]; p += len
            } else {
                var len: Int, off: Int
                switch tag & 3 {
                case 1:
                    guard p < s.count else { return nil }
                    len = Int((tag >> 2) & 7) + 4; off = Int(tag >> 5) << 8 | Int(s[p]); p += 1
                case 2:
                    guard p + 2 <= s.count else { return nil }
                    len = Int(tag >> 2) + 1; off = Int(s[p]) | Int(s[p + 1]) << 8; p += 2
                default:
                    guard p + 4 <= s.count else { return nil }
                    len = Int(tag >> 2) + 1; off = Int(s[p]) | Int(s[p + 1]) << 8 | Int(s[p + 2]) << 16 | Int(s[p + 3]) << 24; p += 4
                }
                guard off > 0, off <= out.count else { return nil }
                for _ in 0..<len { out.append(out[out.count - off]) }
            }
        }
        return out.count == Int(n) ? out : nil
    }

    private static func varint(_ b: [UInt8], _ p: inout Int) -> UInt64? {
        var v: UInt64 = 0, shift: UInt64 = 0
        while p < b.count, shift < 64 {
            let x = b[p]; p += 1
            v |= UInt64(x & 0x7f) << shift
            if x & 0x80 == 0 { return v }
            shift += 7
        }
        return nil
    }

    private static func slice(_ b: [UInt8], _ p: inout Int) -> ArraySlice<UInt8>? {
        guard let n = varint(b, &p), p + Int(n) <= b.count else { return nil }
        defer { p += Int(n) }
        return b[p..<p + Int(n)]
    }

    private static func newer(_ a: Entry?, _ b: Entry?) -> Entry? {
        guard let b else { return a }
        guard let a else { return b }
        return b.seq >= a.seq ? b : a
    }
}
