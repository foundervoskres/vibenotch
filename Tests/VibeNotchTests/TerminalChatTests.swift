import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// Claude Code in a terminal is shown whether or not the Claude desktop app is open; a chat of the
/// desktop app (its registry entry names the desktop chat) only while the app runs.
@MainActor
@Suite struct TerminalChatTests {
    @Test func aTerminalChatIsShownWithoutTheApp() {
        let store = SessionStore()
        store.runningAgents = []
        let terminal = SessionStore.RegistryEntry(pid: 4242, sessionId: "t1", status: "busy", updatedAt: Date())
        let desktop = SessionStore.RegistryEntry(pid: 4243, sessionId: "d1", hostId: "local_d1", status: "busy", updatedAt: Date())
        store.applyRegistry([terminal, desktop], replay: true)
        #expect(store.shown.map(\.key) == ["claude-code:t1"])
        store.runningAgents = ["claude-code"]
        #expect(Set(store.shown.map(\.key)) == ["claude-code:t1", "claude-code:d1"])
    }

    /// Left in the terminal: Claude's end comes while its process still runs, and the chat goes with it, in
    /// either order. A chat of the desktop app stays: only its process is gone.
    @Test func aTerminalChatLeftIsGone() {
        for endFirst in [true, false] {
            let store = SessionStore()
            store.runningAgents = ["claude-code"]
            store.applyAppStates([AppChatState(agent: "claude-code", sessionId: "d1", title: "Chat")])
            let terminal = SessionStore.RegistryEntry(pid: 4242, sessionId: "t1", status: "busy", updatedAt: Date())
            let desktop = SessionStore.RegistryEntry(pid: 4243, sessionId: "d1", hostId: "local_d1", status: "busy", updatedAt: Date())
            store.applyRegistry([terminal, desktop], replay: false)
            for id in ["t1", "d1"] { store.apply(AgentEvent(agent: "claude-code", session: id, kind: .turnEnd, ts: Date())) }
            if !endFirst { store.applyRegistry([], replay: false) }
            for id in ["t1", "d1"] { store.apply(AgentEvent(agent: "claude-code", session: id, kind: .sessionEnd, ts: Date())) }
            if endFirst { store.applyRegistry([], replay: false) }
            #expect(store.sessions.keys.sorted() == ["claude-code:d1"])
        }
    }

    /// `claude -p` and the SDK get no row, also started from a chat, whose entrypoint they take over; every chat a
    /// person opened does, in the app, a terminal or an editor.
    @Test func aScriptsRunIsNoChat() throws {
        #expect(HookAdapters.isScriptRun(entrypoint: "sdk-cli", hostId: nil) && HookAdapters.isScriptRun(entrypoint: "sdk-py", hostId: nil))
        #expect(HookAdapters.isScriptRun(entrypoint: "claude-desktop", hostId: nil))
        #expect(!HookAdapters.isScriptRun(entrypoint: "claude-desktop", hostId: "local_a"))
        for e in ["cli", "claude-vscode", nil] { #expect(!HookAdapters.isScriptRun(entrypoint: e, hostId: nil)) }

        // The hook reads the entry of the process that runs it; without one the entrypoint decides.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"pid":1,"entrypoint":"claude-desktop"}"#.utf8).write(to: dir.appendingPathComponent("1.json"))
        try Data(#"{"pid":2,"entrypoint":"claude-desktop","hostSessionId":"local_a"}"#.utf8).write(to: dir.appendingPathComponent("2.json"))
        func hook(_ pid: String?, _ entrypoint: String) -> Bool {
            var env = ["CLAUDE_CODE_ENTRYPOINT": entrypoint]
            env["CLAUDE_PID"] = pid
            return HookAdapters.isScriptRun(environment: env, sessions: dir)
        }
        #expect(hook("1", "claude-desktop") && !hook("2", "claude-desktop"))
        #expect(hook("3", "sdk-cli") && hook(nil, "sdk-cli") && !hook("3", "claude-desktop") && !hook(nil, "cli"))
    }
}
