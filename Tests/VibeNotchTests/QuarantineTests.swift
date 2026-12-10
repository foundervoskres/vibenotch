import Foundation
import Testing
@testable import VibeNotch

/// Running, VibeNotch drops the quarantine Homebrew put on it, or macOS may refuse it at the next login.
@Suite struct QuarantineTests {
    @Test func theBundleAndWhatIsInItAreNoLongerQuarantined() throws {
        let fm = FileManager.default
        let app = fm.temporaryDirectory.appendingPathComponent("qtn-\(UUID().uuidString).app")
        let exe = app.appendingPathComponent("Contents/MacOS/VibeNotch")
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: exe)
        defer { try? fm.removeItem(at: app) }
        let name = "com.apple.quarantine", value = "0181;6b18254e;;"
        for p in [app.path, exe.path] { #expect(setxattr(p, name, value, value.utf8.count, 0, 0) == 0) }
        HookInstaller.unquarantine(app)
        for p in [app.path, exe.path] { #expect(getxattr(p, name, nil, 0, 0, 0) < 0) }
    }
}
