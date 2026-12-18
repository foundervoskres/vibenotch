import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// DeepSeek Harness: its summary file of a chat, read again after every change.
@MainActor
@Suite struct DeepSeekTests {
    typealias Snapshot = DeepSeekSource.Snapshot
    let key = "\(AgentInfo.deepseek):c1"

    func file(turn: Int, open: Bool, reply: String = "", question: String? = nil, todos: String = "null", subagent: String = "{}", startedAgo: Int = 60) -> Snapshot? {
        let ms = Int(Date().timeIntervalSince1970 * 1000) - startedAgo * 1000
        let asked = question.map { #"{"callId":"q","state":"open","questions":[{"id":"1","question":"\#($0)"}]}"# } ?? ""
        let json = """
        {"version":7,"record":{"identity":{"cwd":"/tmp/shop"},"rows":{
         "turnBoundary":{"ver":2,"val":{"openTurnStartSeq":\(open ? "5" : "null"),"lastTurn":\(turn)}},
         "turnOutline":{"ver":2,"val":{"turns":[{"turn":\(turn),"seq":5,"prompt":"Fix the form","response":"\(reply)"}],"draft":""}},
         "subagentTiming":{"ver":3,"val":{"descriptorSeen":false\(open ? ",\"pendingTurnStart\":\(ms)" : "")}},
         "sessionListMetadata":{"ver":1,"val":{"blank":false,"lastPromptAt":\(ms)}},
         "subagent":{"ver":2,"val":\(subagent)},"title":{"ver":1,"val":"Checkout"},
         "userQuestions":{"ver":2,"val":{"questions":{"active":[\(asked)],"settled":[]}}},
         "todos":{"ver":1,"val":\(todos)}}}}
        """
        return DeepSeekSource.snapshot(JSONLine.object(Data(json.utf8))!)
    }

    func store() -> SessionStore {
        let store = SessionStore()
        store.runningAgents = [AgentInfo.deepseek]
        return store
    }

    @Test func aTurnFromStartToAnswer() throws {
        let store = store()
        var islands: [Island.Kind] = []
        store.onIsland = { islands.append($0.kind) }
        var last = Snapshot()
        func read(_ s: Snapshot?) throws {
            let new = try #require(s)
            store.apply(DeepSeekSource.events("c1", from: last, to: new, at: Date()))
            last = new
        }
        try read(file(turn: 1, open: true, todos: #"[{"content":"Look","status":"completed"},{"content":"Fix","status":"in_progress"}]"#))
        let s = try #require(store.sessions[key])
        #expect(s.status == .working && s.cwd == "/tmp/shop")
        // Timed from the turn's own start, not from when its file was read.
        #expect(abs(s.turnStartedAt!.timeIntervalSinceNow + 60) < 5)
        #expect(store.livePlan(s)?.current == 1)
        try read(file(turn: 1, open: true, question: "Which bank?"))
        #expect(s.status == .waiting && s.question?.text == "Which bank?")
        try read(file(turn: 1, open: true))
        #expect(s.status == .working && s.question == nil)
        try read(file(turn: 1, open: false, reply: "Fixed."))
        #expect(s.status == .idle && s.lastReply == "Fixed." && store.isUnread(s))
        // A turn that began and ended between two readings is news too.
        try read(file(turn: 2, open: false, reply: "Yes.", startedAgo: 0))
        #expect(s.lastReply == "Yes.")
        #expect(islands == [.question, .done, .done])
        // The app does not say which chat is open: coming to it reads them.
        store.frontAgents = [AgentInfo.deepseek]
        store.frontAgents = []
        #expect(!store.isUnread(s))
    }

    /// At launch: where the chat stands, nothing announced, nothing unread; a turn cut off long ago is over.
    @Test func readAtLaunch() throws {
        let store = store()
        store.onIsland = { _ in Issue.record("announced") }
        store.apply(DeepSeekSource.events("c1", from: nil, to: try #require(file(turn: 3, open: false, reply: "Done.")), at: Date()), replay: true)
        #expect(store.sessions[key]?.status == .idle && store.attention(store.sessions[key]!) == .read)
        let cut = DeepSeekSource.events("c2", from: nil, to: try #require(file(turn: 1, open: true)), at: Date().addingTimeInterval(-7200))
        #expect(cut.map(\.kind) == [.turnEnd])
    }

    @Test func notTheUsersChats() {
        #expect(file(turn: 0, open: false) == nil)
        #expect(file(turn: 1, open: true, subagent: #"{"identity":{"mode":"one-shot","seq":1}}"#) == nil)
        #expect(DeepSeekSource.snapshot(["version": 9]) == nil)
    }
}
