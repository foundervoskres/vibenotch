import AppKit
import Observation

/// A newer VibeNotch, and getting it. VibeNotch's only request outside the Mac: at launch and when the panel
/// opens, at most every six hours, a HEAD of the latest release page on GitHub, whose redirect names the
/// version. Nothing about the user is sent; any error shows nothing. Homebrew installed VibeNotch, so
/// Homebrew updates it; installed some other way, the release page opens.
@MainActor @Observable
final class Updates {
    /// The newer version on GitHub ("0.1.2"), once seen.
    private(set) var available: String?
    /// Homebrew is at work: the line says so until VibeNotch starts again.
    private(set) var updating = false
    /// Off in demos, QA and the gallery: only the real VibeNotch asks.
    @ObservationIgnored var enabled = false
    @ObservationIgnored private var checkedAt: Date?

    static let releases = URL(string: "https://github.com/foundervoskres/vibenotch/releases/latest")!
    static let every: TimeInterval = 6 * 3600
    private static let brew = "/opt/homebrew/bin/brew"
    private static let cask = "foundervoskres/vibenotch/vibenotch"

    /// No cache, no cookies, nothing kept between requests.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 10
        return URLSession(configuration: c)
    }()

    func check(now: Date = Date()) {
        guard enabled, !updating, checkedAt.map({ now.timeIntervalSince($0) >= Self.every }) ?? true else { return }
        checkedAt = now
        var request = URLRequest(url: Self.releases)
        request.httpMethod = "HEAD"
        request.setValue("VibeNotch", forHTTPHeaderField: "User-Agent")
        Self.session.dataTask(with: request) { _, response, _ in
            // ".../releases/tag/v0.1.2" after the redirect. No answer (Wi-Fi not up yet): what is known stays,
            // and the next opening of the panel asks again.
            let tag = response?.url?.lastPathComponent
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let tag { self.available = Self.newer(tag, than: Self.current) } else { self.checkedAt = nil }
                }
            }
        }.resume()
    }

    /// The version a release tag names, when it is newer than `current`: "v0.1.10" over "0.1.9".
    nonisolated static func newer(_ tag: String?, than current: String) -> String? {
        guard var v = tag else { return nil }
        if v.hasPrefix("v") { v.removeFirst() }
        guard let first = v.first, first.isNumber, v.allSatisfy({ $0.isNumber || $0 == "." }),
              v.compare(current, options: .numeric) == .orderedDescending else { return nil }
        return v
    }

    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// Homebrew fetches its list of versions first (it does so on its own only once a day), then upgrades
    /// VibeNotch alone. It does not quit the app that runs it: the new copy, once started, replaces this one.
    func update() {
        let fm = FileManager.default
        guard available != nil, !updating else { return }
        guard fm.isExecutableFile(atPath: Self.brew), fm.fileExists(atPath: "/opt/homebrew/Caskroom/vibenotch") else {
            NSWorkspace.shared.open(Self.releases)
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.brew)
        p.arguments = ["upgrade", "--cask", Self.cask]
        var env = ProcessInfo.processInfo.environment
        env["HOMEBREW_AUTO_UPDATE_SECS"] = "0"
        env["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        p.environment = env
        // Nothing to read and nothing to answer: a password prompt fails instead of waiting forever.
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { p in
            let ok = p.terminationStatus == 0
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finished(ok) } }
        }
        do {
            try p.run()
            updating = true
        } catch {
            NSWorkspace.shared.open(Self.releases)
        }
    }

    /// Started anew from the bundle on disk when Homebrew put a newer one there; otherwise the release page.
    private func finished(_ ok: Bool) {
        let app = Bundle.main.bundleURL
        let onDisk = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
        guard ok, let onDisk, onDisk.compare(Self.current, options: .numeric) == .orderedDescending else {
            updating = false
            NSWorkspace.shared.open(Self.releases)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: config) { _, error in
            // The new copy quits this one as it starts. If it could not start, stay.
            if error != nil { DispatchQueue.main.async { MainActor.assumeIsolated { self.updating = false } } }
        }
    }

    /// Demo and gallery: a made-up newer version, no request.
    func showDemo(_ version: String) { available = version }
}
