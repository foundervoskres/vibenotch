import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// A plan shows in the row only while it belongs to the running turn and a step is in progress.
@MainActor
@Suite struct LivePlanTests {
    let agent = "claude-code"
    let key = "claude-code:s1"

    func store() -> SessionStore {
        let s = SessionStore()
        s.runningAgents = [agent]
        return s
    }

    func ev(_ kind: AgentEvent.Kind, _ t: TimeInterval, plan: AgentPlan.Update? = nil) -> AgentEvent {
        var e = AgentEvent(agent: agent, session: "s1", kind: kind, ts: Date().addingTimeInterval(t - 100), cwd: "/p")
        if let plan { e.tool = .init(name: "mcp__ccd_turn__update_plan", summary: "Plan"); e.plan = plan }
        return e
    }

    let steps: AgentPlan.Update = .replace([.init("Read", .done), .init("Fix", .active), .init("Test", .pending)])

    @Test func planOfThisTurnIsLive() {
        let store = store()
        store.apply(ev(.turnStart, 0))
        store.apply(ev(.toolStart, 1, plan: steps))
        let s = store.sessions[key]!
        #expect(store.livePlan(s)?.current == 1)
        // In the rows: the chat has children, and once expanded the steps come first.
        #expect(store.rows.first?.hasChildren == true)
        store.expandedParents.insert(key)
        #expect(store.rows.compactMap(\.step?.index) == [0, 1, 2])
        store.expandedParents.remove(key)
    }

    @Test func allDoneOrTurnOverIsNotLive() {
        let store = store()
        store.apply(ev(.turnStart, 0))
        store.apply(ev(.toolStart, 1, plan: steps))
        store.apply(ev(.toolStart, 2, plan: .move(advance: true)))
        let s = store.sessions[key]!
        #expect(store.livePlan(s)?.current == 2)
        store.apply(ev(.toolStart, 3, plan: .move(advance: true)))
        #expect(store.livePlan(s) == nil)       // every step done
        store.apply(ev(.toolStart, 4, plan: steps))
        store.apply(ev(.turnEnd, 5))
        #expect(store.livePlan(s) == nil)       // the turn is over
    }

    @Test func planFromAnEarlierTurnIsNotShown() {
        let store = store()
        store.apply(ev(.turnStart, 0))
        store.apply(ev(.toolStart, 1, plan: steps))
        store.apply(ev(.turnEnd, 5))
        store.apply(ev(.turnStart, 10))
        store.apply(ev(.toolStart, 11))
        let s = store.sessions[key]!
        #expect(s.status == .working)
        #expect(store.livePlan(s) == nil)
        #expect(store.rows.first?.hasChildren == false)
    }

    /// A turn's plan set far back in a big transcript (out of the end VibeNotch reads at startup) is found:
    /// its last full list and the updates after it, in order.
    @Test func planBeforeTheHistoryWindowIsFound() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"parentUuid":"0","type":"assistant","message":{"content":[{"type":"tool_use","id":"t0","name":"mcp__ccd_turn__update_plan","input":{"items":[{"content":"Old","status":"in_progress"}]}}]}}"#
        let items = #"{"parentUuid":"1","type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"mcp__ccd_turn__update_plan","input":{"items":[{"content":"Find","status":"in_progress"},{"content":"Fix","status":"pending"}]}}]}}"#
        let advance = #"{"parentUuid":"2","type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"mcp__ccd_turn__update_plan","input":{"advance":true}}]}}"#
        let filler = #"{"parentUuid":"x","type":"user","message":{"content":"\#(String(repeating: "a", count: 3000))"}}"#
        // The app's own record of a request carries copies of earlier calls: never read as the plan.
        let blob = #"{"type":"api-request-blob","body":"{\"name\":\"mcp__ccd_turn__update_plan\",\"input\":{\"items\":[]}}"}"#
        var text = [old, items, advance, blob].joined(separator: "\n") + "\n"
        text += Array(repeating: filler, count: 1000).joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        let size = UInt64(try Data(contentsOf: url).count)
        let lines = ClaudeSource.planLines(url.path, before: size - 100)
        #expect(lines.count == 2)
        #expect(lines.first.map { String(decoding: $0, as: UTF8.self) } == items)
        #expect(lines.last.map { String(decoding: $0, as: UTF8.self) } == advance)
    }
}
