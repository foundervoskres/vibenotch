import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// A chat that set a timer to wake it is in the background until then, not done.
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

    @Test func timerMeansBackgroundNotDone() {
        let (store, islands) = store()
        store.apply(ev(.turnStart, 30))
        store.apply(ev(.turnEnd, wakeups: [oneOff("a", minutes: 40)]))
        let s = store.sessions["claude-code:s1"]!
        #expect(s.status == .background)
        #expect(store.attention(s) == .background)
        #expect(islands().isEmpty)                       // no "done"
        #expect(s.wakeAt != nil)
        #expect(!s.isRunningWork)                        // nothing runs until then: no spinner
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
        store.tick(now: s.wakeAt!.addingTimeInterval(30))
        #expect(s.status == .background)                 // within a minute of its time: still waiting
        store.tick(now: s.wakeAt!.addingTimeInterval(61))
        #expect(s.wakeAt == nil)
        #expect(s.status == .idle)
        #expect(islands().isEmpty)                       // quietly: nothing just happened
    }

    @Test func doneAlreadyShownIsTakenBack() {
        let (store, islands) = store()
        var resolved: [String] = []
        store.onResolved = { resolved.append($0) }
        store.apply(ev(.turnStart, 30))
        store.apply(ev(.turnEnd))                                          // the transcript says first
        #expect(islands().map(\.kind) == [.done])
        store.apply(ev(.turnEnd, wakeups: [oneOff("a", minutes: 40)]))     // then the Stop hook, with a timer
        #expect(store.sessions["claude-code:s1"]?.status == .background)
        #expect(resolved == ["claude-code:s1"])                            // its "done" is taken away
        #expect(islands().count == 1)
    }
}
