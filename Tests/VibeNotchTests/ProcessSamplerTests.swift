import Foundation
import Testing
@testable import VibeNotch

/// What loads the Mac, read from the real process list.
@Suite struct ProcessSamplerTests {
    /// Two processes a "chat" started (children of this test process, standing in for its agent):
    /// one line for the chat, with both summed up.
    @Test func chatProcessesAreSummedUp() throws {
        let kids = try (0..<2).map { _ -> Process in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sleep")
            p.arguments = ["5"]
            try p.run()
            return p
        }
        defer { kids.forEach { $0.terminate() } }
        let sampler = ProcessSampler()
        let owners = [getpid(): ProcessMonitor.Owner(key: "claude-code:c1", title: "Checkout redesign", agent: "claude-code")]
        _ = sampler.sample(owners: owners)
        let t0 = Date()
        let groups = sampler.sample(owners: owners)
        let chat = groups.first { $0.chat == "claude-code:c1" }
        #expect(chat?.name == "Checkout redesign")
        // Both sleeps in it (the test runner may have started other children of its own).
        #expect((chat?.count ?? 0) >= 2)
        #expect(chat?.processes.contains("sleep") == true)
        #expect((chat?.memory ?? 0) > 0)
        // The "agent" itself (this process) is not one of the chat's: it is grouped as usual.
        #expect(groups.filter { $0.chat != nil }.count == 1)
        #expect(groups.count > 3)
        #expect(Date().timeIntervalSince(t0) < 0.5)
    }

    /// A process that starts and ends between two samples (a compiler) is the chat's too.
    @Test func aShortProcessIsCounted() throws {
        let sampler = ProcessSampler()
        let owners = [getpid(): ProcessMonitor.Owner(key: "claude-code:c1", title: "Checkout redesign", agent: "claude-code")]
        _ = sampler.sample(owners: owners)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
        p.arguments = ["BEGIN { for (i = 0; i < 5000000; i++) x += i }"]
        try p.run()
        p.waitUntilExit()
        #expect((sampler.sample(owners: owners).first { $0.chat == "claude-code:c1" }?.cpu ?? 0) > 0.01)
    }

    /// The time of one that was seen and then ended is not counted again in the process above it.
    @Test func anEndedProcessIsNotCountedTwice() {
        let sums = ProcessSampler.endedBeforeNow(before: [(10, 1, 900, true), (11, 10, 50, false), (12, 11, 7, false), (13, 1, 30, false)],
                                                 alive: [10])
        #expect(sums == [10: 57])
    }
}

/// The list "What's loading your Mac".
@Suite struct LoadListTests {
    let gb = 1_073_741_824.0
    func app(_ name: String, cpu: Double = 0, gb mem: Double = 0) -> ProcessMonitor.Group {
        .init(name: name, count: 1, cpu: cpu, memory: mem * gb)
    }
    func chat(_ name: String, cpu: Double = 0) -> ProcessMonitor.Group {
        .init(name: name, chat: "claude-code:\(name)", agent: "claude-code", processes: ["node"], count: 1, cpu: cpu, memory: 0)
    }
    func pick(_ now: [ProcessMonitor.Group], after: [ProcessMonitor.Group] = []) -> [String] {
        ProcessMonitor.pick(now, after: after).map(\.name)
    }

    @Test func appsFromAFloorOnEitherAxis() {
        #expect(pick([app("busy", cpu: 0.06), app("big", gb: 0.8), app("idle", cpu: 0.02, gb: 0.3)]) == ["big", "busy"])
    }

    @Test func atMostThreeApps() {
        #expect(pick([app("a", cpu: 0.5), app("b", cpu: 0.4), app("c", cpu: 0.3), app("d", cpu: 0.2)]) == ["a", "b", "c"])
    }

    /// A chat is listed by the same floor as an app, and stays down to 80 % of it.
    @Test func chatsFromTheSameFloor() {
        #expect(pick([app("a", cpu: 0.2), chat("quiet", cpu: 0.001), chat("busy", cpu: 0.06)]) == ["a", "busy"])
        #expect(pick([chat("busy", cpu: 0.045)], after: [chat("busy", cpu: 0.06)]) == ["busy"])
        #expect(pick([chat("busy", cpu: 0.035)], after: [chat("busy", cpu: 0.06)]).isEmpty)
    }

    @Test func atMostSixLinesAppsGoFirst() {
        let chats = (1...5).map { chat("c\($0)", cpu: 0.05 + Double($0) * 0.01) }
        let apps = [app("a", cpu: 0.5), app("b", cpu: 0.4)]
        #expect(pick(chats + apps) == ["a", "c5", "c4", "c3", "c2", "c1"])
        let many = (1...7).map { chat("c\($0)", cpu: 0.05 + Double($0) * 0.01) }
        #expect(pick(many + apps).count == 6)
        #expect(!pick(many + apps).contains("c1"))   // the lightest chat goes once no app is left to cut
    }

    @Test func nothingHeavyIsEmpty() {
        #expect(pick([app("a", cpu: 0.01), app("b", gb: 0.2)]).isEmpty)
    }

    @Test func noShufflingOnNoise() {
        let shown = [app("a", cpu: 0.30), app("b", cpu: 0.20)]
        #expect(pick([app("a", cpu: 0.20), app("b", cpu: 0.21)], after: shown) == ["a", "b"])   // small lead: no swap
        #expect(pick([app("a", cpu: 0.20), app("b", cpu: 0.30)], after: shown) == ["b", "a"])   // clear lead: swap
        #expect(pick([app("a", cpu: 0.045)], after: [app("a", cpu: 0.06)]) == ["a"])            // stays down to 80 %
        #expect(pick([app("a", cpu: 0.035)], after: [app("a", cpu: 0.06)]).isEmpty)
    }

    /// An app's own helpers count as that app, those it keeps in Application Support too (Claude's agents).
    @Test func helpersCountAsTheirApp() {
        let installed: (String) -> Bool = { $0 == "/Applications/Claude.app" }
        let agent = "/Users/u/Library/Application Support/Claude/claude-code/2.1/abc/claude.app/Contents/MacOS/claude"
        #expect(ProcessSampler.app(path: agent, installed: installed)! == ("Claude", "/Applications/Claude.app"))
        let helper = "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"
        #expect(ProcessSampler.app(path: helper, installed: installed)! == ("Claude", "/Applications/Claude.app"))
        // No such app installed: the bundle it lives in.
        let other = "/Users/u/Library/Application Support/Figma/FigmaAgent.app/Contents/MacOS/figma_agent"
        #expect(ProcessSampler.app(path: other, installed: installed)! == ("FigmaAgent", "/Users/u/Library/Application Support/Figma/FigmaAgent.app"))
        #expect(ProcessSampler.app(path: "/usr/bin/node", installed: installed) == nil)
        // In a terminal its file is named after the version.
        #expect(ProcessSampler.app(path: "/Users/u/.local/share/claude/versions/2.1.300", installed: installed)! == ("Claude Code", nil))
    }
}

/// A port is named by what it is: a known service, else its folder (inside a repository, with the
/// repository's name), else the process.
@Suite struct PortLabelTests {
    let home = NSHomeDirectory()

    @Test func serviceByItsName() {
        let l = PortScanner.label(process: "redis-server", cwd: "/opt/homebrew/var/db/redis") { _ in false }
        #expect(l.name == "Redis" && l.project == nil && l.service)
    }

    @Test func folderInsideARepository() {
        let l = PortScanner.label(process: "node", cwd: home + "/Desktop/shop/backend") { $0 == home + "/Desktop/shop" }
        #expect(l.name == "backend" && l.project == "shop" && !l.service)
    }

    @Test func repositoryItself() {
        let l = PortScanner.label(process: "Python", cwd: home + "/Desktop/watch") { $0 == home + "/Desktop/watch" }
        #expect(l.name == "watch" && l.project == nil)
    }

    @Test func noUsefulFolderFallsBackToTheProcess() {
        #expect(PortScanner.label(process: "node", cwd: "/") { _ in false }.name == "node")
        #expect(PortScanner.label(process: "node", cwd: home) { _ in false }.name == "node")
        #expect(PortScanner.label(process: "node", cwd: nil) { _ in false }.name == "node")
    }

    /// The process list is read at the system monitor's samples, from the first one: the same seconds, so the
    /// shares add up to the Mac's.
    @MainActor @Test func theListFollowsTheMacsOwnSamples() async throws {
        let system = SystemMonitor()
        var samples = 0
        system.onSample = { samples += 1 }
        system.start()
        #expect(samples == 1)
        try await Task.sleep(for: .seconds(1))
        #expect(samples == 2)   // the quick second one
        system.stop()
    }
}
