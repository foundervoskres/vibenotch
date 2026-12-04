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
}
