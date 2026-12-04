import Testing
@testable import VibeNotch

/// A newer VibeNotch: only a strictly newer release counts, and only the real VibeNotch asks.
@MainActor
@Suite struct UpdatesTests {
    @Test func onlyANewerReleaseCounts() {
        #expect(Updates.newer("v0.1.2", than: "0.1.1") == "0.1.2")
        #expect(Updates.newer("v0.1.10", than: "0.1.9") == "0.1.10")
        #expect(Updates.newer("0.2.0", than: "0.1.9") == "0.2.0")
        #expect(Updates.newer("v0.1.1", than: "0.1.1") == nil)
        #expect(Updates.newer("v0.1.0", than: "0.1.1") == nil)   // built from source, ahead of the release
        // No release yet (the redirect lands on the list), or anything that is not a version.
        #expect(Updates.newer("releases", than: "0.1.1") == nil)
        #expect(Updates.newer("v0.2.0-beta", than: "0.1.1") == nil)
        #expect(Updates.newer(nil, than: "0.1.1") == nil)
    }

    /// Demos, QA and the gallery make no request: checking is off until the real VibeNotch turns it on.
    @Test func offUntilTurnedOn() {
        let u = Updates()
        #expect(!u.enabled)
        u.check()
        #expect(u.available == nil && !u.updating)
    }
}
