import Foundation
import Observation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Read / unread is exactly what the agent's app shows: Claude's sidebar list (in its Local Storage,
/// a LevelDB) and Codex's read receipts. VibeNotch's own rules apply only when the app does not say.
@MainActor
@Suite struct AppUnreadListTests {
    let agent = AgentInfo.claude

    // MARK: The app's list decides

    func file(_ sid: String, turnEdge: TimeInterval, focused: TimeInterval) -> AppChatState {
        func ms(_ t: TimeInterval) -> Double { (Date().timeIntervalSince1970 + t) * 1000 }
        let j: [String: Any] = ["cliSessionId": sid, "sessionId": "local_\(sid)", "title": "T", "cwd": "/p",
                                "lastActivityAt": ms(turnEdge), "lastTurnEdgeAt": ms(turnEdge), "lastFocusedAt": ms(focused)]
        return ClaudeChatStateSource.state(try! JSONSerialization.data(withJSONObject: j))!
    }

    /// Claude's sidebar shows a local chat unread only when it is on its list (it lists a chat whose turn
    /// ends while it is not on screen). The record ("answered after it was last opened") also counts an
    /// answer read live in the open chat, so it is only the fallback when the list cannot be read.
    @Test func claudesListDecidesTheRecordIsTheFallback() {
        let store = SessionStore()
        store.runningAgents = [agent]
        // By the chat record "a" is unread (answered after it was last open) and "b" is read.
        store.applyAppStates([file("a", turnEdge: -60, focused: -120), file("b", turnEdge: -60, focused: -10)])
        let a = store.sessions["\(agent):a"]!, b = store.sessions["\(agent):b"]!
        #expect(store.attention(a) == .done && store.attention(b) == .read)
        // The sidebar's list has "b" (marked unread) but not "a" (answered while on screen): as listed.
        store.claudeUnreadIds = ["local_b"]
        #expect(store.attention(a) == .read)
        #expect(store.attention(b) == .done)
        // Even while the chat is the one open in the app in front.
        store.frontAgents = [agent]
        store.openChat[agent] = b.key
        #expect(store.attention(b) == .done)
        // Off the list: read; the list cannot be read: the record says "a" is unread again.
        store.claudeUnreadIds = []
        #expect(store.attention(b) == .read)
        store.claudeUnreadIds = nil
        #expect(store.attention(a) == .done)
        // Opened in the app (its record says so): read.
        store.applyAppStates([file("a", turnEdge: -60, focused: -5)])
        #expect(store.attention(a) == .read)
    }

    /// Chromium saves Claude's list seconds late: a listed chat opened in Claude is read at once.
    @Test func aListedChatIsReadOnceOpened() {
        let store = SessionStore()
        store.runningAgents = [agent]
        store.applyAppStates([file("run", turnEdge: -120, focused: -100)])   // a scheduled run, read by its record
        store.claudeUnreadIds = ["local_run"]
        let run = store.sessions["\(agent):run"]!
        #expect(store.attention(run) == .done)
        // Opened in Claude: its record says so, the list does not yet.
        store.applyAppStates([file("run", turnEdge: -120, focused: 1)])
        #expect(store.attention(run) == .read)
        // The list catches up, then the chat is marked unread again: unread.
        store.claudeUnreadIds = []
        store.claudeUnreadIds = ["local_run"]
        store.claudeListedAt["local_run"] = Date().addingTimeInterval(2)
        store.applyAppStates([file("run", turnEdge: -120, focused: 1)])
        #expect(store.attention(run) == .done)
    }

    /// Chromium saves Claude's list about a minute late: an answer in a chat that is not the open one is unread at once.
    @Test func anAnswerOffScreenIsUnreadBeforeTheListSaysSo() {
        let store = SessionStore()
        store.runningAgents = [agent]
        store.frontAgents = [agent]
        store.claudeUnreadIds = []
        store.applyAppStates([file("a", turnEdge: -600, focused: -120), file("open", turnEdge: -600, focused: -60)])
        let a = store.sessions["\(agent):a"]!, open = store.sessions["\(agent):open"]!
        func answer(_ sid: String, ago: TimeInterval) {
            store.apply(AgentEvent(agent: agent, session: sid, kind: .turnStart, ts: Date().addingTimeInterval(-ago - 5), cwd: "/p"))
            store.apply(AgentEvent(agent: agent, session: sid, kind: .turnEnd, ts: Date().addingTimeInterval(-ago), cwd: "/p"))
        }
        answer("a", ago: 1)
        answer("open", ago: 1)
        #expect(store.attention(a) == .done)
        #expect(store.attention(open) == .read)
        // Its record comes seconds later, the list still without it: unread all the same.
        store.applyAppStates([file("a", turnEdge: -1, focused: -120)])
        #expect(store.attention(a) == .done)
        // Opened in Claude: read at once.
        store.applyAppStates([file("a", turnEdge: -1, focused: 0)])
        #expect(store.attention(a) == .read)
        // Two minutes on, the list has had its time and decides.
        a.endedOffScreenAt = Date().addingTimeInterval(1)
        #expect(store.attention(a) == .done)
        store.clock = Date().addingTimeInterval(130)
        #expect(store.attention(a) == .read)
    }

    /// An old unread chat leaves the list as soon as it is opened: the list is told, not only the next minute's tick.
    @Test func theListIsToldWhenAnUnreadChatIsOpened() {
        final class Told: @unchecked Sendable { var yes = false }
        let store = SessionStore()
        store.runningAgents = [agent]
        store.claudeUnreadIds = ["local_old"]
        store.applyAppStates([file("old", turnEdge: -6 * 3600, focused: -7 * 3600)])
        let told = Told()
        let before = withObservationTracking { store.shown.count } onChange: { told.yes = true }
        #expect(before == 1)
        store.applyAppStates([file("old", turnEdge: -6 * 3600, focused: 1)])
        #expect(told.yes)
        #expect(store.shown.isEmpty)
    }

    /// Claude notes when a chat is opened, not the time spent in it: an answer that comes while the chat
    /// is open in front is read, though the record says "answered after it was opened".
    @Test func anAnswerInTheOpenChatIsRead() {
        let store = SessionStore()
        store.runningAgents = [agent]
        store.applyAppStates([file("o", turnEdge: -120, focused: -60)])
        let o = store.sessions["\(agent):o"]!
        store.frontAgents = [agent]
        #expect(store.openChat[agent] == o.key)
        store.applyAppStates([file("o", turnEdge: -1, focused: -60)])   // a new answer, still open
        #expect(store.attention(o) == .read)
        // Claude went to the back before the next answer: that one is unread until Claude is in front again.
        store.frontAgents = []
        store.apply(AgentEvent(agent: agent, session: "o", kind: .turnEnd, ts: Date().addingTimeInterval(5)))
        store.applyAppStates([file("o", turnEdge: 5, focused: -60)])
        #expect(store.attention(o) == .done)
        store.frontAgents = [agent]
        #expect(store.attention(o) == .read)
    }

    @Test func aChatMarkedUnreadInTheAppAppears() {
        let store = SessionStore()
        store.runningAgents = [agent]
        // Read and quiet for longer than read chats stay (but less than a day): not shown.
        store.applyAppStates([file("old", turnEdge: -3 * 3600, focused: -60)])
        #expect(store.shown.isEmpty)
        // Marked unread in the sidebar: it is back, unread.
        store.claudeUnreadIds = ["local_old"]
        let s = store.sessions["\(agent):old"]
        #expect(s != nil)
        #expect(s.map(store.attention) == .done)
        // A month-old chat never read in the app does not come back.
        store.applyAppStates([file("ancient", turnEdge: -30 * 24 * 3600, focused: -31 * 24 * 3600)])
        store.claudeUnreadIds = ["local_old", "local_ancient"]
        #expect(store.sessions["\(agent):ancient"] == nil)
    }

    @Test func codexReceiptWinsOverTheOpenChat() {
        let store = SessionStore()
        let codex = AgentInfo.codex
        store.runningAgents = [codex]
        store.apply(AgentEvent(agent: codex, session: "c", kind: .turnStart, ts: Date().addingTimeInterval(-20), cwd: "/p"))
        store.apply(AgentEvent(agent: codex, session: "c", kind: .turnEnd, ts: Date(), cwd: "/p"))
        let c = store.sessions["\(codex):c"]!
        store.frontAgents = [codex]
        store.openChat[codex] = c.key
        store.applyAppStates([AppChatState(agent: codex, sessionId: "c", unread: true)])
        #expect(store.attention(c) == .done)
    }

    /// Codex keeps no record of its open chat, and the notch cannot see chats opened inside the app:
    /// a chat opened from the notch is not marked as the open one (it would stay lit after moving on).
    @Test func codexChatOpenedFromTheNotchIsNotTheOpenOne() {
        let store = SessionStore()
        let codex = AgentInfo.codex
        store.runningAgents = [codex]
        store.apply(AgentEvent(agent: codex, session: "c", kind: .turnStart, ts: Date(), cwd: "/p"))
        let c = store.sessions["\(codex):c"]!
        store.frontAgents = [codex]
        store.markSeen(c)
        #expect(!store.isWatched(c))
    }

    @Test func aFailedTurnIsUnreadUntilSeen() {
        let store = SessionStore()
        let codex = AgentInfo.codex
        store.runningAgents = [codex]
        store.apply(AgentEvent(agent: codex, session: "f", kind: .turnStart, ts: Date().addingTimeInterval(-20), cwd: "/p"))
        store.apply(AgentEvent(agent: codex, session: "f", kind: .turnError, ts: Date(), cwd: "/p"))
        let f = store.sessions["\(codex):f"]!
        #expect(store.attention(f) == .error)
        store.markSeen(f)
        #expect(store.attention(f) == .read)
    }

    // MARK: Reading the list

    @Test func unreadIdsFromLatin1AndUTF16Values() {
        let json = #"{"state":{"unreadIds":["local_a"],"explicitUnreadIds":["local_b"],"stoppedRuns":[]},"version":0}"#
        #expect(ClaudeChatStateSource.unreadIds([1] + Array(json.utf8)) == ["local_a", "local_b"])
        let utf16 = json.data(using: .utf16LittleEndian)!
        #expect(ClaudeChatStateSource.unreadIds([0] + [UInt8](utf16)) == ["local_a", "local_b"])
        #expect(ClaudeChatStateSource.unreadIds([1] + Array("{}".utf8)) == nil)
        #expect(ClaudeChatStateSource.unreadIds([]) == nil)
    }

    nonisolated static let key = Array("_app://claude\u{0}\u{1}epitaxy-unread-v1".utf8)

    func varint(_ v: Int) -> [UInt8] {
        var v = v, out: [UInt8] = []
        while v >= 0x80 { out.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
        return out + [UInt8(v)]
    }
    func le(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * UInt64($0))) & 0xff) } }

    /// A write-ahead log record holding one batch that puts `value` at `seq`.
    func logRecord(seq: UInt64, value: String, key: [UInt8] = key) -> [UInt8] {
        let v = [1] + Array(value.utf8)
        let batch = le(seq, 8) + le(2, 4) + [1] + varint(3) + Array("abc".utf8) + varint(1) + [7]
            + [1] + varint(key.count) + key + varint(v.count) + v
        return [0, 0, 0, 0] + le(UInt64(batch.count), 2) + [1] + batch
    }

    @Test func latestValueFromTheLog() {
        let log = logRecord(seq: 10, value: "old") + logRecord(seq: 20, value: "new")
        // The key is the second record of the batch: sequence 20 + 1.
        let e = LevelDBValue.log(log, Array("epitaxy-unread-v1".utf8))
        #expect(e?.seq == 21)
        #expect(e?.value.map { Array($0.dropFirst()) } == Array("new".utf8))
        #expect(LevelDBValue.log(log, Array("other".utf8)) == nil)
    }

    /// A table with one data block (plain or snappy) and its index block.
    func table(seq: UInt64, value: String, snappy: Bool) -> [UInt8] {
        func block(_ entries: [([UInt8], [UInt8])]) -> [UInt8] {
            var b: [UInt8] = []
            for (k, v) in entries { b += varint(0) + varint(k.count) + varint(v.count) + k + v }
            return b + le(0, 4) + le(1, 4)   // one restart at 0
        }
        let internalKey = Self.key + le(seq << 8 | 1, 8)
        let data = block([(Array("a".utf8) + le(1 << 8 | 1, 8), [1, 2]), (internalKey, [1] + Array(value.utf8))])
        let stored = snappy ? snappyLiteral(data) : data
        var file = stored + [snappy ? 1 : 0] + [0, 0, 0, 0]
        let index = block([(internalKey, varint(0) + varint(stored.count))])
        let indexOffset = file.count
        file += index + [0, 0, 0, 0, 0]
        var footer = varint(0) + varint(0) + varint(indexOffset) + varint(index.count)
        footer += [UInt8](repeating: 0, count: 40 - footer.count) + le(0xdb4775248b80fb57, 8)
        return file + footer
    }

    /// Snappy made of literals only (copies are covered by `snappyCopies`).
    func snappyLiteral(_ d: [UInt8]) -> [UInt8] {
        var out = varint(d.count), p = 0
        while p < d.count {
            let n = min(60, d.count - p)
            out += [UInt8((n - 1) << 2)] + d[p..<p + n]
            p += n
        }
        return out
    }

    @Test func latestValueFromTablesPlainAndSnappy() {
        for snappy in [false, true] {
            let e = LevelDBValue.table(table(seq: 5, value: "x", snappy: snappy), Array("epitaxy-unread-v1".utf8))
            #expect(e?.seq == 5)
            #expect(e?.value == [1] + Array("x".utf8))
        }
    }

    @Test func snappyCopies() {
        // "abcd" then copy 8 bytes from 4 back (overlapping): "abcdabcdabcd".
        let s = varint(12) + [UInt8((4 - 1) << 2)] + Array("abcd".utf8) + [UInt8(((8 - 4) << 2) | 1), 4]
        #expect(LevelDBValue.snappy(s) == Array("abcdabcdabcd".utf8))
        #expect(LevelDBValue.snappy(varint(5) + [0, 65]) == nil)   // wrong length
    }

    @Test func newestEntryAcrossFilesWins() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vn-ldb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let whole = Data(table(seq: 5, value: "table", snappy: true))
        let reader = LevelDBValue(dir: dir.path, keySuffix: "epitaxy-unread-v1")
        // Read half written, a table is read again once it is whole.
        try whole.prefix(whole.count / 2).write(to: dir.appendingPathComponent("000010.ldb"))
        #expect(reader.read() == nil)
        try whole.write(to: dir.appendingPathComponent("000010.ldb"))
        #expect(reader.read() == [1] + Array("table".utf8))
        try Data(logRecord(seq: 40, value: "log")).write(to: dir.appendingPathComponent("000011.log"))
        #expect(reader.read() == [1] + Array("log".utf8))
    }
}
