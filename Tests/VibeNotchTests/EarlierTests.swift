import AppKit
import Testing
import VibeNotchKit
@testable import VibeNotch

/// "Earlier": the chats of the last day that left the list, read and quiet or hidden by the user.
@MainActor
@Suite struct EarlierTests {
    let agent = AgentInfo.claude

    func state(_ sid: String, hoursAgo: Double, unread: Bool = false) -> AppChatState {
        var st = AppChatState(agent: agent, sessionId: sid, title: sid, unread: unread)
        st.hostId = "local_\(sid)"
        st.turnEndedAt = Date().addingTimeInterval(-hoursAgo * 3600)
        return st
    }

    func store(_ states: [AppChatState]) -> SessionStore {
        let store = SessionStore()
        store.hidden = [:]
        store.kept = [:]
        store.removed = [:]
        store.runningAgents = [agent]
        store.applyAppStates(states)
        return store
    }

    func ids(_ list: [AgentSession]) -> [String] { list.map(\.sessionId) }
    func ids(_ rows: [SessionStore.Row]) -> [String] { rows.map(\.session.sessionId) }

    @Test func chatsThatLeftTheListNewestFirst() {
        // A scheduled task's latest run leaves like any chat; the one before it is under its task only.
        var run = state("run", hoursAgo: 3); run.scheduledTaskId = "sweep"
        var before = state("before", hoursAgo: 4); before.scheduledTaskId = "sweep"
        var archived = state("archived", hoursAgo: 3); archived.archived = true
        var helper = state("helper", hoursAgo: 3); helper.subagent = true
        let store = store([state("old", hoursAgo: 5), state("fresh", hoursAgo: 0.1), state("late", hoursAgo: 2),
                           state("unread", hoursAgo: 4, unread: true), state("ancient", hoursAgo: 30), run, before, archived, helper])
        #expect(Set(ids(store.shown)) == ["fresh", "unread"])
        #expect(ids(store.earlier) == ["late", "run", "old"])
        // They have no dot in the notch, and none are shown while their app is closed.
        #expect(store.providerGroups.flatMap(\.dots).map(\.title) == ["unread"])
        store.runningAgents = []
        #expect(store.earlier.isEmpty)
    }

    @Test func atMostTwenty() {
        #expect(store((1...23).map { state("c\($0)", hoursAgo: Double($0)) }).earlier.count == 20)
    }

    /// A sub-chat stands under its chat, open, when both left the list; the twenty are top-level chats only.
    @Test func subChatsStandUnderTheirChat() {
        func sub(_ sid: String, of parent: String, hoursAgo: Double) -> AppChatState {
            var st = state(sid, hoursAgo: hoursAgo)
            st.parentHostId = "local_\(parent)"
            return st
        }
        // "smoke" left the list with its sub-chat; "live" is still listed, so its sub-chat stands on its own.
        let store = store([state("smoke", hoursAgo: 7), sub("promo", of: "smoke", hoursAgo: 2), state("other", hoursAgo: 5),
                           state("live", hoursAgo: 0.1), sub("side", of: "live", hoursAgo: 6)]
                          + (1...22).map { state("c\($0)", hoursAgo: 8 + Double($0) / 2) })
        let rows = store.earlier
        // The group goes by its latest chat: the sub-chat finished 2 h ago.
        #expect(Array(ids(rows).prefix(4)) == ["smoke", "promo", "other", "side"])
        #expect(rows.prefix(4).map(\.depth) == [0, 1, 0, 0])
        #expect(rows.filter { $0.depth == 0 }.count == 20)
        #expect(!rows.contains { $0.hasChildren })   // always open: nothing to fold
    }

    /// Hidden by mistake: it is here, and opening it puts it back by the usual rule.
    @Test func aHiddenChatComesBackWhenOpened() {
        let store = store([state("fresh", hoursAgo: 0.1)])
        let s = store.sessions["\(agent):fresh"]!
        store.hide(s)
        #expect(store.shown.isEmpty)
        #expect(ids(store.earlier) == ["fresh"])
        store.markSeen(s)
        #expect(ids(store.shown) == ["fresh"])
        #expect(store.earlier.isEmpty)
    }

    /// Removed from "Earlier", with what stands under it: gone, also after a restart, until it goes on.
    @Test func aRemovedChatIsGoneUntilItGoesOn() {
        var sub = state("sub", hoursAgo: 3); sub.parentHostId = "local_late"
        let states = [state("late", hoursAgo: 2), sub, state("other", hoursAgo: 4)]
        let store = store(states)
        defer { store.removed = [:] }
        #expect(ids(store.earlier) == ["late", "sub", "other"])
        store.remove(store.sessions["\(agent):late"]!)
        #expect(ids(store.earlier) == ["other"] && store.shown.isEmpty)
        let again = SessionStore()
        again.runningAgents = [agent]
        again.applyAppStates(states)
        #expect(ids(again.earlier) == ["other"])
        again.apply(AgentEvent(agent: agent, session: "late", kind: .turnStart, ts: Date().addingTimeInterval(1)))
        #expect(ids(again.shown) == ["late"])
        again.apply(AgentEvent(agent: agent, session: "late", kind: .turnEnd, ts: Date().addingTimeInterval(2)))
        again.markSeen(again.sessions["\(agent):late"]!)
        again.tick(now: Date().addingTimeInterval(3600))
        #expect(ids(again.earlier) == ["late", "other"])
    }

    /// Put back from "Earlier": it stays however long it is quiet, also after a restart, until a new turn or ×.
    @Test func aChatPutBackStaysUntilAnswered() {
        let store = store([state("late", hoursAgo: 2), state("other", hoursAgo: 3)])
        defer { store.kept = [:]; store.hidden = [:] }
        let s = store.sessions["\(agent):late"]!
        store.keep(s)
        #expect(ids(store.shown) == ["late"])
        #expect(ids(store.earlier) == ["other"])
        // Read and plain: no dot in the notch.
        #expect(store.attention(s) == .read && store.providerGroups.flatMap(\.dots).isEmpty)
        // Opening it changes nothing; three days on it is still there.
        store.markSeen(s)
        store.tick(now: Date().addingTimeInterval(3 * 24 * 3600))
        #expect(ids(store.shown) == ["late"])
        // Restarted days later: the app still lists it, and so does the notch.
        let again = SessionStore()
        again.runningAgents = [agent]
        again.applyAppStates([state("late", hoursAgo: 74), state("gone", hoursAgo: 74)])
        #expect(ids(again.shown) == ["late"])
        // History read back is not a new turn; an answer is.
        again.apply(AgentEvent(agent: agent, session: "late", kind: .turnStart, ts: Date().addingTimeInterval(-74 * 3600)), replay: true)
        #expect(again.kept.count == 1)
        again.apply(AgentEvent(agent: agent, session: "late", kind: .turnStart, ts: Date().addingTimeInterval(1)))
        #expect(again.kept.isEmpty)
        // × takes it away as any other.
        store.keep(s)
        store.hide(s)
        #expect(store.shown.isEmpty && store.kept.isEmpty)
    }

    /// Kept before it left: it does not leave on time like the others; no longer kept, it goes by the usual rule.
    @Test func aChatKeptInTheListDoesNotLeave() {
        let store = store([state("mine", hoursAgo: 0.1), state("other", hoursAgo: 0.1)])
        defer { store.kept = [:] }
        let s = store.sessions["\(agent):mine"]!
        store.keep(s)
        #expect(Set(ids(store.shown)) == ["mine", "other"])
        store.tick(now: Date().addingTimeInterval(5 * 3600))
        #expect(ids(store.shown) == ["mine"])
        #expect(ids(store.earlier) == ["other"])
        store.unkeep(s)
        #expect(store.shown.isEmpty)
        #expect(Set(ids(store.earlier)) == ["mine", "other"])
    }

    /// Merely opening an old chat is no activity: Claude moves `lastActivityAt` and, for a command cut off with
    /// the previous process, queues a notice that starts no turn. A finished command's notice does start one.
    @Test func openingAnOldChatIsNoActivity() {
        let now = Date().timeIntervalSince1970 * 1000
        func record(_ sid: String, turnHoursAgo h: Double, openedMinutesAgo m: Double) -> AppChatState {
            ClaudeChatStateSource.state(Data("""
            {"cliSessionId":"\(sid)","sessionId":"local_\(sid)","title":"\(sid)","createdAt":\(now - 9e8),
             "lastTurnEdgeAt":\(now - h * 3.6e6),"lastFocusedAt":\(now - m * 6e4),"lastActivityAt":\(now - m * 6e4)}
            """.utf8))!
        }
        let store = store([record("days", turnHoursAgo: 96, openedMinutesAgo: 1), record("five", turnHoursAgo: 5, openedMinutesAgo: 1),
                           record("two", turnHoursAgo: 2, openedMinutesAgo: 60)])
        #expect(store.shown.isEmpty)
        #expect(ids(store.earlier) == ["two", "five"])

        let src = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let ts = ISO8601DateFormatter().string(from: Date())
        func notice(_ status: String) -> [AgentEvent] {
            [#"{"type":"queue-operation","operation":"enqueue","timestamp":"\#(ts)","sessionId":"five","content":"<task-notification>\n<task-id>b1</task-id>\n<status>\#(status)</status>\n</task-notification>"}"#,
             #"{"type":"queue-operation","operation":"dequeue","timestamp":"\#(ts)","sessionId":"five"}"#]
                .flatMap { src.parse(Data($0.utf8), session: "five") }
        }
        store.hide(store.sessions["\(agent):five"]!)
        for e in notice("stopped") { store.apply(e) }
        #expect(store.shown.isEmpty)
        #expect(ids(store.earlier) == ["two", "five"])
        #expect(notice("completed").map(\.kind) == [.taskEnd, .turnStart])
    }

    /// However many chats there are, the "Earlier" line is in sight; opened, its chats get the room.
    @Test func theLineIsAlwaysInSight() {
        let line = Metrics.earlierLine, gap = Metrics.rowSpacing
        #expect(ChatsAndEarlier.fit([200], in: 600) == [200])
        #expect(ChatsAndEarlier.fit([200, line, 300], in: 600) == [200, line, 300])
        let closed = ChatsAndEarlier.fit([900, line], in: 400)
        #expect(closed == [400 - line - gap, line])
        let open = ChatsAndEarlier.fit([900, line, 900], in: 600)
        #expect(open == [Metrics.minHeight, line, 600 - Metrics.minHeight - line - 2 * gap])
        // A few earlier chats take only what they need.
        #expect(ChatsAndEarlier.fit([900, line, 50], in: 600) == [600 - 50 - line - 2 * gap, line, 50])
    }

    /// ↑↓ go on into the opened list, not into a closed one.
    @Test func arrowsReachTheOpenedList() {
        let store = store([state("fresh", hoursAgo: 0.1), state("old", hoursAgo: 5)])
        let ui = NotchUIState()
        let kb = PanelKeyboard(model: AppModel(store: store, system: SystemMonitor(), ports: PortsModel(), processes: ProcessMonitor(), ui: ui))
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)!
        for _ in 0..<2 { _ = kb.handle(down) }
        #expect(ui.selected == "\(agent):fresh")
        ui.earlierOpen = true
        _ = kb.handle(down)
        #expect(ui.selected == "\(agent):old")
    }
}
