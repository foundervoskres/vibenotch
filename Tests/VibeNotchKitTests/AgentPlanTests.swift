import Foundation
import Testing
@testable import VibeNotchKit

@Suite struct AgentPlanTests {
    let three: [String: Any] = ["items": [["content": "Read the code", "status": "completed"],
                                          ["content": "Write the fix", "status": "in_progress"],
                                          ["content": "Run the tests", "status": "pending"]]]

    func plan(_ input: [String: Any], tool: String = "mcp__ccd_turn__update_plan", from p: AgentPlan = AgentPlan()) -> AgentPlan? {
        AgentPlan.update(tool: tool, input: input).map { p.applying($0) }
    }

    @Test func claudeAppFullList() {
        let p = plan(three)
        #expect(p?.steps.map(\.status) == [.done, .active, .pending])
        #expect(p?.current == 1)
    }

    @Test func claudeAppAdvance() {
        let p = plan(["advance": true], from: plan(three)!)
        #expect(p?.steps.map(\.status) == [.done, .done, .active])
        // The last step done: nothing in progress any more.
        #expect(plan(["advance": true], from: p!)?.current == nil)
    }

    @Test func claudeAppOutOfOrder() {
        let four = AgentPlan(steps: ["a", "b", "c", "d"].map { AgentPlan.Step($0, .pending) })
        let p = plan(["done": [1, 2], "start": 4], from: four.applying(.move(start: 0)))
        #expect(p?.steps.map(\.status) == [.done, .done, .pending, .active])
        // Past the last step: back to the one skipped.
        #expect(plan(["advance": true], from: p!)?.steps.map(\.status) == [.done, .done, .active, .done])
    }

    /// Two steps at once, as the Claude app shows them: a start leaves the other one in progress.
    @Test func claudeAppSeveralInProgress() {
        let two = plan(["start": 3], from: plan(three)!)
        #expect(two?.steps.map(\.status) == [.done, .active, .active])
        #expect(two?.current == 1)
        #expect(plan(["done": [2]], from: two!)?.steps.map(\.status) == [.done, .done, .active])
        // All in one call: done, then start, then advance.
        let four = AgentPlan(steps: ["a", "b", "c", "d"].map { AgentPlan.Step($0, .pending) })
        #expect(plan(["done": [1], "start": 2, "advance": true], from: four)?.steps.map(\.status) == [.done, .done, .active, .pending])
    }

    @Test func todoWriteUsesActiveForm() {
        let p = plan(["todos": [["content": "Run tests", "status": "in_progress", "activeForm": "Running tests"],
                                ["content": "Ship", "status": "pending", "activeForm": "Shipping"]]], tool: "TodoWrite")
        #expect(p?.steps.first?.activeText == "Running tests")
        #expect(p?.current == 0)
    }

    @Test func codexPlan() {
        let p = plan(["explanation": "x", "plan": [["step": "Migrate", "status": "completed"], ["step": "Verify", "status": "in_progress"]]],
                     tool: "update_plan")
        #expect(p?.steps.map(\.text) == ["Migrate", "Verify"])
        #expect(p?.current == 1)
    }

    @Test func unknownFormatIsNoPlan() {
        #expect(AgentPlan.update(tool: "TodoWrite", input: ["todos": [["content": "x", "status": "blocked"]]]) == nil)
        #expect(AgentPlan.update(tool: "mcp__ccd_turn__update_plan", input: ["scope": "first_task"]) == nil)
        #expect(AgentPlan.update(tool: "Bash", input: ["command": "ls"]) == nil)
    }
}

/// The first line of an agent's answer: what it says, not its markdown.
@Suite struct FirstLineTests {
    @Test func plainAndDecorated() {
        #expect(ReplyText.firstLine("Готово, тесты проходят.\nДетали ниже.") == "Готово, тесты проходят.")
        #expect(ReplyText.firstLine("- **Сборка** проходит") == "Сборка проходит")
        #expect(ReplyText.firstLine("1. First step done") == "First step done")
        #expect(ReplyText.firstLine("- [x] Создать папку") == "Создать папку")
        #expect(ReplyText.firstLine("- [x] Выполнить sleep 30\n- [x] Записать файл\n\nГотово") == "Готово")
    }

    @Test func endingQuestion() {
        #expect(ReplyText.endingQuestion("- [x] Done\n\nКаким цветом сделать кнопку?\n") == "Каким цветом сделать кнопку?")
        #expect(ReplyText.endingQuestion("Is it fine? Yes.\nAll done.") == nil)
        #expect(ReplyText.endingQuestion("**Which one?**") == "Which one?")
        // A long answer is cut, its question is not.
        #expect(ReplyText.endingQuestion(ReplyText.kept(String(repeating: "Word. ", count: 500) + "\n\nWhich one?\n")) == "Which one?")
    }

    @Test func headingsAreSkipped() {
        #expect(ReplyText.firstLine("**Что меняется:**\n\nСтрока Mac обновляется раз в 5 с.") == "Строка Mac обновляется раз в 5 с.")
        #expect(ReplyText.firstLine("## Summary\n\nThe build passes.") == "The build passes.")
        #expect(ReplyText.firstLine("**Done.** The build passes.") == "Done. The build passes.")   // bold start, more after it
    }

    @Test func onlyAHeadingIsStillSomething() {
        #expect(ReplyText.firstLine("## Готово") == "Готово")
        #expect(ReplyText.firstLine("\n\n") == nil)
    }
}

/// Timers that will wake a Claude session, from its Stop hook (`session_crons`).
@Suite struct WakeupTests {
    func stop(_ crons: Any?) -> AgentEvent? {
        var j: [String: Any] = ["session_id": "s1", "hook_event_name": "Stop", "cwd": "/p"]
        if let crons { j["session_crons"] = crons }
        return HookAdapters.claude(j)
    }

    @Test func readsTheTimers() {
        let e = stop([["id": "a1", "schedule": "40 15 28 11 *", "recurring": false, "prompt": "check the deploy"],
                      ["id": "b2", "schedule": "*/20 * * * *", "recurring": true, "prompt": "/loop status"]])
        #expect(e?.wakeups == [.init(id: "a1", schedule: "40 15 28 11 *"), .init(id: "b2", schedule: "*/20 * * * *")])
    }

    @Test func emptyMissingOrBroken() {
        #expect(stop([])?.wakeups == [])                                       // no timers
        #expect(stop(nil)?.wakeups == nil)                                     // not said
        #expect(stop("nonsense")?.wakeups == nil)
        #expect(stop([["id": "x"], ["schedule": "* * * * *"], ["id": "ok", "schedule": "0 9 * * *"]])?.wakeups
                == [.init(id: "ok", schedule: "0 9 * * *")])
    }

    @Test func roundTrip() {
        var e = AgentEvent(agent: "x", session: "1", kind: .turnEnd, ts: Date(timeIntervalSince1970: 1_800_000_000))
        e.wakeups = [.init(id: "w", schedule: "*/20 * * * *")]
        let back = AgentEvent(json: e.toJSON())
        #expect(back?.wakeups == e.wakeups)
        #expect(AgentEvent(json: AgentEvent(agent: "x", session: "1", kind: .turnEnd).toJSON())?.wakeups == nil)
    }

    @Test func codexChecklistInAMessage() {
        let text = "Next:\n\n- [x] Run the admin tests\n- [ ] Restart the backend tests\n- [ ] Check the types\n\nI'll mark progress."
        #expect(AgentPlan.checklist(text)?.map(\.status) == [.done, .active, .pending])
        #expect(AgentPlan.checklist(text)?[1].text == "Restart the backend tests")
        // All checked: finished, nothing in progress.
        #expect(AgentPlan.checklist("- [x] a\n- [X] b")?.contains { $0.status != .done } == false)
        // A single box or plain bullets are not a plan.
        #expect(AgentPlan.checklist("- [ ] only one") == nil)
        #expect(AgentPlan.checklist("- a\n- b") == nil)
    }
}
