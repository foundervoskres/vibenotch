import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// A busy list does not jump: after the order changes it is held for `orderHold`; what rows say
/// changes at once, where they stand changes at most that often.
@MainActor
@Suite struct OrderHoldTests {
    let agent = "claude-code"

    func work(_ store: SessionStore, _ id: String, at t: TimeInterval) {
        store.apply(AgentEvent(agent: agent, session: id, kind: .turnStart, ts: Date().addingTimeInterval(t), cwd: "/p"))
    }

    @Test func placesAreHeldThenSortedAfresh() {
        let store = SessionStore()
        store.runningAgents = [agent]
        store.orderHold = 2
        work(store, "a", at: -20)
        work(store, "b", at: -10)
        #expect(store.rows.map(\.id) == ["\(agent):b", "\(agent):a"])
        // "a" becomes the most recent: held in place.
        work(store, "a", at: -1)
        #expect(store.rows.map(\.id) == ["\(agent):b", "\(agent):a"])
        // A new chat takes its own place at once.
        work(store, "c", at: 0)
        #expect(store.rows.first?.id == "\(agent):c")
        // The hold ran out: sorted afresh.
        store.heldOrder.at = Date().addingTimeInterval(-3)
        #expect(store.rows.map(\.id) == ["\(agent):c", "\(agent):a", "\(agent):b"])
    }
}
