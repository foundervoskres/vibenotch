import Foundation
import VibeNotchKit
import SwiftUI

/// `VibeNotch --demo <scenario> [expanded|mac|hot|schedule|connected]`: synthetic chats for screenshots and checks,
/// no real sources. Scenarios: claude, codex, scheduled, wakeups, both-claude-first, both-codex-first, left-gone, many, stress, nested,
/// permission, question, open, readme, hero (the README's panel: every status, both agents, the schedule).
@MainActor
enum Demo {
    static func run(_ scenario: String, store: SessionStore, ui: NotchUIState) {
        store.runningAgents = ["claude-code", "codex"]
        let now = Date()
        var t = now.addingTimeInterval(-600)
        func chat(_ agent: String, _ id: String, _ project: String, _ title: String, _ status: SessionStatus, parent: String? = nil,
                  tasks: [String] = [], agents: [String] = []) {
            t = t.addingTimeInterval(5)
            var e = AgentEvent(agent: agent, session: id, kind: .turnStart, ts: t, cwd: "/tmp/\(project)")
            e.title = title
            e.parent = parent
            store.apply(e, replay: true)
            switch status {
            case .working:
                var tool = AgentEvent(agent: agent, session: id, kind: .toolStart, ts: t.addingTimeInterval(1))
                tool.tool = .init(name: "Edit", summary: "Edit src/app.ts")
                store.apply(tool, replay: true)
            case .waiting:
                var p = AgentEvent(agent: agent, session: id, kind: .permissionRequest, ts: t.addingTimeInterval(1))
                p.tool = .init(name: "Bash", summary: "Bash: npm run db:migrate")   // as the hook sends it
                p.detail = "npm run db:migrate -- --env staging"
                store.apply(p, replay: true)
            case .idle:
                var d = AgentEvent(agent: agent, session: id, kind: .turnEnd, ts: now.addingTimeInterval(-30))
                d.message = "Updated the **\(title.lowercased())**; all checks pass.\n\nDetails below…"
                store.apply(d, replay: false)
            case .error:
                var e = AgentEvent(agent: agent, session: id, kind: .turnError, ts: t.addingTimeInterval(1))
                e.message = "Tests failed"
                store.apply(e, replay: true)
            case .background:
                // Background commands started during the turn; the turn ended while they run.
                for (i, d) in tasks.enumerated() {
                    var e = AgentEvent(agent: agent, session: id, kind: .toolEnd, ts: now.addingTimeInterval(-Double(260 - i * 170)))
                    e.task = .init(id: "\(id)-\(i)", description: d, type: "shell")
                    store.apply(e, replay: true)
                }
                for (i, d) in agents.enumerated() {
                    var e = AgentEvent(agent: agent, session: id, kind: .toolEnd, ts: now.addingTimeInterval(-Double(200 - i * 60)))
                    e.task = .init(id: "\(id)-a\(i)", description: d, type: "subagent")
                    store.apply(e, replay: true)
                }
                var d = AgentEvent(agent: agent, session: id, kind: .turnEnd, ts: now.addingTimeInterval(-60))
                d.message = "Started the test suite and the build; I'll pick it up when they finish."
                store.apply(d, replay: true)
            }
        }
        /// A finished turn that ends with a question card (Claude desktop).
        func question(_ id: String, _ project: String, _ title: String) {
            chat("claude-code", id, project, title, .working)
            var r = AgentEvent(agent: "claude-code", session: id, kind: .turnRecap, ts: now.addingTimeInterval(-50))
            r.message = "The settings window has one section left."
            r.ask = "Remove the Agents section and keep one switch?"
            store.apply(r, replay: true)
            store.apply(AgentEvent(agent: "claude-code", session: id, kind: .turnEnd, ts: now.addingTimeInterval(-45)), replay: false)
        }
        func claude() {
            chat("claude-code", "c1", "api", "Auth refactor", .working)
            chat("claude-code", "c2", "web", "Checkout page", .waiting)
            chat("claude-code", "c3", "docs", "Release notes", .idle)
            chat("claude-code", "c8", "payments", "Payments migration", .background,
                 tasks: ["Run integration tests", "Build release bundle"])
        }
        func codex() {
            chat("codex", "x1", "mobile", "Push notifications", .working)
            chat("codex", "x2", "infra", "Terraform cleanup", .error)
        }

        /// A scheduled run as Claude's app records it (made up): how it ended, when.
        func run(_ task: String, _ id: String, _ title: String, hoursAgo: Double, _ outcome: RunOutcome? = nil) {
            var st = AppChatState(agent: "claude-code", sessionId: id, title: title)
            st.scheduledTaskId = task
            st.turnEndedAt = now.addingTimeInterval(-hoursAgo * 3600)
            st.activityAt = st.turnEndedAt
            st.startedAt = st.turnEndedAt?.addingTimeInterval(-180)
            st.outcome = outcome
            st.unread = outcome?.needsYou == true && hoursAgo < 24   // not opened yet
            store.appStates["claude-code:\(id)"] = st
        }

        /// Chats of the last day that left the list.
        func earlier() {
            for (agent, title, hours, reply) in [("claude-code", "Login bug", 1.0, "Fixed: the session expired too early."),
                                                 ("codex", "Offline sync", 2, "Sync works after a restart."),
                                                 ("claude-code", "Search ranking", 5, "Two options to choose from."),
                                                 ("claude-code", "Ranking benchmarks", 4.9, "The new order wins on 8 of 10 queries."),
                                                 ("claude-code", "Dark theme", 20, "Colours moved to tokens."),
                                                 ("claude-code", "Invoice export", 21, "CSV and PDF both work.")] {
                var st = AppChatState(agent: agent, sessionId: "e-\(title)", title: title, unread: false)
                st.hostId = "local_e-\(title)"
                // A sub-chat, started from the chat above it.
                if title == "Ranking benchmarks" { st.parentHostId = "local_e-Search ranking" }
                st.turnEndedAt = now.addingTimeInterval(-hours * 3600)
                store.applyAppStates([st])
                store.sessions["\(agent):e-\(title)"]?.lastReply = reply
            }
        }

        /// Scheduled tasks (made up): a daily one that ran fine, a weekday one whose last run failed,
        /// a weekly one running right now — each with its earlier runs.
        func scheduled() {
            func task(_ id: String, _ title: String, _ cron: String, ranHoursAgo: Double?) -> ScheduledTask {
                ScheduledTask(id: id, title: title, repeats: true, cron: Cron(cron),
                              lastRunAt: ranHoursAgo.map { now.addingTimeInterval(-$0 * 3600) })
            }
            store.scheduledTasks = [task("dependency-audit", "Morning dependency audit", "0 9 * * *", ranHoursAgo: 3),
                                    task("test-sweep", "Evening test sweep", "30 18 * * 1-5", ranHoursAgo: 20),
                                    task("changelog", "Weekly changelog draft", "0 10 * * 1", ranHoursAgo: nil),
                                    task("release-check", "Release readiness check", "0 */2 * * *", ranHoursAgo: 0),
                                    task("security", "Security review", "0 11 * * 5", ranHoursAgo: 2)]
            for (task, id, title, status) in [("dependency-audit", "s1", "Morning dependency audit", SessionStatus.idle),
                                              ("test-sweep", "s2", "Evening test sweep", .error),
                                              ("changelog", "s3", "Weekly changelog draft", .working),
                                              ("release-check", "s4", "Release readiness check", .waiting),
                                              ("security", "s5", "Security review", .idle)] {
                chat("claude-code", id, "tools", title, status)
                store.sessions["claude-code:\(id)"]?.scheduledTask = task
                store.latestRuns[task] = "claude-code:\(id)"
            }
            run("dependency-audit", "s1", "Morning dependency audit", hoursAgo: 3, .init(text: "No vulnerable packages; nothing to update"))
            run("dependency-audit", "s1b", "Morning dependency audit", hoursAgo: 27, .init(text: "Updated 3 packages; all checks pass"))
            run("dependency-audit", "s1c", "Morning dependency audit", hoursAgo: 51, .init(needsYou: true, text: "A major React update needs your OK"))
            run("test-sweep", "s2", "Evening test sweep", hoursAgo: 20)
            run("test-sweep", "s2b", "Evening test sweep", hoursAgo: 44, .init(text: "All 412 tests passed"))
            run("changelog", "s3", "Weekly changelog draft", hoursAgo: 0)
            run("changelog", "s3b", "Weekly changelog draft", hoursAgo: 168, .init(text: "Draft written to CHANGELOG.md"))
            run("release-check", "s4", "Release readiness check", hoursAgo: 0)
            run("release-check", "s4b", "Release readiness check", hoursAgo: 2, .init(text: "Ready to ship; no blockers"))
            run("security", "s5", "Security review", hoursAgo: 2, .init(needsYou: true, text: "Rotate the leaked staging key"))
        }

        /// Chats that set a timer to wake them (made up): a one-off in about 40 minutes, a loop every 20.
        func wakeups() {
            let soon = Calendar.current.dateComponents([.minute, .hour, .day, .month], from: now.addingTimeInterval(40 * 60))
            for (id, project, title, schedule) in [("w1", "infra", "Deploy check", "\(soon.minute!) \(soon.hour!) \(soon.day!) \(soon.month!) *"),
                                                   ("w2", "web", "Status loop", "*/20 * * * *")] {
                var start = AgentEvent(agent: "claude-code", session: id, kind: .turnStart, ts: now.addingTimeInterval(-120), cwd: "/tmp/\(project)")
                start.title = title
                store.apply(start, replay: true)
                var end = AgentEvent(agent: "claude-code", session: id, kind: .turnEnd, ts: now.addingTimeInterval(-60))
                end.message = "Scheduled a check; I'll pick it up when the timer fires."
                end.wakeups = [.init(id: "\(id)-t", schedule: schedule)]
                store.apply(end, replay: true)
            }
        }

        switch scenario {
        case "claude": claude()
        case "wakeups": claude(); wakeups()
        case "scheduled": claude(); scheduled()
        case "codex": codex()
        case "both-codex-first": codex(); claude()
        case "left-gone":
            claude(); codex()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                withAnimation(ui.spring) {
                    for id in ["c1", "c2", "c3"] { store.apply(AgentEvent(agent: "claude-code", session: id, kind: .sessionEnd), replay: true) }
                }
            }
        case "many":
            claude()
            chat("claude-code", "c4", "ml", "Training run", .working)
            chat("claude-code", "c5", "cli", "Flags", .idle)
            chat("claude-code", "c6", "site", "Pricing", .working)
            chat("claude-code", "c7", "billing", "Invoices", .waiting)
            codex()
        case "stress":
            // The most at once: a long plan with agents at work under it, long titles, many chats, earlier ones, the schedule.
            chat("claude-code", "s1", "brand", "App and GitHub branding, the pitch page and every ad frame for launch", .working)
            var plan = AgentEvent(agent: "claude-code", session: "s1", kind: .toolStart, ts: t.addingTimeInterval(2))
            plan.tool = .init(name: "TodoWrite", summary: "Plan")
            plan.plan = .replace([.init("Spawn marketer and critic agents", .done),
                                  .init("Fix the Codex icon and the Claude Code naming everywhere it appears", .active),
                                  .init("Collect critiques and pick directions", .pending),
                                  .init("Update the pitch page", .pending),
                                  .init("Lay out ad frames and covers", .pending),
                                  .init("Publish the concept for approval", .pending)])
            store.apply(plan, replay: true)
            for (i, d) in ["Performance marketer critique", "Creative director critique", "Copywriter alternatives",
                           "Launch strategist critique"].enumerated() {
                var e = AgentEvent(agent: "claude-code", session: "s1", kind: .toolEnd, ts: t.addingTimeInterval(3 + Double(i)))
                e.task = .init(id: "s1-\(i)", description: d, type: "agent")
                store.apply(e, replay: true)
            }
            chat("claude-code", "s2", "vibenotch", "Active task in the expanded list", .working)
            chat("claude-code", "s2a", "vibenotch", "Sub-chat with a rather long title that will not fit", .waiting, parent: "s2")
            chat("codex", "s3", "mobile-app", "Offline sync", .background, tasks: ["npm run test:watch", "xcodebuild -scheme App test"])
            question("s4", "settings", "Settings cleanup")
            chat("claude-code", "s5", "api", "Auth refactor", .error)
            chat("codex", "s6", "docs-site", "Getting started guide", .idle)
            chat("claude-code", "s7", "billing", "Invoices", .working)
            scheduled()
            earlier()
        case "nested":
            chat("claude-code", "p1", "vibenotch", "Notch utility", .working)
            chat("claude-code", "p1a", "vibenotch", "Collapsed notch redesign", .waiting, parent: "p1")
            chat("claude-code", "p1b", "vibenotch", "Protocol docs", .idle, parent: "p1")
            chat("claude-code", "p2", "web", "Checkout page", .idle)
            chat("codex", "x1", "mobile", "Push notifications", .working)
            chat("codex", "x1a", "mobile", "Subagent: write tests", .working, parent: "x1")
        case "permission":
            chat("claude-code", "c1", "api", "Auth refactor", .working)
            t = t.addingTimeInterval(5)
            var e = AgentEvent(agent: "claude-code", session: "c9", kind: .turnStart, ts: t, cwd: "/tmp/web")
            e.title = "Checkout page"
            store.apply(e, replay: true)
            // A request whose hook waits for an answer (no real hook in demo mode: the buttons only update the view).
            var p = AgentEvent(agent: "claude-code", session: "c9", kind: .permissionRequest, ts: Date())
            p.tool = .init(name: "Bash", summary: "Bash: npm run db:migrate")
            p.message = "Bash: npm run db:migrate"
            p.detail = "cd packages/api && npm run db:migrate -- --env staging && npm run test:e2e -- --grep checkout"
            p.replyId = "demo"
            store.apply(p, replay: false)
        case "question":
            // A question asked mid-turn (AskUserQuestion): no Allow / Deny, answered in the app.
            chat("claude-code", "c1", "api", "Auth refactor", .working)
            chat("claude-code", "c9", "web", "Checkout page", .working)
            var q = AgentEvent(agent: "claude-code", session: "c9", kind: .inputRequest, ts: Date())
            q.ask = "Which payment provider should the form use?"
            store.apply(q, replay: false)
        case "open":
            store.frontAgents = ["claude-code"]
            chat("claude-code", "o1", "storefront", "Checkout redesign", .working)
            chat("claude-code", "o2", "docs-site", "Getting started guide", .idle)
            chat("codex", "o3", "mobile-app", "Offline sync", .working)
            store.demoOpen("claude-code:o2", agent: "claude-code")
            store.demoOpen("codex:o3", agent: "codex")
        case "earlier", "earlier-only":  // chats that left the list, under a working one or alone
            if scenario == "earlier" { chat("claude-code", "e0", "storefront", "Checkout redesign", .working) }
            earlier()
        case "readme":
            chat("claude-code", "r1", "storefront", "Checkout redesign", .working)
            // Its plan, two steps of three in: the row shows the current step and a bar.
            var plan = AgentEvent(agent: "claude-code", session: "r1", kind: .toolStart, ts: t.addingTimeInterval(2))
            plan.tool = .init(name: "TodoWrite", summary: "Plan")
            plan.plan = .replace([.init("Split the form into steps", .done),
                                  .init("Add address validation", .active, activeText: "Adding address validation"),
                                  .init("Update the checkout tests", .pending)])
            store.apply(plan, replay: true)
            // And a command it left running in the background.
            var watch = AgentEvent(agent: "claude-code", session: "r1", kind: .toolEnd, ts: t.addingTimeInterval(3))
            watch.task = .init(id: "r1-watch", description: "Run tests in watch mode", type: "shell")
            store.apply(watch, replay: true)
            chat("claude-code", "r1a", "storefront", "Payment form tests", .waiting, parent: "r1")
            chat("claude-code", "r2", "docs-site", "Getting started guide", .idle)
            chat("claude-code", "r4", "payments", "Payments migration", .background, tasks: ["Run integration tests"])
            question("r5", "settings", "Settings cleanup")
            chat("codex", "r3", "mobile-app", "Offline sync", .working)
        case "hero", "film":   // film: the promo video's take, with a background subagent as well
            // One panel for the README, as many rows as fit without scrolling: both agents, a plan, background
            // work, a sub-chat waiting for permission, the schedule with a failed night run, and the Mac below.
            chat("claude-code", "r1", "storefront", "Checkout redesign", .working)
            var plan = AgentEvent(agent: "claude-code", session: "r1", kind: .toolStart, ts: t.addingTimeInterval(2))
            plan.tool = .init(name: "TodoWrite", summary: "Plan")
            plan.plan = .replace([.init("Split the form into steps", .done),
                                  .init("Add address validation", .active, activeText: "Adding address validation"),
                                  .init("Update the checkout tests", .pending)])
            store.apply(plan, replay: true)
            chat("claude-code", "r1a", "storefront", "Payment form tests", .waiting, parent: "r1")
            chat("claude-code", "r4", "payments", "Payments migration", .background, tasks: ["Run integration tests"],
                 agents: scenario == "film" ? ["Review the migration for data loss"] : [])
            chat("codex", "r3", "mobile-app", "Offline sync", .working)
            func task(_ id: String, _ title: String, _ cron: String, ranHoursAgo: Double) -> ScheduledTask {
                ScheduledTask(id: id, title: title, repeats: true, cron: Cron(cron), lastRunAt: now.addingTimeInterval(-ranHoursAgo * 3600))
            }
            store.scheduledTasks = [task("e2e", "E2E against staging", "0 4 * * *", ranHoursAgo: 4),
                                    task("deps", "Nightly dependency update", "0 3 * * *", ranHoursAgo: 5),
                                    task("ci", "Check CI on main", "15 * * * *", ranHoursAgo: 0.75)]
            chat("claude-code", "s1", "storefront", "E2E against staging", .error)
            store.sessions["claude-code:s1"]?.scheduledTask = "e2e"
            store.latestRuns["e2e"] = "claude-code:s1"
            run("e2e", "s1", "E2E against staging", hoursAgo: 4)
            run("e2e", "e2e-b", "E2E against staging", hoursAgo: 28, .init(text: "All 214 tests passed"))
            run("e2e", "e2e-c", "E2E against staging", hoursAgo: 52, .init(needsYou: true, text: "Staging was down; restart it to run again"))
            run("deps", "deps-a", "Nightly dependency update", hoursAgo: 5, .init(needsYou: true, text: "Two majors need your review: React 19, Vite 7"))
            run("deps", "deps-b", "Nightly dependency update", hoursAgo: 29, .init(text: "12 packages updated; all checks pass"))
            run("ci", "ci-a", "Check CI on main", hoursAgo: 0.75, .init(text: "main is green"))
            ui.openTasks = ["e2e"]
        default: claude(); codex()
        }
    }
}

/// `--demo`: made-up chats, metrics and ports, and the states screenshots and checks need.
extension AppDelegate {
    func startDemo(_ scenario: String, state: String?) {
        Demo.run(scenario, store: store, ui: notch.ui)
        system.showDemoValues(hot: state == "hot")
        ports.showDemoPorts()
        usage.showDemo()
        if CommandLine.arguments.contains("--backdrop") {
            notch.frozen = true
            showBackdrop()
        }
        if let state { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.showDemoState(state) } }
    }

    func showBackdrop() {
        guard let screen = NSScreen.main else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: DemoBackdrop())
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        // Over every other app's window, floating ones too (nothing real may show through a capture),
        // and just under the notch's own window.
        w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        w.setFrame(screen.frame, display: true)
        w.orderFrontRegardless()   // VibeNotch is an agent app: plain orderFront would stay behind other apps
        backdrop = w
    }

    private func showDemoState(_ state: String) {
        switch state {
        case "expanded":
            if notch.ui.placement == .menubar { menuBar?.open(); return }
            notch.debugHold = true
            notch.expand()
        case "connected":
            notch.present(Island(kind: .info, title: String(format: L.t("hooks.connected"), "Claude"),
                                 text: L.t("hooks.why"), duration: 30, mascot: .open))
        case "tour":  // the README GIF: closed, opening, held open, closing
            notch.expand()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { self.notch.collapse() }
        case "showcase":  // the README GIF (`--demo hero showcase`): opens, the schedule, the Mac, closes
            notch.expand()
            let ui = notch.ui
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { withAnimation(ui.spring) { ui.scheduleOpen = true } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.8) {
                withAnimation(ui.spring) { ui.scheduleOpen = false; ui.macOpen = true }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { self.notch.collapse() }
        case "schedule":  // the scheduled-tasks row open (`--demo scheduled schedule`)
            notch.debugHold = true
            notch.expand()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { withAnimation(self.notch.ui.spring) { self.notch.ui.scheduleOpen = true } }
        case "mac", "hot":  // the Mac row open, with what uses the Mac and the open ports; "hot": the Mac heats up
            if notch.ui.placement == .menubar { menuBar?.open() } else { notch.debugHold = true; notch.expand() }
            if state == "mac" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { withAnimation(self.notch.ui.spring) { self.notch.ui.macOpen = true } }
            }
        case "done", "done-open":  // a turn ends: "done" under the closed notch, or in the open panel's notch
            if state == "done-open" { notch.debugHold = true; notch.expand() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                var e = AgentEvent(agent: "codex", session: "r3", kind: .turnEnd, ts: Date())
                e.message = "Offline changes now sync when the connection comes back; all tests pass."
                self.store.apply(e)
            }
        case "event":  // an event while the panel is open: in the panel's notch, and the row glows and moves up
            notch.debugHold = true
            notch.expand()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                var p = AgentEvent(agent: "codex", session: "r3", kind: .permissionRequest, ts: Date())
                p.tool = .init(name: "Bash", summary: "Bash: npm run migrate")
                p.message = p.tool?.summary
                p.detail = "npm run migrate -- --env staging"
                withAnimation(self.notch.ui.spring) { self.store.apply(p) }
            }
        case "film": film()
        case "settings":
            notch.hideForDemo()
            settings.show()
            settings.float()
        default:
            break
        }
    }

    /// The promo video in one take (`--demo film film`): a permission request drops out and is allowed, a Codex chat
    /// finishes, the panel opens and shows a chat's plan and sub-chat, then background work (a command and a
    /// subagent), the schedule, the Mac, and closes. Run with `-expandedParents '()' -panelPinned NO`.
    private func film() {
        let ui = notch.ui, store = store
        let kept = UserDefaults.standard.object(forKey: Pref.expandedParents)   // toggling rows writes it: put it back
        func at(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
        func toggle(_ key: String) { if let s = store.sessions[key] { withAnimation(ui.spring) { store.toggleExpanded(s) } } }
        at(2.0) {
            var p = AgentEvent(agent: "claude-code", session: "r1", kind: .permissionRequest, ts: Date())
            p.tool = .init(name: "Bash", summary: "Bash: npm run db:migrate")
            p.message = "Bash: npm run db:migrate"
            p.detail = "cd packages/api && npm run db:migrate -- --env staging"
            p.replyId = "demo"
            store.apply(p, replay: false)
        }
        at(5.5) { if let s = store.sessions["claude-code:r1"] { store.answer(s, allow: true) } }
        at(7.0) {
            var e = AgentEvent(agent: "codex", session: "r3", kind: .turnEnd, ts: Date())
            e.message = "Offline changes now sync when the connection comes back; all tests pass."
            store.apply(e)
        }
        at(10.0) { self.notch.endIsland() }
        at(10.6) { self.notch.expand() }
        at(13.0) { toggle("claude-code:r1") }
        at(17.0) { toggle("claude-code:r1") }
        at(17.6) { toggle("claude-code:r4") }   // one at a time: the list has room for one opened chat
        at(21.0) { toggle("claude-code:r4") }
        at(21.8) { withAnimation(ui.spring) { ui.scheduleOpen = true } }
        at(25.5) { withAnimation(ui.spring) { ui.scheduleOpen = false; ui.macOpen = true } }
        at(29.5) {
            withAnimation(ui.spring) { ui.macOpen = false }
            self.notch.collapse()
            UserDefaults.standard.set(kept, forKey: Pref.expandedParents)
        }
    }
}
