import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// A chat that set a timer to wake it is done like any other; once read, it waits in the background until then.
@MainActor
@Suite struct ChatWakeupTests {
    func store() -> (SessionStore, () -> [Island]) {
        let s = SessionStore()
        s.runningAgents = ["claude-code"]
        var islands: [Island] = []
        s.onIsland = { islands.append($0) }
        return (s, { islands })
    }

    func ev(_ kind: AgentEvent.Kind, _ ago: TimeInterval = 0, wakeups: [AgentEvent.Wakeup]? = nil) -> AgentEvent {
        var e = AgentEvent(agent: "claude-code", session: "s1", kind: kind, ts: Date().addingTimeInterval(-ago), cwd: "/p")
        e.wakeups = wakeups
        return e
    }

    /// A one-off timer for a moment `minutes` from now, as Claude writes it.
    func oneOff(_ id: String, minutes: Double) -> AgentEvent.Wakeup {
        let d = Calendar.current.dateComponents([.minute, .hour, .day, .month], from: Date().addingTimeInterval(minutes * 60))
        return .init(id: id, schedule: "\(d.minute!) \(d.hour!) \(d.day!) \(d.month!) *")
    }

    @Test func doneThenWaitsForItsTimer() {
        let (store, islands) = store()
        store.apply(ev(.turnStart, 30))
        store.apply(ev(.turnEnd, wakeups: [oneOff("a", minutes: 40)]))
        let s = store.sessions["claude-code:s1"]!
        #expect(islands().map(\.kind) == [.done])
        #expect(store.attention(s) == .done)
        s.watchedAt = Date()                             // the user read it
        #expect(store.attention(s) == .background)
        #expect(!s.isRunningWork)                        // nothing runs until then: no spinner
        // It stays in the list, however long the timer.
        store.clock = Date().addingTimeInterval(5 * 3600)
        #expect(store.shown.contains { $0 === s })
    }

    /// A command still runs, maybe for hours; the agent set when it comes back: done now, once, whichever
    /// source tells the end first. Read: in the background, with both.
    @Test(arguments: [false, true]) func doneWithACommandRunning(transcriptFirst: Bool) {
        let (store, islands) = store()
        store.apply(ev(.turnStart, 30))
        var bash = ev(.toolEnd, 20)
        bash.task = .init(id: "t", description: "Record memory", type: "shell")
        store.apply(bash)
        if transcriptFirst { store.apply(ev(.turnEnd)) }
        store.apply(ev(.turnEnd, wakeups: [oneOff("a", minutes: 40)]))
        let s = store.sessions["claude-code:s1"]!
        #expect(store.attention(s) == .done && islands().map(\.kind) == [.done])
        s.watchedAt = Date()
        #expect(store.attention(s) == .background && s.isRunningWork)
        // The timer passed without waking it: the command still runs, so the chat stays.
        store.tick(now: s.wakeAt!.addingTimeInterval(61))
        #expect(store.attention(s) == .background)
        store.taskEnded(key: s.key, id: "t")
        #expect(store.attention(s) == .read && islands().count == 1)
    }

    @Test func earliestOfSeveral() {
        let (store, _) = store()
        store.apply(ev(.turnStart, 30))
        store.apply(ev(.turnEnd, wakeups: [oneOff("late", minutes: 300), oneOff("soon", minutes: 40), .init(id: "loop", schedule: "0 0 1 1 *")]))
        let s = store.sessions["claude-code:s1"]!
        let soon = Date().addingTimeInterval(40 * 60)
        #expect(abs(s.wakeAt!.timeIntervalSince(soon)) < 61)
    }

    @Test func repeatingSaysHowOften() {
        let (store, _) = store()
        store.apply(ev(.turnStart, 30))
        store.apply(ev(.turnEnd, wakeups: [.init(id: "loop", schedule: "*/20 * * * *")]))
        #expect(store.sessions["claude-code:s1"]?.wakeEvery == L.everyMinutes(20).prefix(1).lowercased() + L.everyMinutes(20).dropFirst())
    }

    @Test func pastOneOffIsNotAWakeup() {
        let (store, islands) = store()
        store.apply(ev(.turnStart, 30))
        store.apply(ev(.turnEnd, wakeups: [oneOff("fired", minutes: -10)]))   // its cron next fires a year on
        #expect(store.sessions["claude-code:s1"]?.status == .idle)
        #expect(islands().map(\.kind) == [.done])
    }

    @Test func overdueTimerIsForgotten() {
        let (store, islands) = store()
        store.apply(ev(.turnStart, 30))
        store.apply(ev(.turnEnd, wakeups: [oneOff("a", minutes: 5)]))
        let s = store.sessions["claude-code:s1"]!
        s.watchedAt = Date()
        store.tick(now: s.wakeAt!.addingTimeInterval(30))
        #expect(store.attention(s) == .background)       // within a minute of its time: still waiting
        store.tick(now: s.wakeAt!.addingTimeInterval(61))
        #expect(s.wakeAt == nil)
        #expect(store.attention(s) == .read)
        #expect(islands().count == 1)                    // quietly: nothing just happened
    }

    /// The transcript says the end first, then the Stop hook, with the timer: one "done", and it stays.
    @Test func announcedOnce() {
        let (store, islands) = store()
        store.onResolved = { _ in Issue.record("taken back") }
        store.apply(ev(.turnStart, 30))
        store.apply(ev(.turnEnd))
        store.apply(ev(.turnEnd, wakeups: [oneOff("a", minutes: 40)]))
        #expect(store.sessions["claude-code:s1"]?.wakeAt != nil)
        #expect(islands().map(\.kind) == [.done])
    }
}
