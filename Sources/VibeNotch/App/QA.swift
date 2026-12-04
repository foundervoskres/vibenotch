import AppKit
import SwiftUI
import VibeNotchKit

/// `make qa`: VibeNotch runs its own end-to-end check. Events come in by the real paths — the hook
/// helper fed Claude's hook JSON on stdin, made-up Claude transcripts and Codex rollouts in a folder of
/// its own (`VIBENOTCH_ROOT`) — and the driver uses the same entry points as the pointer, the shortcut
/// and the buttons. Each step checks the state and captures the panel's own window; the
/// report goes to `VIBENOTCH_QA_OUT`. Only with `--qa` and `VIBENOTCH_ROOT`: nothing real is read.
/// It stays out of the user's way: the real VibeNotch keeps running (the run's panel covers its notch for
/// the run), and the run's panel never takes the mouse, the keyboard or the focus.
extension AppDelegate {
    func startQA() {
        store.runningAgents = Set(AgentInfo.known)
        system.showDemoValues()
        ports.showDemoPorts()
        usage.showDemo()
        notch.frozen = true
        // Over the real VibeNotch (which keeps running): a window macOS sees as covered is not redrawn,
        // and its captures would show stale frames.
        notch.window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        frontApp = { "com.apple.Terminal" }
        // Chats are opened in no app: the driver only notes which one would open.
        let run = QARun(app: self)
        notch.pointer = { run.pointer }
        notch.onOpenIsland = { i in if let k = i.sessionKey { run.opened.append(k) } }

        startEventSources()
        Task { @MainActor in exit(await run.run() ? 0 : 1) }
    }
}

@MainActor
final class QARun {
    private let app: AppDelegate
    private var store: SessionStore { app.store }
    private var notch: NotchController { app.notch }
    private var ui: NotchUIState { app.notch.ui }
    private let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIBENOTCH_ROOT"] ?? NSTemporaryDirectory())
    private let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIBENOTCH_QA_OUT"] ?? NSTemporaryDirectory())
    /// Chats the driver opened (a click on an event).
    var opened: [String] = []
    /// The driver's pointer (the real one is ignored).
    var pointer = NSPoint(x: -10_000, y: -10_000)

    private struct Step {
        var name: String
        var problems: [String] = []
        var notes: [String] = []
        var shots: [String] = []
        /// Its chats, taken off the list at the end (the row's ✕), so the next step's rows are on screen.
        var sessions: [String] = []
        var pass: Bool { problems.isEmpty }
    }
    private var steps: [Step] = []
    private var cur = Step(name: "")

    init(app: AppDelegate) { self.app = app }

    // MARK: Run

    func run() async -> Bool {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await sleep(2.5)
        if let d = CGSessionCopyCurrentDictionary() as? [String: Any], (d["CGSSessionScreenIsLocked"] as? Bool) == true {
            print("QA: the screen is locked; screenshots would show the lock screen. Unlock and run again.")
            return false
        }
        guard ui.placement == .notch, NotchController.notchScreen != nil else {
            print("QA: needs the built-in screen with a notch.")
            return false
        }
        ui.look = .glass
        malloc_zone_pressure_relief(nil, 0)
        let memStart = footprintMB()

        await plan()
        await permissionAllow()
        await permissionDeny()
        await permissionAgentInFront()
        await permissionAgentActivated()
        await codex()
        await panel()
        await memory(start: memStart)

        writeReport()
        let failed = steps.filter { !$0.pass }
        print("QA: \(steps.count - failed.count) passed, \(failed.count) failed — \(out.appendingPathComponent("report.md").path)")
        return failed.isEmpty
    }

    private func begin(_ name: String) { cur = Step(name: name) }
    private func end() {
        for sid in cur.sessions { if let s = store.session(key(sid)) { store.hide(s) } }
        steps.append(cur)
        print("\(cur.pass ? "PASS" : "FAIL")  \(steps.count). \(cur.name)" + (cur.pass ? "" : " — " + cur.problems.joined(separator: "; ")))
    }
    private func expect(_ ok: Bool, _ what: String) { if !ok { cur.problems.append(what) } }
    private func note(_ s: String) { cur.notes.append(s) }

    // MARK: Scenarios

    /// A chat works through a plan (a working dot, its row with the step), then its turn ends: "done" under
    /// the notch, a click on it opens the chat.
    private func plan() async {
        begin("Chat working with a plan, then its done event")
        let sid = "qa-plan"
        await start(sid, title: "QA: plan")
        transcript(sid, tool: "mcp__ccd_turn__update_plan", input: ["items": [
            ["content": "Make the folder", "status": "in_progress"],
            ["content": "Write the file", "status": "pending"],
            ["content": "Check the result", "status": "pending"],
        ]])
        let s = await session(sid)
        let live = await wait(4) { s.flatMap { self.store.livePlan($0) }?.current != nil }
        expect(live, "no live plan")
        expect(s?.status == .working, "status \(String(describing: s?.status)), not working")
        let dot = store.providerGroups.first { $0.agent == AgentInfo.claude }?.dots.first { $0.key == key(sid) }
        expect(dot?.status == .working, "notch dot is \(String(describing: dot?.status)), not working (clay)")
        await openByHover()
        await shot("plan-open", open: true)
        await closeByLeaving()
        await hook("Stop", sid, ["last_assistant_message": "Created the folder and the file; all checks pass."])
        let shown = await wait(3) { self.ui.mode == .island && self.ui.island?.kind == .done }
        expect(shown, "no done event (mode \(ui.mode))")
        if let i = ui.island {
            expect(i.subtitle == "QA: plan", "event names \(i.subtitle ?? "nothing"), not the chat")
            expect(i.text?.contains("Created the folder") == true, "event text: \(i.text ?? "none")")
        }
        await shot("plan-done", open: false)
        notch.islandClicked()
        expect(opened.last == key(sid), "a click on the event opened \(opened.last ?? "nothing")")
        await clear()
        end()
    }

    /// A permission request with another app in front: held, Allow and Deny answer the hook.
    private func permissionAllow() async {
        begin("Permission: Allow in the notch answers the hook with allow")
        let r = await permission("qa-perm-allow", "QA: permission, allow", command: "mkdir -p build/qa-output") { s in
            self.store.answer(s, allow: true)   // the Allow button's action
        }
        expect(r.output.contains(#""behavior":"allow""#), "hook printed: \(r.output.isEmpty ? "nothing" : r.output)")
        expect(await wait(2) { self.ui.mode != .island || self.ui.island?.sessionKey != self.key("qa-perm-allow") }, "the event stayed after the answer")
        await clear()
        end()
    }

    private func permissionDeny() async {
        begin("Permission: Deny in the notch answers the hook with deny")
        let r = await permission("qa-perm-deny", "QA: permission, deny", command: "rm -rf build/qa-output") { s in
            self.store.answer(s, allow: false)   // the Deny button's action
        }
        expect(r.output.contains(#""behavior":"deny""#), "hook printed: \(r.output.isEmpty ? "nothing" : r.output)")
        await clear()
        end()
    }

    private func permissionAgentInFront() async {
        begin("Permission with the agent's app in front: hook released at once")
        let sid = "qa-perm-front"
        await start(sid, title: "QA: permission, app in front")
        app.frontApp = { "com.anthropic.claudefordesktop" }
        let r = await hook("PermissionRequest", sid, ["tool_name": "Bash", "tool_input": ["command": "ls build"]])
        app.frontApp = { "com.apple.Terminal" }
        expect(r.output.isEmpty, "hook printed: \(r.output)")
        expect(r.seconds < 1.5, String(format: "hook took %.1f s", r.seconds))
        let s = await session(sid)
        expect(await wait(2) { s?.status == .waiting }, "chat is \(String(describing: s?.status)), not waiting")
        expect(s?.permission?.replyId == nil, "the notch still offers an answer")
        note(String(format: "hook returned after %.2f s", r.seconds))
        await clear()
        end()
    }

    private func permissionAgentActivated() async {
        begin("Permission: switching to the agent's app releases the held hook")
        var released = 0.0
        let r = await permission("qa-perm-activate", "QA: permission, then app", command: "ls build") { _ in
            released = Date().timeIntervalSince1970
            self.app.appActivated("com.anthropic.claudefordesktop")   // what NSWorkspace reports
        }
        expect(r.output.isEmpty, "hook printed: \(r.output)")
        let after = r.endedAt - released
        expect(after < 1.5, String(format: "hook returned %.1f s after the switch", after))
        expect(store.session(key("qa-perm-activate"))?.permission?.replyId == nil, "the notch still offers an answer")
        await clear()
        end()
    }

    /// Codex, read from its rollout files: a working chat, then done.
    private func codex() async {
        begin("Codex from its rollout files: working, then done")
        let id = "0199aa00-0000-7000-8000-00000000c0de"
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let dir = root.appendingPathComponent(String(format: "codex/sessions/%04d/%02d/%02d", c.year!, c.month!, c.day!))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("rollout-qa-\(id).jsonl")
        append(file, ["timestamp": iso(), "type": "session_meta", "payload": ["id": id, "cwd": "/tmp/qa-codex"]])
        append(file, ["timestamp": iso(), "type": "event_msg", "payload": ["type": "task_started"]])
        let key = "codex:\(id)"
        expect(await wait(4) { self.store.session(key)?.status == .working }, "Codex chat: \(String(describing: store.session(key)?.status))")
        append(file, ["timestamp": iso(), "type": "event_msg", "payload": ["type": "task_complete", "last_agent_message": "Ran the shell command."]])
        expect(await wait(4) { self.store.session(key)?.status == .idle }, "Codex chat after the turn: \(String(describing: store.session(key)?.status))")
        expect(await wait(3) { self.ui.island?.sessionKey == key && self.ui.island?.kind == .done }, "no done event for Codex")
        await shot("codex-done", open: false)
        await clear()
        if let c = store.session(key) { store.hide(c) }
        end()
    }

    /// The panel is drawn and goes without a trace: in both looks by the pointer, then by the shortcut.
    private func panel() async {
        begin("Panel: drawn when open, nothing left when closed; by the pointer in both looks, by the shortcut locked")
        await start("qa-panel", title: "QA: panel")
        for look in [NotchUIState.Look.classic, .glass] {
            ui.look = look
            await sleep(0.3)
            await openByHover()
            await shot("panel-\(look.rawValue)-open", open: true)
            await closeByLeaving()
            await shot("panel-\(look.rawValue)-closed", open: false)
        }
        app.shortcutPressed()
        expect(await wait(1) { self.ui.isExpanded && self.ui.pinned }, "shortcut: expanded=\(ui.isExpanded) pinned=\(ui.pinned)")
        move(to: point(500))
        await shot("panel-shortcut-open", open: true)
        expect(ui.isExpanded, "the locked panel closed with the pointer away")
        app.shortcutPressed()
        expect(await wait(1) { !self.ui.isExpanded && !self.ui.pinned }, "the second shortcut did not close it: expanded=\(ui.isExpanded) pinned=\(ui.pinned)")
        await shot("panel-shortcut-closed", open: false)
        end()
    }

    /// Memory before and after the run.
    private func memory(start: Double) async {
        begin("Memory before and after the run")
        await sleep(1)
        malloc_zone_pressure_relief(nil, 0)
        let endMB = footprintMB()
        note(String(format: "%.0f MB → %.0f MB", start, endMB))
        expect(endMB < 100, String(format: "%.0f MB after the run (budget 100 MB)", endMB))
        end()
    }

    // MARK: Driving

    private func key(_ sid: String) -> String { "claude-code:\(sid)" }

    /// A point on the notch's centre line, `dy` below the top of the screen.
    private func point(_ dy: CGFloat) -> NSPoint {
        let f = NotchController.notchScreen?.frame ?? .zero
        return NSPoint(x: f.midX, y: f.maxY - dy)
    }

    /// The pointer moves there, as the real one would report it.
    private func move(to p: NSPoint) {
        pointer = p
        notch.pointerMoved(to: p)
    }

    private func openByHover() async {
        move(to: point(ui.notchHeight + 40))   // coming up from below, through the area under the notch
        move(to: point(ui.notchHeight / 2))
        expect(await wait(1.5) { self.ui.isExpanded }, "pointing at the notch did not open the panel")
        await sleep(0.8)
    }

    private func closeByLeaving() async {
        move(to: point(500))
        expect(await wait(1.5) { !self.ui.isExpanded }, "the panel did not close when the pointer left")
        await sleep(0.7)
    }

    /// No event on screen or waiting: a click takes each away (the chat would open in its app).
    private func clear() async {
        for _ in 0..<6 {
            if ui.mode == .collapsed, await !wait(0.7, { self.ui.mode == .island }) { return }
            if ui.mode == .island { notch.islandClicked() }
            _ = await wait(1.5) { self.ui.mode == .collapsed }
        }
    }

    /// A chat that has started a turn.
    private func start(_ sid: String, title: String) async {
        cur.sessions.append(sid)
        await hook("SessionStart", sid, ["session_title": title])
        await hook("UserPromptSubmit", sid, ["session_title": title, "prompt": "QA prompt for \(sid)"])
        _ = await wait(2) { self.store.session(self.key(sid))?.status == .working }
    }

    private func session(_ sid: String) async -> AgentSession? {
        _ = await wait(2) { self.store.session(self.key(sid)) != nil }
        return store.session(key(sid))
    }

    /// A permission request held in the notch; `answer` acts on it, then the hook's output.
    private func permission(_ sid: String, _ title: String, command: String,
                            answer: @escaping (AgentSession) -> Void) async -> (output: String, endedAt: Double) {
        await start(sid, title: title)
        let request = Task { await self.hook("PermissionRequest", sid, ["tool_name": "Bash", "tool_input": ["command": command]]) }
        let s = await session(sid)
        let held = await wait(3) { s?.permission?.replyId != nil }
        expect(held, "the request is not held in the notch")
        expect(await wait(2) { self.ui.island?.kind == .permission && self.ui.island?.sessionKey == self.key(sid) }, "no permission event")
        expect(s?.status == .waiting, "chat is \(String(describing: s?.status)), not waiting")
        expect(s?.permission?.detail?.contains(command) == true || s?.permission?.tool?.contains(command) == true, "the event does not show the command")
        if held { await shot(sid, open: false) }
        if let s, held { answer(s) }
        let r = await request.value
        return (r.output, Date().timeIntervalSince1970)
    }

    private var helper: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/vibenotch-hook").path }

    /// `vibenotch-hook claude` with a Claude hook payload on stdin, as Claude runs it.
    @discardableResult
    private func hook(_ event: String, _ sid: String, _ extra: [String: Any]) async -> (output: String, seconds: Double) {
        var j: [String: Any] = ["hook_event_name": event, "session_id": sid, "cwd": "/tmp/qa-project",
                                "transcript_path": transcriptURL(sid).path]
        for (k, v) in extra { j[k] = v }
        let data = (try? JSONSerialization.data(withJSONObject: j)) ?? Data()
        return await Self.run(helper, ["claude"], stdin: data)
    }

    nonisolated private static func run(_ path: String, _ args: [String], stdin: Data?) async -> (output: String, seconds: Double) {
        await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                let input = Pipe(), output = Pipe()
                p.standardInput = input
                p.standardOutput = output
                p.standardError = FileHandle.nullDevice
                let t0 = Date()
                do { try p.run() } catch { c.resume(returning: ("", 0)); return }
                if let stdin { input.fileHandleForWriting.write(stdin) }
                try? input.fileHandleForWriting.close()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: (String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), Date().timeIntervalSince(t0)))
            }
        }
    }

    // MARK: Files the agents would write

    private func transcriptURL(_ sid: String) -> URL {
        root.appendingPathComponent("claude/projects/-tmp-qa-project/\(sid).jsonl")
    }

    /// An assistant message in the chat's transcript calling `tool`.
    private func transcript(_ sid: String, tool: String, input: [String: Any]) {
        let url = transcriptURL(sid)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        append(url, ["cwd": "/tmp/qa-project", "sessionId": sid, "timestamp": iso(), "type": "assistant", "uuid": UUID().uuidString,
                     "message": ["role": "assistant", "content": [["type": "tool_use", "id": "toolu_qa_\(UUID().uuidString.prefix(8))",
                                                                   "name": tool, "input": input]]]])
    }

    private func append(_ url: URL, _ line: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    private func iso(_ d: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    // MARK: Screen

    /// Captures the panel's window and checks what is drawn: open, something opaque under the rows (glass
    /// or black); closed, both sample spots are empty (no empty glass, no panel left).
    private func shot(_ name: String, open: Bool) async {
        await sleep(0.6)   // the spring settles
        guard let rep = await capture(name) else { expect(false, "no screenshot \(name)"); return }
        let a = alpha(rep, 43, 120), b = alpha(rep, 340, 260)
        if open {
            expect(a > 0.5, "\(name): nothing drawn behind the rows (opacity \(a))")
        } else {
            expect(a < 0.05 && b < 0.05, "\(name): closed, but something is left on screen (opacity \(a), \(b))")
        }
    }

    /// Only the panel's own window (`screencapture -l`), whatever covers it: nothing of the user's screen.
    private func capture(_ name: String) async -> NSBitmapImageRep? {
        let url = out.appendingPathComponent(name + ".png")
        // Once more if the window server could not make the image (it happens now and then).
        for attempt in 0..<2 {
            if attempt > 0 { await sleep(0.5) }
            _ = await Self.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(notch.window.windowNumber)", url.path], stdin: nil)
            if let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data) {
                cur.shots.append(url.lastPathComponent)
                return rep
            }
        }
        return nil
    }

    /// Average opacity of a 4×4 pt block at (x, y) points from the window's top left.
    private func alpha(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> Double {
        let scale = CGFloat(rep.pixelsWide) / 680
        var sum = 0.0, n = 0.0
        for dx in 0..<Int(4 * scale) {
            for dy in 0..<Int(4 * scale) {
                guard let c = rep.colorAt(x: Int(x * scale) + dx, y: Int(y * scale) + dy) else { continue }
                sum += c.alphaComponent; n += 1
            }
        }
        return n > 0 ? (sum / n * 100).rounded() / 100 : -1
    }

    private func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    // MARK: Waiting

    private func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    private func wait(_ timeout: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            await sleep(0.1)
        }
        return cond()
    }

    // MARK: Report

    private func writeReport() {
        var md = "# VibeNotch QA\n\n\(Date())\n\n| # | Step | Result | Details | Screenshots |\n|---|---|---|---|---|\n"
        for (i, s) in steps.enumerated() {
            let details = (s.problems + s.notes).joined(separator: "<br>").replacingOccurrences(of: "|", with: "\\|")
            let shots = s.shots.map { "[\($0)](\($0))" }.joined(separator: " ")
            md += "| \(i + 1) | \(s.name) | \(s.pass ? "PASS" : "**FAIL**") | \(details) | \(shots) |\n"
        }
        let failed = steps.filter { !$0.pass }.count
        md += "\n**\(steps.count - failed) passed, \(failed) failed.**\n"
        try? md.write(to: out.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
    }
}
