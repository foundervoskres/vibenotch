import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// What wakes VibeNotch: files and processes.
@MainActor
@Suite struct WatchingTests {
    /// Claude or Codex installed while VibeNotch runs: its folder is watched from the moment it appears.
    @Test func aFolderThatAppearsLaterIsWatched() async throws {
        let root = URL(fileURLWithPath: String(cString: realpath(FileManager.default.temporaryDirectory.path, nil)))
            .appendingPathComponent("vn-watch-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("agent/sessions")
        defer { try? FileManager.default.removeItem(at: root) }
        var seen = false
        let watcher = FSEventWatcher(paths: [dir.path], latency: 0.05, queue: .main) { batch in
            if batch.contains(where: { $0.path == dir.path + "/a.json" }) { seen = true }
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("a.json"))
        for _ in 0..<100 where !seen { try await Task.sleep(for: .milliseconds(50)) }
        #expect(seen && watcher != nil)
    }

    /// `/clear` in a terminal starts a new chat in the same process: its end is the end of both.
    @Test func bothChatsOfAProcessHearItsEnd() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        let watcher = ProcessWatcher()
        var ended: [String] = []
        watcher.watch(pid: p.processIdentifier) { ended.append("a") }
        watcher.watch(pid: p.processIdentifier) { ended.append("b") }
        p.terminate()
        for _ in 0..<100 where ended.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(ended == ["a", "b"])
    }
}

/// Nothing VibeNotch remembers grows over time.
@MainActor
@Suite struct HousekeepingTests {
    @Test func openedParentsOfGoneChatsAreForgotten() {
        let store = SessionStore()
        store.apply(AgentEvent(agent: AgentInfo.codex, session: "p", kind: .turnStart, ts: Date(), cwd: "/p"))
        store.expandedParents = ["\(AgentInfo.codex):p", "\(AgentInfo.codex):gone"]
        store.tick()
        #expect(store.expandedParents == ["\(AgentInfo.codex):p"])
        store.expandedParents = []
    }

    /// Codex writes nothing while it waits for the user: a chat waiting an hour is still there; one that
    /// looks "working" with nothing written for half an hour (app quit mid-turn) is forgotten.
    @Test func aWaitingChatOutlastsTheStuckTurnLimit() {
        let store = SessionStore()
        let codex = AgentInfo.codex
        store.apply(AgentEvent(agent: codex, session: "w", kind: .turnStart, ts: Date(), cwd: "/p"))
        store.apply(AgentEvent(agent: codex, session: "w", kind: .inputRequest, ts: Date(), cwd: "/p"))
        store.apply(AgentEvent(agent: codex, session: "r", kind: .turnStart, ts: Date(), cwd: "/p"))
        store.tick(now: Date().addingTimeInterval(3600))
        #expect(store.sessions["\(codex):w"]?.status == .waiting)
        #expect(store.sessions["\(codex):r"] == nil)
    }

    /// How long a read chat stays is the settings' choice: half an hour by default, longer when set.
    @Test func readChatsHideAfterTheChosenTime() {
        let store = SessionStore()
        store.runningAgents = ["claude-code"]
        let start = Date().addingTimeInterval(-41 * 60)
        store.apply(AgentEvent(agent: "claude-code", session: "r", kind: .turnStart, ts: start, cwd: "/p"))
        store.apply(AgentEvent(agent: "claude-code", session: "r", kind: .turnEnd, ts: start.addingTimeInterval(60), cwd: "/p"))
        let s = store.sessions["claude-code:r"]!
        s.seenAt = Date()   // read
        defer { UserDefaults.standard.removeObject(forKey: Pref.readLimit) }
        UserDefaults.standard.removeObject(forKey: Pref.readLimit)
        store.tick()
        #expect(!store.shown.contains { $0 === s })   // 40 min quiet, past the default half hour
        UserDefaults.standard.set(3600.0, forKey: Pref.readLimit)
        store.tick()
        #expect(store.shown.contains { $0 === s })
    }
}
