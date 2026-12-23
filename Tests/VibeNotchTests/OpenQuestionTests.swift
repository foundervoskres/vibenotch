import Foundation
import Testing
import VibeNotchKit
@testable import VibeNotch

/// A chat that asked the user something waits for the user, whatever it still runs: only the user's own
/// message answers it, not a turn the agent began by itself.
@MainActor
@Suite struct OpenQuestionTests {
    let agent = AgentInfo.claude
    var key: String { "\(agent):s1" }

    func store() -> (SessionStore, () -> [Island]) {
        let store = SessionStore()
        store.runningAgents = [agent]
        var islands: [Island] = []
        store.onIsland = { islands.append($0) }
        return (store, { islands })
    }

    func ev(_ kind: AgentEvent.Kind, ago: TimeInterval, _ message: String? = nil, task: String? = nil) -> AgentEvent {
        var e = AgentEvent(agent: agent, session: "s1", kind: kind, ts: Date().addingTimeInterval(-ago), cwd: "/p")
        e.message = message
        e.task = task.map { .init(id: $0, description: "watch the build", type: "monitor") }
        return e
    }

    /// The agent woke by itself (a Monitor's event, a finished command, a timer): taken from its queue, and
    /// the prompt hook comes for it too.
    func woken(ago: TimeInterval) throws -> [AgentEvent] {
        var e = ev(.turnStart, ago: ago)
        e.queued = true
        var hook = try #require(HookAdapters.claude(["session_id": "s1", "hook_event_name": "UserPromptSubmit",
                                                     "prompt": "<task-notification><event>tick</event></task-notification>"]))
        hook.ts = e.ts
        #expect(hook.message == nil)
        return [hook, e]
    }

    /// The user writes: the hook starts the turn, the transcript says whose words they are.
    func written(ago: TimeInterval) -> [AgentEvent] {
        var line = ev(.turnStart, ago: ago)
        line.typed = true
        return [ev(.turnStart, ago: ago, "yes"), line]
    }

    /// A question on the turn's card, a Monitor still running.
    func asked() -> (SessionStore, AgentSession, () -> [Island]) {
        let (store, islands) = store()
        store.apply(ev(.turnStart, ago: 28))
        store.apply(ev(.toolEnd, ago: 27, task: "m"))
        var card = ev(.turnRecap, ago: 26, "Fixed.")
        card.ask = "Restart the bot?"
        store.apply(card)
        store.apply(ev(.turnEnd, ago: 25, "Fixed.\nRestart the bot?"))
        return (store, store.sessions[key]!, islands)
    }

    @Test func theAgentsOwnTurnLeavesItOpen() throws {
        let (store, s, islands) = asked()
        #expect(store.attention(s) == .done)
        store.apply(try woken(ago: 20))
        #expect(store.attention(s) == .working)
        store.apply(ev(.turnEnd, ago: 19, "The build moved on. Still waiting for your answer."))
        #expect(store.attention(s) == .done && s.asksFor == "Restart the bot?")
        #expect(islands().map(\.text) == ["Restart the bot?"])   // said once
        s.watchedAt = Date()
        #expect(store.attention(s) == .read)
        // The registry's "busy" does not say whose turn it is.
        store.apply(ev(.turnStart, ago: 15), real: false)
        store.apply(ev(.turnEnd, ago: 14), real: false)
        #expect(s.asksFor == "Restart the bot?")
        // The user writes: answered, and the Monitor is what it waits for now.
        store.apply(written(ago: 10))
        store.apply(ev(.turnEnd, ago: 5, "Restarted."))
        #expect(s.asksFor == nil && store.attention(s) == .background)
    }

    /// A turn of its own that ends with another question asks that one, and says so.
    @Test func aNewQuestionTakesItsPlace() throws {
        let (store, s, islands) = asked()
        store.apply(try woken(ago: 20))
        store.apply(ev(.turnEnd, ago: 5, "The build failed.\nRoll it back?"))
        #expect(s.asksFor == "Roll it back?")
        #expect(islands().map(\.text) == ["Restart the bot?", "Roll it back?"])
    }

    /// While its question is open, a turn of its own stops on a permission: that is what is shown.
    @Test func aPermissionIsNotHiddenByIt() throws {
        let (store, s, islands) = asked()
        store.apply(try woken(ago: 20))
        var e = ev(.permissionRequest, ago: 10)
        e.tool = .init(name: "Bash", summary: "Bash: make deploy")
        e.detail = "make deploy"
        e.replyId = "r1"
        store.apply(e)
        #expect(s.request?.detail == "make deploy" && s.question == nil)
        #expect(islands().last?.kind == .permission)
        store.answer(s, allow: false)
        store.apply(ev(.turnEnd, ago: 1, "Not deployed."))
        #expect(s.asksFor == "Restart the bot?")
    }

    /// A long first line: the transcript has all of it, and so has the hook's event over the socket. They are
    /// one answer.
    @Test func theHookSaysTheSameAsTheTranscript() throws {
        let (store, _) = store()
        store.apply(ev(.turnStart, ago: 20))
        store.apply(ev(.toolEnd, ago: 19, task: "m"))
        let text = String(repeating: "word ", count: 55) + "end.\n\nRestart it?"
        let hook = try #require(HookAdapters.claude(["session_id": "s1", "hook_event_name": "Stop", "last_assistant_message": text]))
        let sent = try #require(AgentEvent(json: hook.toJSON()))
        #expect(sent.message == text)
        store.apply(sent)
        store.apply(ev(.turnEnd, ago: 0, text))
        #expect(store.sessions[key]?.asksFor == "Restart it?")
    }

    func record(_ category: String, _ action: String, endedAgo: TimeInterval) throws -> AppChatState {
        let ms = Int((Date().timeIntervalSince1970 - endedAgo) * 1000)
        return try #require(ClaudeChatStateSource.state(Data("""
        {"cliSessionId":"s1","sessionId":"local_1","title":"Chat","lastTurnEdgeAt":\(ms),"lastFocusedAt":0,"lastAssistantUuid":"u",
         "postTurnSummary":{"status_category":"\(category)","status_detail":"","needs_action":"\(action)","summarizes_uuid":"u"}}
        """.utf8)))
    }

    /// No question in words, but Claude itself says the chat is blocked on the user: not "in the background".
    @Test func claudeSaysItNeedsTheUser() throws {
        let (store, islands) = store()
        store.apply(ev(.turnStart, ago: 20))
        store.apply(ev(.toolEnd, ago: 19, task: "m"))
        store.apply(ev(.turnEnd, ago: 10, "Ready. Say yes or no."))
        let s = store.sessions[key]!
        #expect(store.attention(s) == .background && islands().isEmpty)
        store.applyAppStates([try record("blocked", "Confirm the restart", endedAgo: 9)])
        #expect(store.attention(s) == .done && s.asksFor == "Confirm the restart")   // teal: amber is for scheduled runs
        #expect(islands().map(\.text) == ["Confirm the restart"])
        // The user writes; the same record read again says nothing of the new turn.
        store.apply(written(ago: 3))
        store.applyAppStates([try record("blocked", "Confirm the restart", endedAgo: 9)])
        store.apply(ev(.turnEnd, ago: 1, "Restarted."))
        #expect(s.asksFor == nil && store.attention(s) == .done)
    }

    /// The user writes while a command from before still runs: the answer is news at once, said once. Read, the
    /// chat is in the background with the command, timed from its start. Turns of its own stay quiet meanwhile.
    @Test(arguments: [false, true]) func anAnswerToTheUserIsNews(readBeforeItWakes: Bool) throws {
        let (store, islands) = store()
        store.apply(ev(.turnStart, ago: 28))
        store.apply(ev(.toolEnd, ago: 27, task: "m"))
        store.apply(ev(.turnEnd, ago: 26, "Watching the match."))
        let s = store.sessions[key]!
        #expect(store.attention(s) == .background && islands().isEmpty)
        store.apply(written(ago: 20))
        store.apply(ev(.turnEnd, ago: 15, "Eight bets today."))
        store.apply(ev(.turnEnd, ago: 14, "Eight bets today."))   // the same end from another source
        #expect(store.attention(s) == .done)
        #expect(islands().map(\.text) == ["Eight bets today."] && islands()[0].title == L.t("island.answered"))
        if readBeforeItWakes {
            s.watchedAt = Date().addingTimeInterval(-12)
            #expect(store.attention(s) == .background)
            #expect(s.runningSince == s.waitedTasks[0].startedAt)
        }
        store.apply(try woken(ago: 10))
        store.apply(ev(.turnEnd, ago: 5, "Half-time, still watching."))
        #expect(store.attention(s) == (readBeforeItWakes ? .background : .done))
        #expect(islands().count == 1)
        // The work is over, and so is the turn it woke: done.
        store.apply(try woken(ago: 4))
        store.taskEnded(key: s.key, id: "m")
        store.apply(ev(.turnEnd, ago: 2, "The match is over."))
        #expect(store.attention(s) == .done && islands().count == 2 && islands()[1].title.hasPrefix(L.t("island.done")))
    }

    /// Read back at launch, after Claude's record: what it says of the last turn stands.
    @Test func claudesWordOutlivesTheHistory() throws {
        let (store, _) = store()
        store.applyAppStates([try record("blocked", "Confirm the restart", endedAgo: 10)])
        store.apply(written(ago: 20) + [ev(.turnEnd, ago: 10, "Ready.")], replay: true)
        #expect(store.sessions[key]?.asksFor == "Confirm the restart")
    }

    /// Whose words a prompt is, Claude says itself; the user's may start with a tag or come mid-turn.
    @Test func theUsersPromptsInTheTranscript() {
        let source = ClaudeSource(deliver: { _, _ in }, deliverRegistry: { _, _ in })
        let at = Date().ISO8601Format()
        func kinds(_ line: String) -> [AgentEvent.Kind] {
            let read = source.parse(Data(line.utf8), session: "h", cutoff: History.cutoff)
            #expect(read == source.parse(Data(line.utf8), session: "h") && read.allSatisfy(\.typed))   // the same live
            return read.map(\.kind)
        }
        func user(_ origin: String, _ text: String) -> String {
            #"{"parentUuid":"p","type":"user","timestamp":"\#(at)","origin":{"kind":"\#(origin)"},"message":{"role":"user","content":"\#(text)"}}"#
        }
        func queued(_ origin: String) -> String {
            #"{"parentUuid":"p","attachment":{"type":"queued_command","prompt":[{"type":"text","text":"yes"}],"origin":{"kind":"\#(origin)"}},"type":"attachment","timestamp":"\#(at)"}"#
        }
        #expect(kinds(user("human", "<system-reminder>x</system-reminder> yes")) == [.turnStart])
        #expect(kinds(user("peer", "Report")).isEmpty)
        #expect(kinds(queued("human")) == [.turnStart])
        #expect(kinds(queued("task-notification")).isEmpty)
    }
}
