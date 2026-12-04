import AppKit

// Command-line mode (no UI) for scripting and the Homebrew uninstall (Claude's hooks only;
// an old trailing `claude` argument is accepted and ignored):
//   VibeNotch --install-hooks
//   VibeNotch --uninstall-hooks
//   VibeNotch --hooks-status
let args = CommandLine.arguments
if let mode = args.first(where: { ["--install-hooks", "--uninstall-hooks", "--hooks-status"].contains($0) }) {
    do {
        switch mode {
        case "--install-hooks": try HookInstaller.install()
        case "--uninstall-hooks": try HookInstaller.uninstall()
        default: break
        }
        print("claude: \(HookInstaller.isInstalled() ? "installed" : "not installed") (\(HookInstaller.configURL.path))")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("claude: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
