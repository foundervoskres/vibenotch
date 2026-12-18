import Testing
@testable import VibeNotch

/// Whose dots these are: with several agent apps running they stay by their mark when the others go quiet.
@MainActor
@Suite struct WingsTests {
    @Test func dotsStayByTheirMark() {
        let ui = NotchUIState()
        func group(_ agent: String) -> SessionStore.ProviderGroup {
            .init(agent: agent, dots: [.init(key: "\(agent):1", status: .working, title: "")])
        }
        let two = CollapsedWings.layout([group("codex"), group("claude-code")], apps: 2, ui: ui)
        let left = CollapsedWings.layout([group("codex")], apps: 2, ui: ui)
        #expect(left.leftDots == [true] && left.dotsX[0] == two.dotsX[0])
        // The only app running: one on each side of the notch.
        let alone = CollapsedWings.layout([group("codex")], apps: 1, ui: ui)
        #expect(alone.leftDots == [false] && alone.dotsX[0] > alone.markX[0])
    }
}
